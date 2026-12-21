import CoreGraphics
import Foundation
import VoidDisplayFoundation
import VoidDisplayObservability

@MainActor
extension VirtualDisplayOrchestrator {
    package func setPrimary(_ target: PrimaryDisplayTarget) -> PrimaryDisplayResult {
        PrimaryDisplayCoordinator(orchestrator: self, catalog: physicalCatalog).setPrimary(target)
    }

    package func restorePreferredPrimary(after configID: UUID?) -> PrimaryDisplayResult? {
        PrimaryDisplayCoordinator(orchestrator: self, catalog: physicalCatalog).restorePreferredPrimary(after: configID)
    }

    // MARK: - Create

    @discardableResult
    package func createDisplayCommand(
        name: String,
        serialNum: UInt32,
        physicalSize: CGSize,
        maxPixels: (width: UInt32, height: UInt32),
        modes: [ResolutionSelection],
        rendering: VirtualDisplayRendering = .init(),
        enableImmediately: Bool = true,
        restoreOnLogin: Bool = true
    ) async throws -> VirtualDisplayCreateCommandResult {
        try runtimeTracker.requireAvailableSerial(serialNum)
        if configManager.allConfigs().contains(where: { $0.serialNum == serialNum }) {
            throw VirtualDisplayOperationError.duplicateSerialNumber(serialNum)
        }

        guard !modes.isEmpty else {
            throw VirtualDisplayOperationError.invalidConfiguration(String(localized: "At least one resolution mode is required."))
        }

        let config = VirtualDisplayConfig(
            displayName: name,
            serialNum: serialNum,
            physicalWidth: Int(physicalSize.width),
            physicalHeight: Int(physicalSize.height),
            modes: modes.map {
                VirtualDisplayConfig.ModeConfig(
                    width: $0.width,
                    height: $0.height,
                    refreshRate: $0.refreshRate,
                    enableHiDPI: $0.enableHiDPI
                )
            },
            rendering: rendering,
            restoreOnLogin: restoreOnLogin
        )

        do {
            try configManager.appendConfig(config)
        } catch {
            let result = VirtualDisplayCreateCommandResult(
                createdConfigID: nil,
                persistenceOutcome: .failed,
                runtimeCreationOutcome: .notAttempted,
                rollbackOutcome: .notAttempted
            )
            throw VirtualDisplayCreateCommandFailure(
                reason: "config_append_failed",
                result: result,
                underlyingError: error
            )
        }

        guard enableImmediately else {
            return VirtualDisplayCreateCommandResult(
                createdConfigID: config.id, persistenceOutcome: .saved,
                runtimeCreationOutcome: .notAttempted, rollbackOutcome: .notAttempted
            )
        }

        do {
            _ = try await runtimeTracker.createRuntimeDisplay(from: config, maxPixels: maxPixels)
            return VirtualDisplayCreateCommandResult(
                createdConfigID: config.id,
                persistenceOutcome: .saved,
                runtimeCreationOutcome: .succeeded,
                rollbackOutcome: .notAttempted
            )
        } catch {
            let creationError = error
            AppLog.virtualDisplay.error(
                "Create display failed (displayName: \(name, privacy: .public), serial: \(serialNum, privacy: .public)): \(String(describing: creationError), privacy: .public)"
            )
            do {
                try configManager.rollbackAppendedConfig(config.id)
            } catch let rollbackError {
                AppErrorMapper.logFailure(
                    "Rollback appended virtual display config",
                    error: rollbackError,
                    logger: AppLog.persistence
                )
                let persistenceRecoveryError = VirtualDisplayOperationError.persistenceRecoveryFailed(
                    String(
                        localized: "Create failed and the config rollback could not be saved. Check config file permissions or reset the config file."
                    )
                )
                let result = VirtualDisplayCreateCommandResult(
                    createdConfigID: config.id,
                    persistenceOutcome: .rollbackFailed,
                    runtimeCreationOutcome: .failed,
                    rollbackOutcome: .rollbackFailed
                )
                throw VirtualDisplayCreateCommandFailure(
                    reason: "persistenceRecoveryFailed",
                    result: result,
                    underlyingError: persistenceRecoveryError
                )
            }
            let result = VirtualDisplayCreateCommandResult(
                createdConfigID: config.id,
                persistenceOutcome: .rolledBack,
                runtimeCreationOutcome: .failed,
                rollbackOutcome: .rolledBack
            )
            throw VirtualDisplayCreateCommandFailure(
                reason: "runtime_creation_failed",
                result: result,
                underlyingError: creationError
            )
        }
    }

    @discardableResult
    package func reorderConfigs(orderedIDs: [UUID]) throws -> Bool {
        try configManager.reorderConfigs(orderedIDs: orderedIDs)
    }

