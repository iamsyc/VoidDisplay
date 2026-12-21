@testable import VoidDisplayFoundation
@testable import VoidDisplayObservability
@testable import VoidDisplayRuntime
import Foundation

func createRequest(
    displayName: String,
    serialNumber: UInt32
) -> DisplayRuntimeVirtualDisplayCreateRequest {
    .init(
        displayName: displayName,
        serialNumber: serialNumber,
        physicalWidthMillimeters: 600,
        physicalHeightMillimeters: 340,
        maximumPixelWidth: 1920,
        maximumPixelHeight: 1080,
        modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
        source: .createVirtualDisplaySheet
    )
}

func createCommandResult(
    transactionID: DisplayRuntimeTransactionID = DisplayRuntimeTransactionID(),
    createdConfigID: UUID? = UUID(),
    serialNumber: UInt32,
    persistenceOutcome: DisplayRuntimePersistenceOutcome = .saved,
    runtimeCreationOutcome: DisplayRuntimeVirtualDisplayCommandOutcome = .succeeded,
    rollbackOutcome: DisplayRuntimePersistenceOutcome = .notAttempted,
    physicalWidthMillimeters: UInt32 = 600,
    physicalHeightMillimeters: UInt32 = 340,
    modeCount: Int = 1,
    restoreOnLogin: Bool = true,
    maximumPixelWidth: UInt32 = 1920,
    maximumPixelHeight: UInt32 = 1080
) -> DisplayRuntimeVirtualDisplayCreateCommandResult {
    DisplayRuntimeVirtualDisplayCreateCommandResult(
        transactionID: transactionID,
        createdConfigID: createdConfigID,
        serialNumber: serialNumber,
        persistenceOutcome: persistenceOutcome,
        runtimeCreationOutcome: runtimeCreationOutcome,
        rollbackOutcome: rollbackOutcome,
        createdConfigEvidence: .init(
            id: createdConfigID,
            serialNumber: serialNumber,
            restoreOnLogin: restoreOnLogin,
            physicalWidthMillimeters: physicalWidthMillimeters,
            physicalHeightMillimeters: physicalHeightMillimeters,
            modeCount: modeCount,
            maximumPixelWidth: maximumPixelWidth,
            maximumPixelHeight: maximumPixelHeight
        )
    )
}

func deleteCommandResult(
    transactionID: DisplayRuntimeTransactionID = DisplayRuntimeTransactionID(),
    configID: UUID,
    targetWasRunning: Bool = false,
    preDisplayID: DisplayRuntimeDisplayID? = nil,
    postDisplayID: DisplayRuntimeDisplayID? = nil,
    persistenceOutcome: DisplayRuntimePersistenceOutcome = .saved,
    virtualDisplayCommandOutcome: DisplayRuntimeVirtualDisplayCommandOutcome = .succeeded,
    runtimeTrackingClearOutcome: DisplayRuntimeVirtualDisplayRuntimeTrackingClearOutcome = .cleared
) -> DisplayRuntimeVirtualDisplayDeleteCommandResult {
    DisplayRuntimeVirtualDisplayDeleteCommandResult(
        transactionID: transactionID,
        configID: configID,
        targetWasRunning: targetWasRunning,
        preDisplayID: preDisplayID,
        postDisplayID: postDisplayID,
        persistenceOutcome: persistenceOutcome,
        virtualDisplayCommandOutcome: virtualDisplayCommandOutcome,
        runtimeTrackingClearOutcome: runtimeTrackingClearOutcome
    )
}

func rebuildCommandResult(
    configID: UUID,
    preDisplayID: DisplayRuntimeDisplayID? = nil,
    postDisplayID: DisplayRuntimeDisplayID? = nil
) -> DisplayRuntimeVirtualDisplayRebuildCommandResult {
    DisplayRuntimeVirtualDisplayRebuildCommandResult(
        configID: configID,
        preDisplayID: preDisplayID,
        postDisplayID: postDisplayID
    )
}

