import CoreGraphics
import Foundation
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

@MainActor
package final class DisplayRuntimeVirtualDisplayAdapter: DisplayRuntimeVirtualDisplayProviding, DisplayRuntimeVirtualDisplayCommanding, DisplayRuntimeStartupRestoreCommanding {
    let commandFacade: any VirtualDisplayFacade
    var modeTrial: ModeTrial?

    package init(commandFacade: any VirtualDisplayFacade) {
        self.commandFacade = commandFacade
    }

    package func makeVirtualDisplaySnapshot() -> DisplayRuntimeVirtualDisplaySnapshot {
        DisplayRuntimeVirtualDisplaySnapshot(
            commandSnapshot: commandFacade.snapshot,
            companions: commandFacade.companionCoordinator?.activeCompanionByPhysicalDisplayID.values.map { $0 } ?? []
        )
    }

    package func setPrimary(_ target: DisplayRuntimePrimaryTarget) -> DisplayRuntimePrimaryResult {
        let selection: PrimaryDisplayTarget = switch target {
        case .independent(let id): .independent(id)
        case .physical(let id): .physical(id)
        }
        return DisplayRuntimePrimaryResult(commandFacade.setPrimary(selection))
    }

    package func restorePreferredPrimary(after configID: UUID?) -> DisplayRuntimePrimaryResult? {
        commandFacade.restorePreferredPrimary(after: configID).map(DisplayRuntimePrimaryResult.init)
    }

    package func activeConfig(_ configID: UUID) -> DisplayRuntimeVirtualDisplayConfigEditDTO? {
        commandFacade.snapshot.managedDisplays.first { $0.configId == configID && $0.isLiveRuntime }?
            .activeConfig.map(DisplayRuntimeVirtualDisplayConfigEditDTO.init(adapterConfig:))
    }

    package func preflightUpdate(
        _ request: DisplayRuntimeVirtualDisplayEditRebuildRequest
    ) -> DisplayRuntimeVirtualDisplayUpdatePlan {
        .init(commandFacade.preflightUpdate(VirtualDisplayConfig(editDTO: request.editedConfig)))
    }

    package func applyVirtualDisplayEdit(
        configID: UUID, plan: DisplayRuntimeVirtualDisplayUpdatePlan, expectedConfigFingerprint: String
    ) async throws {
        do {
            try await commandFacade.applyVirtualDisplayEdit(
                configId: configID, plan: plan.driverPlan, expectedConfigFingerprint: expectedConfigFingerprint
            )
        } catch VirtualDisplayEditRebuildPersistenceError.editRequestStale {
            throw DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale
        } catch VirtualDisplayOperationError.updatePlanChanged {
            throw DisplayRuntimeUpdatePlanChanged()
        }
    }

    package func rebuildVirtualDisplay(
        configID: UUID
    ) async throws -> DisplayRuntimeVirtualDisplayRebuildCommandResult {
        let preDisplayID = commandFacade.snapshot.runtimeDisplayIDByConfigId[configID]
        do {
            try await commandFacade.rebuildVirtualDisplay(configId: configID)
        } catch VirtualDisplayOperationError.updatePlanChanged {
            throw DisplayRuntimeUpdatePlanChanged()
        }
        let snapshot = commandFacade.snapshot
        return DisplayRuntimeVirtualDisplayRebuildCommandResult(
            configID: configID,
            preDisplayID: preDisplayID,
            postDisplayID: snapshot.runtimeDisplayIDByConfigId[configID]
        )
    }

    package func saveConfigForRebuild(
        request: DisplayRuntimeVirtualDisplayEditRebuildRequest, plan: DisplayRuntimeVirtualDisplayUpdatePlan
    ) async throws -> DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult {
        let updated = VirtualDisplayConfig(editDTO: request.editedConfig)
        do {
            guard let previous = commandFacade.configForEditRebuild(updated.id) else {
                throw VirtualDisplayOperationError.configNotFound
            }
            let active = commandFacade.snapshot.managedDisplays.first { $0.configId == updated.id && $0.isLiveRuntime }
            try commandFacade.updateConfig(
                updated, expectedConfigFingerprint: request.expectedConfigFingerprint,
                write: plan == .unchanged ? .save : .stage(request.transactionID.rawValue)
            )
            return DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult(
                configID: updated.id,
                persistenceOutcome: .saved,
                previousConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO(adapterConfig: previous),
                previousRuntimeConfigForCompensation: active?.activeConfig.map(DisplayRuntimeVirtualDisplayConfigEditDTO.init(adapterConfig:)),
                previousModeForCompensation: active?.currentMode.map(DisplayRuntimeVirtualDisplayMode.init(adapterMode:)),
                savedConfigEvidence: DisplayRuntimeVirtualDisplayConfigEvidence(
                    config: DisplayRuntimeVirtualDisplayConfigEditDTO(adapterConfig: updated)
                )
            )
        } catch VirtualDisplayEditRebuildPersistenceError.editRequestStale {
            throw DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale
        }
    }

    package func confirmConfigEdit(transactionID: DisplayRuntimeTransactionID) throws {
        try commandFacade.confirmEdit(transactionID: transactionID.rawValue)
    }

    package func restoreConfigAfterFailedEdit(
        request: DisplayRuntimeVirtualDisplayEditRebuildRestoreCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayPersistenceCommandResult {
        let previous = VirtualDisplayConfig(editDTO: request.previousConfigForCompensation)
        try commandFacade.updateConfig(
            previous, expectedConfigFingerprint: request.expectedConfigFingerprint, write: .rollback(request.transactionID.rawValue)
        )
        return DisplayRuntimeVirtualDisplayPersistenceCommandResult(
            configID: previous.id,
            persistenceOutcome: .rolledBack
        )
    }

    package func restoreVirtualDisplayRuntime(
        _ config: DisplayRuntimeVirtualDisplayConfigEditDTO,
        mode: DisplayRuntimeVirtualDisplayMode?
    ) async throws {
        try await commandFacade.restoreVirtualDisplayRuntime(
            VirtualDisplayConfig(editDTO: config),
            mode: mode.map {
                .init(width: $0.width, height: $0.height, refreshRate: $0.refreshRate, enableHiDPI: $0.enableHiDPI)
            }
        )
    }

    package func enableVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayLifecycleCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayLifecycleCommandResult {
        let result = try await commandFacade.enableRuntimeDisplay(request.configID)
        return DisplayRuntimeVirtualDisplayLifecycleCommandResult(
            lowerResult: result,
            request: request
        )
    }

    package func disableVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayLifecycleCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayLifecycleCommandResult {
        let result = try await commandFacade.disableRuntimeDisplayByConfig(request.configID)
        return DisplayRuntimeVirtualDisplayLifecycleCommandResult(
            lowerResult: result,
            request: request
        )
    }

    package func createVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayCreateRequest
    ) async throws -> DisplayRuntimeVirtualDisplayCreateCommandResult {
        do {
            let result = try await commandFacade.createDisplayCommand(
                name: request.displayName,
                serialNum: request.serialNumber,
                physicalSize: CGSize(
                    width: CGFloat(request.physicalWidthMillimeters),
                    height: CGFloat(request.physicalHeightMillimeters)
                ),
                maxPixels: (
                    width: request.maximumPixelWidth,
                    height: request.maximumPixelHeight
                ),
                modes: request.modes.resolutionSelections,
                rendering: .init(request.rendering),
                enableImmediately: request.enableImmediately,
                restoreOnLogin: request.restoreOnLogin
            )
            return DisplayRuntimeVirtualDisplayCreateCommandResult(
                transactionID: request.transactionID,
                lowerResult: result,
                request: request
            )
        } catch let failure as VirtualDisplayCreateCommandFailure {
            throw DisplayRuntimeVirtualDisplayCreateCommandError(
                reason: failure.reason,
                result: DisplayRuntimeVirtualDisplayCreateCommandResult(
                    transactionID: request.transactionID,
                    lowerResult: failure.result,
                    request: request
                )
            )
        }
    }

    package func deleteVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayDeleteCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayDeleteCommandResult {
        do {
            let result = try await commandFacade.deleteDisplayCommand(request.configID)
            return DisplayRuntimeVirtualDisplayDeleteCommandResult(
                transactionID: request.transactionID,
                lowerResult: result
            )
        } catch let failure as VirtualDisplayDeleteCommandFailure {
            throw DisplayRuntimeVirtualDisplayDeleteCommandError(
                reason: failure.reason,
                result: DisplayRuntimeVirtualDisplayDeleteCommandResult(
                    transactionID: request.transactionID,
                    lowerResult: failure.result
                )
            )
        }
    }

    package func loadPersistedVirtualDisplayConfigsForStartupRestore()
        async -> DisplayRuntimeStartupRestoreConfigLoadResult
    {
        let result = commandFacade.loadPersistedVirtualDisplayConfigsForStartupRestoreCommand()
        return DisplayRuntimeStartupRestoreConfigLoadResult(lowerResult: result)
    }

    package func restoreVirtualDisplayForStartup(
        request: DisplayRuntimeStartupRestoreCommandRequest
    ) async throws -> DisplayRuntimeStartupRestoreCommandResult {
        let lowerRequest = VirtualDisplayStartupRestoreCommandRequest(runtimeRequest: request)
        let result = await commandFacade.restoreVirtualDisplayForStartupCommand(lowerRequest)
        return DisplayRuntimeStartupRestoreCommandResult(
            runtimeRequest: request,
            lowerResult: result
        )
    }
}
