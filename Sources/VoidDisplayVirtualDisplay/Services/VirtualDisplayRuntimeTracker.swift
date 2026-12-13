import VoidDisplayCapabilities
import VoidDisplayFoundation
import VoidDisplayObservability
import CoreGraphics
import Foundation
import OSLog

/// Owns runtime lifecycle bookkeeping, generation management, termination callback handling,
/// and runtime display ID hint tracking.
@MainActor
package final class VirtualDisplayRuntimeTracker {
    private var activeRuntimeHandlesByConfigId: [UUID: any VirtualDisplayRuntimeHandling] = [:]
    private var appliedConfigs: [UUID: VirtualDisplayConfig] = [:]
    private var runtimeDisplayIDHintsByConfigId: [UUID: CGDirectDisplayID] = [:]
    private var runtimeGenerationByConfigId: [UUID: UInt64] = [:]
    private var runningConfigIds: Set<UUID> = []
    var stoppedPrimaryIDs: Set<UUID> = []
    private var nextRuntimeGeneration: UInt64 = 1
    private struct PendingCreation {
        let serialNum: UInt32
        let generation: UInt64
        let task: Task<any VirtualDisplayRuntimeHandling, Error>
    }
    private var pendingCreations: [UUID: PendingCreation] = [:]

    private let teardownCoordinator: any DisplayTeardownCoordinating
    private let runtimeDriver: any VirtualDisplayRuntimeDriving
    private let clock: any VirtualDisplayClocking

    package init(
        teardownCoordinator: any DisplayTeardownCoordinating,
        runtimeDriver: any VirtualDisplayRuntimeDriving,
        clock: (any VirtualDisplayClocking)? = nil
    ) {
        self.teardownCoordinator = teardownCoordinator
        self.runtimeDriver = runtimeDriver
        self.clock = clock ?? SystemVirtualDisplayClock()
        teardownCoordinator.setRuntimeGenerationProvider { [weak self] configId in
            self?.runtimeGenerationByConfigId[configId]
        }
    }

    // MARK: - Query

    package func runningConfigIDs() -> Set<UUID> {
        runningConfigIds
    }

    /// Save-only edits may leave the previous serial in use until the next host is ready.
    /// Only the owner can reclaim it. An in-flight creation still reserves its serial.
    func requireAvailableSerial(_ serial: UInt32, replacing owner: UUID? = nil) throws {
        if activeRuntimeHandlesByConfigId.contains(where: { $0.key != owner && $0.value.serialNum == serial }) ||
            pendingCreations.values.contains(where: { $0.serialNum == serial }) {
            throw VirtualDisplayOperationError.duplicateSerialNumber(serial)
        }
    }

    package func hasActiveRuntimeDisplay(configId: UUID) -> Bool {
        activeRuntimeHandlesByConfigId[configId] != nil
    }

    package func runtimeDisplayID(for configId: UUID) -> CGDirectDisplayID? {
        if let runtimeHandle = activeRuntimeHandlesByConfigId[configId] {
            return runtimeHandle.displayID
        }
        return runtimeDisplayIDHintsByConfigId[configId]
    }

    package func isVirtualDisplayRunning(configId: UUID) -> Bool {
        runningConfigIds.contains(configId)
    }

    package func runtimeGeneration(for configId: UUID) -> UInt64? {
        runtimeGenerationByConfigId[configId]
    }

    package func runtimeSerialNum(for configId: UUID, fallback: UInt32) -> UInt32 {
        activeRuntimeHandlesByConfigId[configId]?.serialNum ?? fallback
    }

    package var activeSerialNumbers: Set<UInt32> {
        Set(activeRuntimeHandlesByConfigId.values.map(\.serialNum)).union(pendingCreations.values.map(\.serialNum))
    }

    package func runtimeDisplayIDForSerial(_ serialNum: UInt32, configs: [VirtualDisplayConfig]) -> CGDirectDisplayID? {
        if let runtimeHandle = activeRuntimeHandlesByConfigId.values.first(where: { $0.serialNum == serialNum }) {
            return runtimeHandle.displayID
        }
        if let configID = configs.first(where: { $0.serialNum == serialNum })?.id {
            return runtimeDisplayID(for: configID)
        }
        return nil
    }

    package func activeConfig(for configID: UUID) -> VirtualDisplayConfig? {
        appliedConfigs[configID]
    }

    func activeDescriptor(for configID: UUID) -> VirtualDisplayRuntimeDescriptor? {
        activeRuntimeHandlesByConfigId[configID]?.descriptor
    }

    package func isHDRDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        activeRuntimeHandlesByConfigId.values.contains {
            $0.displayID == displayID && $0.descriptor.colorMode.isHDR
        }
    }

    // Only an incompatible creation descriptor requires teardown. Let the edit transaction
    // restore the previous config and modes if applying or verifying a live change fails.
    package func updateModesIfPossible(from config: VirtualDisplayConfig) async throws -> Bool {
        guard let handle = activeRuntimeHandlesByConfigId[config.id] else { return false }
        let next = config.runtimeDescriptor()
        guard handle.descriptor.canUpdateModes(to: next) else { return false }
        let mode = try await handle.updateModes(next)
        guard activeRuntimeHandlesByConfigId[config.id] === handle,
              VirtualDisplayModeSelection.select(current: mode, available: [], requested: next.modes) != nil else {
            throw VirtualDisplayOperationError.creationFailed
        }
        appliedConfigs[config.id] = config
        return true
    }

    // MARK: - Create runtime display

    @discardableResult
    package func createRuntimeDisplay(
        from config: VirtualDisplayConfig,
        maxPixels: (width: UInt32, height: UInt32)? = nil
    ) async throws -> RuntimeDisplayRecord {
        if let existing = activeRuntimeHandlesByConfigId[config.id] {
            let generation = runtimeGenerationByConfigId[config.id] ?? allocateRuntimeGeneration()
            runtimeGenerationByConfigId[config.id] = generation
            runningConfigIds.insert(config.id)
            runtimeDisplayIDHintsByConfigId[config.id] = existing.displayID
            AppLog.virtualDisplay.debug(
                "Create runtime display reused existing active instance (config: \(config.id.uuidString, privacy: .public), serial: \(config.serialNum, privacy: .public), displayID: \(existing.displayID, privacy: .public), generation: \(generation, privacy: .public))."
            )
            return RuntimeDisplayRecord(
                configId: config.id,
                serialNum: existing.serialNum,
                displayID: existing.displayID,
                generation: generation
            )
        }

        try Task.checkCancellation()
        try requireAvailableSerial(config.serialNum)

        let modes = config.resolutionModes
        guard !modes.isEmpty else {
            throw VirtualDisplayOperationError.invalidConfiguration(String(localized: "At least one resolution mode is required."))
        }

        let generation = allocateRuntimeGeneration()
        AppLog.virtualDisplay.debug(
            "Create runtime display begin (config: \(config.id.uuidString, privacy: .public), serial: \(config.serialNum, privacy: .public), generation: \(generation, privacy: .public), pendingGenerationBeforeCreate: \(String(describing: self.runtimeGenerationByConfigId[config.id]), privacy: .public))."
        )
        let task = Task { [self] in
            try await runtimeDriver.createRuntimeDisplay(
                descriptor: config.runtimeDescriptor(maximumPixelDimensions: maxPixels),
                onTermination: { [weak self] in
                    self?.handleVirtualDisplayTermination(configId: config.id, serialNum: config.serialNum, generation: generation)
                }
            )
        }
        runtimeGenerationByConfigId[config.id] = generation
        pendingCreations[config.id] = PendingCreation(serialNum: config.serialNum, generation: generation, task: task)
        defer {
            if pendingCreations[config.id]?.generation == generation {
                pendingCreations[config.id] = nil
            }
        }
        let runtimeHandle: any VirtualDisplayRuntimeHandling
        do {
            runtimeHandle = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            if Task.isCancelled || task.isCancelled { throw CancellationError() }
            guard pendingCreations[config.id]?.generation == generation,
                  runtimeGenerationByConfigId[config.id] == generation else {
                throw VirtualDisplayOperationError.creationFailed
            }
        } catch {
            if pendingCreations[config.id]?.generation == generation,
               runtimeGenerationByConfigId[config.id] == generation {
                runtimeGenerationByConfigId[config.id] = nil
            }
            throw error
        }
        AppLog.virtualDisplay.debug(
            "Create runtime display descriptor instantiated (config: \(config.id.uuidString, privacy: .public), serial: \(config.serialNum, privacy: .public), generation: \(generation, privacy: .public), provisionalDisplayID: \(runtimeHandle.displayID, privacy: .public))."
        )

        activeRuntimeHandlesByConfigId[config.id] = runtimeHandle
        appliedConfigs[config.id] = config
        runtimeDisplayIDHintsByConfigId[config.id] = runtimeHandle.displayID
        runtimeGenerationByConfigId[config.id] = generation
        runningConfigIds.insert(config.id)
        AppLog.virtualDisplay.notice(
            "Create runtime display committed (config: \(config.id.uuidString, privacy: .public), serial: \(config.serialNum, privacy: .public), generation: \(generation, privacy: .public), displayID: \(runtimeHandle.displayID, privacy: .public))."
        )
        return RuntimeDisplayRecord(
            configId: config.id,
            serialNum: runtimeHandle.serialNum,
            displayID: runtimeHandle.displayID,
            generation: generation
        )
    }

    @discardableResult
    package func createRuntimeDisplayWithRetries(
        from config: VirtualDisplayConfig,
        terminationConfirmed: Bool,
        configIsAvailable: () -> Bool
    ) async throws -> RuntimeDisplayRecord {
        let maxAttempts = terminationConfirmed ? 3 : 10
        for attempt in 1...maxAttempts {
            guard configIsAvailable() else {
                throw VirtualDisplayOperationError.configNotFound
            }
            do {
                let record = try await createRuntimeDisplay(from: config)
                guard configIsAvailable() else {
                    clearRuntimeTracking(configId: config.id, keepGeneration: true)
                    throw VirtualDisplayOperationError.configNotFound
                }
                return record
            } catch {
                let shouldRetry: Bool
                if let virtualDisplayError = error as? VirtualDisplayOperationError,
                   case .creationFailed = virtualDisplayError {
                    shouldRetry = true
                } else {
                    shouldRetry = false
                }

                if shouldRetry && attempt < maxAttempts {
                    let delay: TimeInterval
                    if terminationConfirmed {
                        delay = 0.15
                    } else {
                        delay = min(0.2 * Double(attempt), 1.0)
                    }
                    await sleepForRetry(seconds: delay)
                    continue
                }
                if shouldRetry && !terminationConfirmed {
                    throw VirtualDisplayOperationError.teardownTimedOut
                }
                throw error
            }
        }

        throw VirtualDisplayOperationError.creationFailed
    }

    func switchMode(for configID: UUID, to mode: VirtualDisplayConfig.ModeConfig) async throws {
        guard let handle = activeRuntimeHandlesByConfigId[configID],
              let request = handle.descriptor.modes.first(where: {
                  $0.width == mode.width && $0.height == mode.height &&
                      $0.refreshRate.rounded() == mode.refreshRate.rounded() && $0.isHiDPI == mode.enableHiDPI
              }) else { throw VirtualDisplayOperationError.creationFailed }
        try await handle.switchMode(request)
        guard activeRuntimeHandlesByConfigId[configID] === handle else { throw VirtualDisplayOperationError.creationFailed }
    }

    // MARK: - Runtime tracking cleanup

    func releaseRuntimeDisplay(configId: UUID, keepGeneration: Bool) async throws {
        let handle = activeRuntimeHandlesByConfigId[configId]
        clearRuntimeTracking(configId: configId, keepGeneration: keepGeneration)
        try await handle?.release()
    }

    package func clearRuntimeTracking(
        configId: UUID,
        keepGeneration: Bool
    ) {
        pendingCreations.removeValue(forKey: configId)?.task.cancel()
        teardownCoordinator.cancelTerminationWaiter(configId: configId)
        activeRuntimeHandlesByConfigId[configId] = nil
        appliedConfigs[configId] = nil
        runtimeDisplayIDHintsByConfigId[configId] = nil
        if !keepGeneration {
            runtimeGenerationByConfigId[configId] = nil
        }
        runningConfigIds.remove(configId)
    }

    package func rollbackEnableRuntimeState(configId: UUID) {
        clearRuntimeTracking(configId: configId, keepGeneration: true)
    }

    package func resetAll() {
        teardownCoordinator.cancelAllTerminationWaiters()
        teardownCoordinator.cancelAllOfflineWaiters()
        pendingCreations.values.forEach { $0.task.cancel() }
        pendingCreations.removeAll()
        activeRuntimeHandlesByConfigId.removeAll()
        appliedConfigs.removeAll()
        runtimeDisplayIDHintsByConfigId.removeAll()
        runtimeGenerationByConfigId.removeAll()
        runningConfigIds.removeAll()
        stoppedPrimaryIDs.removeAll()
    }

    // MARK: - Offline wait

    package func waitForManagedDisplayOffline(
        serialNum: UInt32,
        timeout: TimeInterval = 2.5
    ) async -> Bool {
        await teardownCoordinator.waitForManagedDisplayOffline(
            serialNum: serialNum,
            timeout: timeout
        )
    }

    package func isManagedDisplayOnline(serialNum: UInt32) -> Bool {
        teardownCoordinator.isManagedDisplayOnline(serialNum: serialNum)
    }

    // MARK: - Sleep utility

    package func sleepForRetry(seconds: TimeInterval) async {
        await clock.sleep(for: .seconds(seconds))
    }

    // MARK: - Termination

    private func handleVirtualDisplayTermination(configId: UUID, serialNum: UInt32, generation: UInt64) {
        let currentGeneration = runtimeGenerationByConfigId[configId]
        let currentDisplayID = activeRuntimeHandlesByConfigId[configId]?.displayID
        AppLog.virtualDisplay.debug(
            "Virtual display termination callback received (config: \(configId.uuidString, privacy: .public), serial: \(serialNum, privacy: .public), callbackGeneration: \(generation, privacy: .public), currentGeneration: \(String(describing: currentGeneration), privacy: .public), currentDisplayID: \(String(describing: currentDisplayID), privacy: .public))."
        )
        guard currentGeneration == generation else {
            AppLog.virtualDisplay.debug(
                "Ignore stale virtual display termination (config: \(configId.uuidString, privacy: .public), serial: \(serialNum, privacy: .public), callbackGeneration: \(generation, privacy: .public), currentGeneration: \(String(describing: currentGeneration), privacy: .public))."
            )
            return
        }
        AppLog.virtualDisplay.notice(
            "Virtual display terminated (config: \(configId.uuidString, privacy: .public), serial: \(serialNum, privacy: .public), generation: \(generation, privacy: .public), displayID: \(String(describing: currentDisplayID), privacy: .public))."
        )
        // The driver reports a natural host failure. Preserve that error so creation can retry.
        pendingCreations.removeValue(forKey: configId)
        activeRuntimeHandlesByConfigId[configId] = nil
        appliedConfigs[configId] = nil
        runtimeDisplayIDHintsByConfigId[configId] = nil
        runtimeGenerationByConfigId[configId] = nil
        runningConfigIds.remove(configId)
        teardownCoordinator.observeTermination(configId: configId, generation: generation)
    }

    private func allocateRuntimeGeneration() -> UInt64 {
        defer { nextRuntimeGeneration &+= 1 }
        return nextRuntimeGeneration
    }

    // MARK: - Runtime bookkeeping

    /// Records running-state bookkeeping when runtime state is established by an external orchestrator.
    package func markConfigRunning(
        configId: UUID,
        generation: UInt64,
        runtimeDisplayID: CGDirectDisplayID? = nil
    ) {
        runtimeGenerationByConfigId[configId] = generation
        runtimeDisplayIDHintsByConfigId[configId] = runtimeDisplayID
        runningConfigIds.insert(configId)
        if generation >= nextRuntimeGeneration {
            nextRuntimeGeneration = generation &+ 1
        }
    }
}