func lifecycleCommandResult(
    configID: UUID,
    isRunning: Bool,
    preDisplayID: DisplayRuntimeDisplayID?,
    postDisplayID: DisplayRuntimeDisplayID?
) -> DisplayRuntimeVirtualDisplayLifecycleCommandResult {
    DisplayRuntimeVirtualDisplayLifecycleCommandResult(
        configID: configID,
        isRunning: isRunning,
        preDisplayID: preDisplayID,
        postDisplayID: postDisplayID
    )
}

func editRebuildSaveCommandResult(
    previousConfigForCompensation: DisplayRuntimeVirtualDisplayConfigEditDTO,
    previousRuntimeConfig: DisplayRuntimeVirtualDisplayConfigEditDTO? = nil,
    previousMode: DisplayRuntimeVirtualDisplayMode? = nil,
    savedConfig: DisplayRuntimeVirtualDisplayConfigEditDTO? = nil,
    persistenceOutcome: DisplayRuntimePersistenceOutcome = .saved
) -> DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult {
    let savedConfig = savedConfig ?? previousConfigForCompensation
    return DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult(
        configID: savedConfig.id,
        persistenceOutcome: persistenceOutcome,
        previousConfigForCompensation: previousConfigForCompensation,
        previousRuntimeConfigForCompensation: previousRuntimeConfig ?? previousConfigForCompensation,
        previousModeForCompensation: previousMode,
        savedConfigEvidence: .init(config: savedConfig)
    )
}

func persistenceCommandResult(
    configID: UUID,
    persistenceOutcome: DisplayRuntimePersistenceOutcome
) -> DisplayRuntimeVirtualDisplayPersistenceCommandResult {
    DisplayRuntimeVirtualDisplayPersistenceCommandResult(
        configID: configID,
        persistenceOutcome: persistenceOutcome
    )
}

func startupRestoreConfig(
    id: UUID,
    serial: UInt32,
    restoreOnLogin: Bool = true,
    physicalWidthMillimeters: UInt32 = 600,
    physicalHeightMillimeters: UInt32 = 340,
    modeCount: Int = 1,
    maximumPixelWidth: UInt32 = 1920,
    maximumPixelHeight: UInt32 = 1080
) -> DisplayRuntimeStartupRestoreConfig {
    DisplayRuntimeStartupRestoreConfig(
        id: id,
        restoreOnLogin: restoreOnLogin,
        evidence: .init(
            id: id,
            serialNumber: serial,
            restoreOnLogin: restoreOnLogin,
            physicalWidthMillimeters: physicalWidthMillimeters,
            physicalHeightMillimeters: physicalHeightMillimeters,
            modeCount: modeCount,
            maximumPixelWidth: maximumPixelWidth,
            maximumPixelHeight: maximumPixelHeight
        )
    )
}

func startupRestoreCommandResult(
    transactionID: DisplayRuntimeTransactionID = DisplayRuntimeTransactionID(),
    configID: UUID,
    preDisplayID: DisplayRuntimeDisplayID? = nil,
    postDisplayID: DisplayRuntimeDisplayID? = 9001,
    restoreOutcome: DisplayRuntimeVirtualDisplayCommandOutcome = .succeeded,
    didProduceVerifiableSideEffect: Bool = true,
    failureReason: String? = nil,
    underlyingDomain: String? = nil,
    underlyingCode: Int? = nil,
    compensationOutcome: DisplayRuntimeVirtualDisplayCommandOutcome = .notAttempted,
    compensationFailureReason: String? = nil
) -> DisplayRuntimeStartupRestoreCommandResult {
    DisplayRuntimeStartupRestoreCommandResult(
        transactionID: transactionID,
        configID: configID,
        preDisplayID: preDisplayID,
        postDisplayID: postDisplayID,
        restoreOutcome: restoreOutcome,
        didProduceVerifiableSideEffect: didProduceVerifiableSideEffect,
        failureReason: failureReason,
        underlyingDomain: underlyingDomain,
        underlyingCode: underlyingCode,
        compensationOutcome: compensationOutcome,
        compensationFailureReason: compensationFailureReason
    )
}
