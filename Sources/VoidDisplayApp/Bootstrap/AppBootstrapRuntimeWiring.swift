import VoidDisplayCapture
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay
import Foundation

extension AppBootstrap {
    static func wireRuntime(
        runtime: AppBootstrapRuntimeBundle,
        captureSharing: AppBootstrapCaptureSharingBundle,
        capturePerformancePreferences: CapturePerformancePreferences
    ) {
        configureCapturePerformanceSync(
            runtime: runtime.displayRuntime,
            captureRegistry: captureSharing.captureRegistry,
            preferences: capturePerformancePreferences
        )
        runtime.sharingAdapter.configureLANWebViewDemandSync(runtime: runtime.displayRuntime)
    }

    private static func configureCapturePerformanceSync(
        runtime: DisplayRuntime,
        captureRegistry: DisplayCaptureRegistry,
        preferences: CapturePerformancePreferences
    ) {
        preferences.onModeChanged = { [weak runtime, weak preferences] mode in
            Task { @MainActor in
                await captureRegistry.updatePerformanceMode(mode)
                guard preferences?.mode == mode else { return }
                await runtime?.updateConsumerPowerProfile(mode.runtimeCapturePowerProfile)
            }
        }
    }

    static func makeVirtualDisplayRuntimeExecutors(
        runtime: DisplayRuntime
    ) -> VirtualDisplayRuntimeExecutors {
        VirtualDisplayRuntimeExecutors(
            rebuild: { configID, source in
                try await performRuntimeOperation(operation: .rebuild) {
                    let result = try await runtime.rebuildVirtualDisplay(
                        configID: configID,
                        source: DisplayRuntimeTransactionSource(source)
                    )
                    try requireSuccessfulRuntimeResult(
                        status: result.status,
                        commandSucceeded: result.virtualDisplayCommandSucceeded,
                        operation: .rebuild
                    )
                }
            },
            setRunning: { configID, enabled, source in
                let operation = DisplayRuntimeExecutorError.Operation.setRunning(enabled)
                try await performRuntimeOperation(operation: operation) {
                    let result = try await runtime.setVirtualDisplayRunning(
                        configID: configID,
                        enabled: enabled,
                        source: DisplayRuntimeTransactionSource(source)
                    )
                    try requireSuccessfulRuntimeResult(
                        status: result.status,
                        commandSucceeded: result.virtualDisplayCommandSucceeded,
                        operation: operation
                    )
                }
            },
            editAndRebuild: { updatedConfig, expectedConfigFingerprint, source in
                let operation = DisplayRuntimeExecutorError.Operation.editAndRebuild
                return try await performRuntimeOperation(operation: operation) {
                    let runtimeSource = DisplayRuntimeTransactionSource(source)
                    let runtimeHandle = try await runtime.saveVirtualDisplayConfigAndRebuild(
                        request: DisplayRuntimeVirtualDisplayEditRebuildRequest(
                            editedConfig: DisplayRuntimeVirtualDisplayConfigEditDTO(adapterConfig: updatedConfig),
                            expectedConfigFingerprint: expectedConfigFingerprint,
                            source: runtimeSource
                        ),
                        source: runtimeSource
                    )
                    return VirtualDisplayEditRebuildOperation(
                        saveTask: Task { @MainActor in
                            try await performRuntimeOperation(operation: operation) {
                                _ = try await runtimeHandle.waitForSaveGate()
                            }
                        },
                        completionTask: Task { @MainActor in
                            try await performRuntimeOperation(operation: operation) {
                                let result = try await runtimeHandle.waitForTerminalResult()
                                try requireSuccessfulRuntimeResult(
                                    status: result.status,
                                    commandSucceeded: result.virtualDisplayCommandSucceeded,
                                    operation: operation
                                )
                            }
                        }
                    )
                }
            },
            create: { request in
                try await performRuntimeOperation(operation: .create) {
                    let source = DisplayRuntimeTransactionSource.createVirtualDisplaySheet
                    let result = try await runtime.createVirtualDisplay(
                        request: DisplayRuntimeVirtualDisplayCreateRequest(request: request, source: source),
                        source: source
                    )
                    if let id = result.createdConfigID, result.status != .completed {
                        throw DisplayCreationFailure(
                            configID: id,
                            recoveryFailed: result.hasRecoveryFailures,
                            errorDescription: result.hasRecoveryFailures
                                ? VirtualDisplayInterruption.recoveryFailed.errorDescription
                                : String(localized: "Create failed.")
                        )
                    }
                    try requireSuccessfulRuntimeResult(
                        status: result.status,
                        commandSucceeded: result.persistenceOutcome == .saved,
                        operation: .create
                    )
                    return try requireCreatedConfigID(result.createdConfigID)
                }
            },
            delete: { configID in
                try await performRuntimeOperation(operation: .delete) {
                    let result = try await runtime.deleteVirtualDisplay(
                        configID: configID,
                        source: .deleteVirtualDisplayConfirmation
                    )
                    try requireSuccessfulRuntimeResult(
                        status: result.status,
                        commandSucceeded: result.virtualDisplayCommandOutcome == .succeeded,
                        operation: .delete
                    )
                }
            }
        )
    }

    static func performRuntimeOperation<Result>(
        operation: DisplayRuntimeExecutorError.Operation,
        _ body: () async throws -> Result
    ) async throws -> Result {
        do {
            return try await body()
        } catch DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        } catch let failure as DisplayRuntimeVirtualDisplayCreateCommandError {
            guard let id = failure.result.createdConfigID else {
                throw DisplayRuntimeExecutorError(operation: .create, reason: failure.reason, underlyingError: failure)
            }
            let rollbackFailed = failure.result.rollbackOutcome == .rollbackFailed
            throw DisplayCreationFailure(
                configID: id, recoveryFailed: rollbackFailed,
                errorDescription: rollbackFailed
                    ? String(localized: "Create failed and the config rollback could not be saved. Check config file permissions or reset the config file.")
                    : String(localized: "Create failed.")
            )
        } catch let failure as DisplayCreationFailure {
            throw failure
        } catch let interruption as VirtualDisplayInterruption {
            throw interruption
        } catch let error as DisplayRuntimeExecutorError {
            throw error
        } catch let error as CancellationError {
            throw DisplayRuntimeExecutorError(operation: operation, reason: "cancelled", underlyingError: error)
        } catch {
            throw DisplayRuntimeExecutorError(operation: operation, reason: "runtime_operation_failed", underlyingError: error)
        }
    }

    static func requireSuccessfulRuntimeResult(
        status: DisplayRuntimeTransactionStatus,
        commandSucceeded: Bool,
        operation: DisplayRuntimeExecutorError.Operation
    ) throws {
        switch status {
        case .awaitingConfirmation: throw VirtualDisplayInterruption.awaitingConfirmation
        case .cancelled: throw VirtualDisplayInterruption.cancelled
        case .restored: throw VirtualDisplayInterruption.restored
        case .completedWithRecoveryFailures, .recoveryFailed: throw VirtualDisplayInterruption.recoveryFailed
        default: break
        }
        guard commandSucceeded,
              status == .completed else {
            throw DisplayRuntimeExecutorError(
                operation: operation,
                reason: commandSucceeded ? status.rawValue : "virtual_display_command_failed"
            )
        }
    }

    static func requireCreatedConfigID(_ configID: UUID?) throws -> UUID {
        guard let configID else {
            throw DisplayRuntimeExecutorError(
                operation: .create,
                reason: "missing_created_config_id"
            )
        }
        return configID
    }
}
