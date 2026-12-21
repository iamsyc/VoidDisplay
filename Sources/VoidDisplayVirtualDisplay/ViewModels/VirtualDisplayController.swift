import VoidDisplayObservability
import VoidDisplayFoundation
//
//  VirtualDisplayController.swift
//  VoidDisplay
//

import Foundation
import CoreGraphics
import Observation
import OSLog

package nonisolated enum VirtualDisplayRebuildRequestSource: Sendable {
    case rowRetry
    case editSaveAndRebuild
    case unknown
}

package nonisolated enum VirtualDisplayRunningRequestSource: Sendable {
    case studio, menuBar
    case rowToggle
    case unknown
}

package enum VirtualDisplayInterruption: LocalizedError, Equatable {
    case awaitingConfirmation, cancelled, restored, recoveryFailed

    package var errorDescription: String? {
        guard self == .recoveryFailed else { return nil }
        return String(localized: "Some display settings or sessions could not be restored. Check the display connection and review Runtime Diagnostics before retrying.")
    }
}

@MainActor
@Observable
package final class VirtualDisplayController {
    package var managedDisplays: [ManagedVirtualDisplayRuntimeSnapshot] { virtualDisplaySnapshot.managedDisplays }
    package var companionCoordinator: ExternalHiDPICompanionCoordinator? { virtualDisplayFacade.companionCoordinator }
    package var displayConfigs: [VirtualDisplayConfig] { virtualDisplaySnapshot.configs }
    package var runningConfigIds: Set<UUID> { virtualDisplaySnapshot.runningConfigIds }
    package var preferredPrimary: PreferredPrimaryDisplay? { virtualDisplaySnapshot.preferredPrimary }
    package var restoreFailures: [VirtualDisplayRestoreFailure] { virtualDisplaySnapshot.restoreFailures }
    package var persistenceAlert: UserFacingAlertState?
    package var runtimeDisplayIDByConfigId: [UUID: CGDirectDisplayID] { virtualDisplaySnapshot.runtimeDisplayIDByConfigId }
    package var rebuildingConfigIds: Set<UUID> { rebuildPresentationState.rebuildingConfigIds }
    package var rebuildFailureMessageByConfigId: [UUID: String] { rebuildPresentationState.rebuildFailureMessageByConfigId }
    package var recentlyAppliedConfigIds: Set<UUID> { rebuildPresentationState.recentlyAppliedConfigIds }
    package var configStorePresentation: VirtualDisplayConfigStorePresentation { virtualDisplaySnapshot.configStorePresentation }
    package private(set) var rebuildRequestCount = 0

    @ObservationIgnored private let virtualDisplayFacade: any VirtualDisplayFacade
    @ObservationIgnored private var rebuildTasksByConfigId: [UUID: [UUID: Task<Void, Never>]] = [:]
    @ObservationIgnored private var appliedBadgeClearTasksByConfigId: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let runtimeExecutors: VirtualDisplayRuntimeExecutors
    private var virtualDisplaySnapshot: VirtualDisplaySnapshot
    private var rebuildPresentationState = RebuildPresentationState()
    @ObservationIgnored private let appliedBadgeDisplayDuration: Duration
    @ObservationIgnored private let appliedBadgeClock: any Clock<Duration>
    @ObservationIgnored private weak var observability: ObservabilityCenter?

    package init(
        virtualDisplayFacade: any VirtualDisplayFacade,
        runtimeExecutors: VirtualDisplayRuntimeExecutors,
        appliedBadgeDisplayDuration: Duration,
        appliedBadgeClock: any Clock<Duration> = ContinuousClock(),
        observability: ObservabilityCenter? = nil
    ) {
        self.virtualDisplayFacade = virtualDisplayFacade
        self.runtimeExecutors = runtimeExecutors
        self.virtualDisplaySnapshot = virtualDisplayFacade.snapshot
        self.appliedBadgeDisplayDuration = appliedBadgeDisplayDuration
        self.appliedBadgeClock = appliedBadgeClock
        self.observability = observability
        requestSnapshotRefresh()
    }

    package func preflightUpdate(_ config: VirtualDisplayConfig) -> VirtualDisplayUpdatePlan {
        virtualDisplayFacade.preflightUpdate(config)
    }

    package func runtimeDisplayID(for configId: UUID) -> CGDirectDisplayID? {
        runtimeDisplayIDByConfigId[configId]
    }

    package func isManagedVirtualDisplay(displayID: CGDirectDisplayID) -> Bool {
        managedDisplays.contains(where: { $0.displayID == displayID })
    }

    package func virtualSerialForManagedDisplay(_ displayID: CGDirectDisplayID) -> UInt32? {
        managedDisplays.first(where: { $0.displayID == displayID })?.serialNum
    }

    package func isVirtualDisplayRunning(configId: UUID) -> Bool {
        runningConfigIds.contains(configId)
    }

    package func clearRestoreFailures() {
        mutateAndSync {
            virtualDisplayFacade.clearRestoreFailures()
        }
    }

    package func dismissPersistenceAlert() {
        persistenceAlert = nil
    }

    package func configureObservability(_ observability: ObservabilityCenter?) {
        self.observability = observability
        requestSnapshotRefresh()
    }

    package func refreshVirtualDisplayState() {
        syncVirtualDisplayState()
    }

    package func startRebuildFromSavedConfig(
        configId: UUID,
        source: VirtualDisplayRebuildRequestSource = .unknown
    ) {
        rebuildRequestCount += 1

        incrementRebuildPresentationWaiter(configId: configId)
        appliedBadgeClearTasksByConfigId[configId]?.cancel()
        appliedBadgeClearTasksByConfigId[configId] = nil
        Task {
            await recordEvent(
                severity: .info,
                operation: "Rebuild virtual display",
                message: "Started rebuild request.",
                metadata: ["configID": configId.uuidString],
                deduplicationKey: "virtualDisplay.rebuild.\(configId.uuidString)"
            )
        }

        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.decrementRebuildPresentationWaiter(configId: configId)
                self.rebuildTasksByConfigId[configId]?[taskID] = nil
                if self.rebuildTasksByConfigId[configId]?.isEmpty == true {
                    self.rebuildTasksByConfigId[configId] = nil
                }
            }

            do {
                defer { self.syncVirtualDisplayState() }
                try await self.runtimeExecutors.rebuild(configId, source)
                self.rebuildPresentationState.markRebuildSuccess(configId: configId)
                self.syncRebuildPresentationState()
                self.scheduleAppliedBadgeClear(configId: configId)
                await self.recordEvent(
                    severity: .notice,
                    operation: "Rebuild virtual display",
                    message: "Virtual display rebuild completed.",
                    metadata: ["configID": configId.uuidString],
                    deduplicationKey: "virtualDisplay.rebuild.\(configId.uuidString)"
                )
            } catch VirtualDisplayInterruption.restored, VirtualDisplayInterruption.cancelled {
                return
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled {
                    return
                }
                AppErrorMapper.logFailure(
                    "Rebuild virtual display",
                    error: error,
                    logger: AppLog.virtualDisplay,
                    subsystem: .virtualDisplay,
                    metadata: ["configID": configId.uuidString],
                    deduplicationKey: "virtualDisplay.rebuild.\(configId.uuidString)"
                )
                let message = AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to rebuild virtual display."))
                self.rebuildPresentationState.markRebuildFailure(configId: configId, message: message)
                self.syncRebuildPresentationState()
            }
        }
        rebuildTasksByConfigId[configId, default: [:]][taskID] = task
    }

    package func retryRebuild(configId: UUID) {
        startRebuildFromSavedConfig(configId: configId, source: .rowRetry)
    }

    package func setVirtualDisplayRunning(
        configId: UUID,
        enabled: Bool,
        source: VirtualDisplayRunningRequestSource = .unknown
    ) async throws {
        defer { syncVirtualDisplayState() }
        try await runtimeExecutors.setRunning(configId, enabled, source)
    }

    package func saveConfigAndRebuild(
        _ updated: VirtualDisplayConfig,
        expectedConfigFingerprint: String,
        source: VirtualDisplayRebuildRequestSource = .unknown
    ) async throws -> VirtualDisplayEditRebuildOperation {
        // The runtime request reads the pixel bounds before persistence validates the edit.
        guard (try? updated.rendering.pixelBounds(updated.resolutionModes)) != nil else {
            throw VirtualDisplayOperationError.invalidConfiguration(
                String(localized: "Please enter valid resolution values.")
            )
        }
        let runtimeOperation = try await runtimeExecutors.editAndRebuild(
            updated,
            expectedConfigFingerprint,
            source
        )
        return VirtualDisplayEditRebuildOperation(
            saveTask: Task { @MainActor [weak self] in
                defer { self?.syncVirtualDisplayState() }
                try await runtimeOperation.waitForSave()
            },
            completionTask: Task { @MainActor [weak self] in
                defer { self?.syncVirtualDisplayState() }
                try await runtimeOperation.waitForCompletion()
            }
        )
    }

    package func startEditRebuildPresentation(
        configId: UUID,
        operation: VirtualDisplayEditRebuildOperation
    ) {
        rebuildRequestCount += 1

        incrementRebuildPresentationWaiter(configId: configId)
        appliedBadgeClearTasksByConfigId[configId]?.cancel()
        appliedBadgeClearTasksByConfigId[configId] = nil
        Task {
            await recordEvent(
                severity: .info,
                operation: "Rebuild virtual display",
                message: "Started rebuild request.",
                metadata: ["configID": configId.uuidString],
                deduplicationKey: "virtualDisplay.rebuild.\(configId.uuidString)"
            )
        }

        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.decrementRebuildPresentationWaiter(configId: configId)
                self.rebuildTasksByConfigId[configId]?[taskID] = nil
                if self.rebuildTasksByConfigId[configId]?.isEmpty == true {
                    self.rebuildTasksByConfigId[configId] = nil
                }
            }

            do {
                defer { self.syncVirtualDisplayState() }
                try await operation.waitForCompletion()
                self.rebuildPresentationState.markRebuildSuccess(configId: configId)
                self.syncRebuildPresentationState()
                self.scheduleAppliedBadgeClear(configId: configId)
                await self.recordEvent(
                    severity: .notice,
                    operation: "Rebuild virtual display",
                    message: "Virtual display rebuild completed.",
                    metadata: ["configID": configId.uuidString],
                    deduplicationKey: "virtualDisplay.rebuild.\(configId.uuidString)"
                )
            } catch VirtualDisplayInterruption.restored, VirtualDisplayInterruption.cancelled {
                return
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled {
                    return
                }
                AppErrorMapper.logFailure(
                    "Rebuild virtual display",
                    error: error,
                    logger: AppLog.virtualDisplay,
                    subsystem: .virtualDisplay,
                    metadata: ["configID": configId.uuidString],
                    deduplicationKey: "virtualDisplay.rebuild.\(configId.uuidString)"
                )
                let message = AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to rebuild virtual display."))
                self.rebuildPresentationState.markRebuildFailure(configId: configId, message: message)
                self.syncRebuildPresentationState()
            }
        }
        rebuildTasksByConfigId[configId, default: [:]][taskID] = task
    }

    package func isRebuilding(configId: UUID) -> Bool {
        rebuildingConfigIds.contains(configId)
    }

    package func rebuildFailureMessage(configId: UUID) -> String? {
        rebuildFailureMessageByConfigId[configId]
    }

    package func hasRecentApplySuccess(configId: UUID) -> Bool {
        recentlyAppliedConfigIds.contains(configId)
    }

    package func clearRebuildPresentationState(configId: UUID) {
        if let tasks = rebuildTasksByConfigId[configId] {
            for task in tasks.values {
                task.cancel()
            }
        }
        rebuildTasksByConfigId[configId] = nil
        appliedBadgeClearTasksByConfigId[configId]?.cancel()
        appliedBadgeClearTasksByConfigId[configId] = nil
        rebuildPresentationState.clear(configId: configId)
        syncRebuildPresentationState()
    }

    @discardableResult
    package func createVirtualDisplay(_ request: VirtualDisplayCreateRequest) async throws -> UUID {
        dismissPersistenceAlert()
        do {
            let configID = try await runtimeExecutors.create(request)
            syncVirtualDisplayState()
            await recordEvent(
                severity: .notice,
                operation: "Create virtual display",
                message: "Created virtual display configuration.",
                metadata: [
                    "configID": configID.uuidString,
                    "serialNumber": "\(request.serialNumber)"
                ]
            )
            return configID
        } catch {
            syncVirtualDisplayState()
            recordPersistenceFailure(
                title: String(localized: "Create Failed"),
                operation: "Create virtual display",
                error: error,
                fallback: String(localized: "Create failed.")
            )
            throw error
        }
    }

    package func deleteVirtualDisplay(configId: UUID) async throws {
        defer { syncVirtualDisplayState() }
        try await runtimeExecutors.delete(configId)
        clearRebuildPresentationState(configId: configId)
        await recordEvent(
            severity: .notice,
            operation: "Delete virtual display",
            message: "Deleted virtual display configuration.",
            metadata: ["configID": configId.uuidString]
        )
    }

    package func getConfig(_ configId: UUID) -> VirtualDisplayConfig? {
        displayConfigs.first { $0.id == configId }
    }

    package func updateConfig(_ updated: VirtualDisplayConfig, expectedConfigFingerprint: String) throws {
        try performPersistenceAction(
            title: String(localized: "Save Failed"),
            operation: "Update virtual display config",
            fallback: String(localized: "Failed to save display settings.")
        ) {
            try mutateAndSync {
                try virtualDisplayFacade.updateConfig(updated, expectedConfigFingerprint: expectedConfigFingerprint, write: .save)
            }
        }
        Task {
            await recordEvent(
                severity: .notice,
                operation: "Update virtual display config",
                message: "Updated virtual display configuration.",
                metadata: [
                    "configID": updated.id.uuidString
                ]
            )
        }
    }

    package func setRestoreOnLogin(configId: UUID, enabled: Bool) throws {
        try performPersistenceAction(
            title: String(localized: "Save Failed"),
            operation: "Update auto-restore preference",
            fallback: String(localized: "Could not update auto-restore preference.")
        ) {
            try mutateAndSync {
                try virtualDisplayFacade.setRestoreOnLogin(configId, enabled: enabled)
            }
        }
    }

    @discardableResult
    package func reorderConfigs(orderedIDs: [UUID]) throws -> Bool {
        try performPersistenceAction(
            title: String(localized: "Save Failed"),
            operation: "Reorder virtual displays",
            fallback: String(localized: "Could not save display order.")
        ) {
            try mutateAndSync { try virtualDisplayFacade.reorderConfigs(orderedIDs: orderedIDs) }
        }
    }

    package func shutdownDisplays() {
        virtualDisplayFacade.shutdownDisplays()
        syncVirtualDisplayState()
    }

    package func nextAvailableSerialNumber() -> UInt32 {
        virtualDisplayFacade.nextAvailableSerialNumber()
    }

    @discardableResult
    package func resetVirtualDisplayData() throws -> Int {
        let removed = try performPersistenceAction(
            title: String(localized: "Reset Failed"),
            operation: "Reset virtual display configurations",
            fallback: String(localized: "Failed to reset virtual display configurations.")
        ) {
            let removed = try mutateAndSync {
                try virtualDisplayFacade.resetAllVirtualDisplayData()
            }
            clearAllRebuildPresentationState()
            return removed
        }
        Task {
            await recordEvent(
                severity: .notice,
                operation: "Reset virtual display configurations",
                message: "Reset virtual display data.",
                metadata: ["removedCount": "\(removed)"]
            )
        }
        return removed
    }

    private func syncVirtualDisplayState() {
        virtualDisplaySnapshot = virtualDisplayFacade.snapshot
        requestSnapshotRefresh()
    }

    private func syncRebuildPresentationState() {
        requestSnapshotRefresh()
    }

    private func mutateAndSync(_ mutation: () -> Void) {
        mutation()
        syncVirtualDisplayState()
    }

    private func mutateAndSync<T>(_ mutation: () throws -> T) rethrows -> T {
        defer { syncVirtualDisplayState() }
        return try mutation()
    }

    private func mutateAndSync<T>(_ mutation: () async -> T) async -> T {
        defer { syncVirtualDisplayState() }
        return await mutation()
    }

    private func mutateAndSync<T>(_ mutation: () async throws -> T) async rethrows -> T {
        defer { syncVirtualDisplayState() }
        return try await mutation()
    }

    private func performPersistenceAction<T>(
        title: String,
        operation: String,
        fallback: String,
        mutation: () throws -> T
    ) throws -> T {
        dismissPersistenceAlert()
        do {
            return try mutation()
        } catch {
            recordPersistenceFailure(title: title, operation: operation, error: error, fallback: fallback)
            throw error
        }
    }

    private func recordPersistenceFailure(
        title: String,
        operation: String,
        error: Error,
        fallback: String
    ) {
        AppErrorMapper.logFailure(
            operation,
            error: error,
            logger: AppLog.virtualDisplay,
            subsystem: .virtualDisplay
        )
        persistenceAlert = UserFacingAlertState(
            title: title,
            message: AppErrorMapper.userMessage(for: error, fallback: fallback)
        )
    }

    private func incrementRebuildPresentationWaiter(configId: UUID) {
        rebuildPresentationState.beginRebuild(configId: configId)
        syncRebuildPresentationState()
    }

    private func decrementRebuildPresentationWaiter(configId: UUID) {
        rebuildPresentationState.finishRebuild(configId: configId)
        syncRebuildPresentationState()
    }

    private func scheduleAppliedBadgeClear(configId: UUID) {
        appliedBadgeClearTasksByConfigId[configId]?.cancel()
        appliedBadgeClearTasksByConfigId[configId] = Task { @MainActor [weak self, appliedBadgeClock, appliedBadgeDisplayDuration] in
            do {
                try await appliedBadgeClock.sleep(for: appliedBadgeDisplayDuration)
            } catch {
                return
            }
            guard let self else { return }
            self.rebuildPresentationState.clearRecentApply(configId: configId)
            self.syncRebuildPresentationState()
            self.appliedBadgeClearTasksByConfigId[configId] = nil
        }
    }

    private func clearAllRebuildPresentationState() {
        let allConfigIds = rebuildPresentationState.allConfigIds(
            extra: Set(rebuildTasksByConfigId.keys).union(Set(appliedBadgeClearTasksByConfigId.keys))
        )

        for configId in allConfigIds {
            clearRebuildPresentationState(configId: configId)
        }
    }

    private func requestSnapshotRefresh() {
        guard let observability else { return }
        Task {
            await observability.refreshSnapshot(reason: .virtualDisplayStateChanged)
        }
    }

    private func recordEvent(
        severity: ObservabilitySeverity,
        operation: String,
        message: String,
        metadata: [String: String],
        deduplicationKey: String? = nil
    ) async {
        await observability?.record(
            ObservabilityEvent(
                severity: severity,
                subsystem: .virtualDisplay,
                operation: operation,
                message: message,
                metadata: metadata,
                deduplicationKey: deduplicationKey
            )
        )
    }
}