    package func switchActiveMode(for configID: UUID, generation: UInt64, mode: VirtualDisplayConfig.ModeConfig) async -> Bool {
        guard runtimeTracker.runtimeGeneration(for: configID) == generation,
              let active = runtimeTracker.activeDescriptor(for: configID),
              let displayID = runtimeTracker.runtimeDisplayID(for: configID),
              mirrorConfigurator.readMode(displayID: displayID, serialNumber: active.serialNumber) != nil else { return false }
        do {
            try await runtimeTracker.switchMode(for: configID, to: mode)
        } catch {
            return false
        }
        guard runtimeTracker.runtimeGeneration(for: configID) == generation,
           runtimeTracker.runtimeDisplayID(for: configID) == displayID,
           let actual = mirrorConfigurator.readMode(displayID: displayID, serialNumber: active.serialNumber) else {
            return false
        }
        return mode.matches(actual)
    }

    package func shutdownDisplays() {
        companionCoordinator?.shutdown()
        runtimeTracker.resetAll()
    }

    // MARK: - Disable

    package func setRestoreOnLogin(_ configId: UUID, enabled: Bool) throws {
        try configManager.setRestoreOnLogin(configId, enabled: enabled)
    }

    package func disableRuntimeDisplayByConfig(_ configId: UUID) async throws -> VirtualDisplayLifecycleCommandResult {
        guard let config = configManager.config(id: configId) else {
            throw VirtualDisplayOperationError.configNotFound
        }

        let preDisplayID = runtimeTracker.runtimeDisplayID(for: configId)

        let runtimeSerialNum = runtimeTracker.runtimeSerialNum(
            for: configId,
            fallback: config.serialNum
        )
        let topology = currentTopologySnapshot()
        let disablingMain = preDisplayID != nil && preDisplayID == topology?.mainDisplayID
        AppLog.virtualDisplay.notice(
            "Disable-by-config requested (config: \(configId.uuidString, privacy: .public), serial: \(runtimeSerialNum, privacy: .public), runtimeDisplayID: \(String(describing: preDisplayID), privacy: .public), disablingMain: \(disablingMain, privacy: .public))."
        )
        logTopologySnapshot("disableRuntimeDisplayByConfig:pre-clear", snapshot: topology)
        if disablingMain {
            runtimeTracker.stoppedPrimaryIDs.insert(configId)
        }
        try await runtimeTracker.releaseRuntimeDisplay(configId: configId, keepGeneration: true)
        return VirtualDisplayLifecycleCommandResult(
            configID: configId,
            isRunning: false,
            preDisplayID: preDisplayID,
            postDisplayID: runtimeTracker.runtimeDisplayID(for: configId)
        )
    }

    // MARK: - Enable

    package func enableRuntimeDisplay(_ configId: UUID) async throws -> VirtualDisplayLifecycleCommandResult {
        let result = try await enableCoordinator.enableRuntimeDisplay(configId)
        if let config = configManager.config(id: configId) { configManager.recordRestoreResult(for: config) }
        return result
    }

    // MARK: - Destroy

    package func deleteDisplayCommand(_ configId: UUID) async throws -> VirtualDisplayDeleteCommandResult {
        guard configManager.config(id: configId) != nil else {
            let result = VirtualDisplayDeleteCommandResult(
                configID: configId,
                targetWasRunning: false,
                preDisplayID: nil,
                postDisplayID: nil,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .failed,
                runtimeTrackingClearOutcome: .notAttempted
            )
            throw VirtualDisplayDeleteCommandFailure(
                reason: "config_not_found",
                result: result,
                underlyingError: VirtualDisplayOperationError.configNotFound
            )
        }
        let preDisplayID = runtimeTracker.runtimeDisplayID(for: configId)
        let targetWasRunning = runtimeTracker.isVirtualDisplayRunning(configId: configId)
            || preDisplayID != nil
        do {
            try configManager.removeConfig(configId)
        } catch {
            let result = VirtualDisplayDeleteCommandResult(
                configID: configId,
                targetWasRunning: targetWasRunning,
                preDisplayID: preDisplayID,
                postDisplayID: runtimeTracker.runtimeDisplayID(for: configId),
                persistenceOutcome: .failed,
                virtualDisplayCommandOutcome: .failed,
                runtimeTrackingClearOutcome: .notAttempted
            )
            throw VirtualDisplayDeleteCommandFailure(
                reason: "config_delete_failed",
                result: result,
                underlyingError: error
            )
        }
        runtimeTracker.stoppedPrimaryIDs.remove(configId)
        do {
            try await runtimeTracker.releaseRuntimeDisplay(configId: configId, keepGeneration: false)
        } catch {
            throw VirtualDisplayDeleteCommandFailure(
                reason: "runtime_release_failed",
                result: .init(
                    configID: configId,
                    targetWasRunning: targetWasRunning,
                    preDisplayID: preDisplayID,
                    postDisplayID: runtimeTracker.runtimeDisplayID(for: configId),
                    persistenceOutcome: .saved,
                    virtualDisplayCommandOutcome: .failed,
                    runtimeTrackingClearOutcome: .cleared
                ),
                underlyingError: error
            )
        }
        return VirtualDisplayDeleteCommandResult(
            configID: configId,
            targetWasRunning: targetWasRunning,
            preDisplayID: preDisplayID,
            postDisplayID: runtimeTracker.runtimeDisplayID(for: configId),
            persistenceOutcome: .saved,
            virtualDisplayCommandOutcome: .succeeded,
            runtimeTrackingClearOutcome: .cleared
        )
    }

}
