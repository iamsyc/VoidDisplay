@testable import VoidDisplayFoundation
@testable import VoidDisplayObservability
@testable import VoidDisplayRuntime
import Foundation

@MainActor
final class FakeCatalogProvider: DisplayRuntimeCatalogProviding {
    var snapshot: DisplayRuntimeCatalogSnapshot

    init(snapshot: DisplayRuntimeCatalogSnapshot = .empty) {
        self.snapshot = snapshot
    }

    func makeCatalogSnapshot() -> DisplayRuntimeCatalogSnapshot {
        snapshot
    }

    func setSnapshot(_ snapshot: DisplayRuntimeCatalogSnapshot) {
        self.snapshot = snapshot
    }
}

struct DisplayRuntimeCatalogSubmitCall: Equatable {
    let intent: DisplayRuntimeCatalogRefreshIntent
}

@MainActor
final class FakeCaptureProvider: DisplayRuntimeCaptureProviding {
    let snapshot: DisplayRuntimeCaptureSnapshot

    init(snapshot: DisplayRuntimeCaptureSnapshot) {
        self.snapshot = snapshot
    }

    func makeCaptureSnapshot() -> DisplayRuntimeCaptureSnapshot {
        snapshot
    }
}

@MainActor
final class FakeSharingProvider: DisplayRuntimeSharingProviding {
    private var snapshot: DisplayRuntimeSharingSnapshot

    init(snapshot: DisplayRuntimeSharingSnapshot) {
        self.snapshot = snapshot
    }

    func makeSharingSnapshot() -> DisplayRuntimeSharingSnapshot {
        snapshot
    }

    func setSnapshot(_ snapshot: DisplayRuntimeSharingSnapshot) {
        self.snapshot = snapshot
    }
}

@MainActor
final class FakeVirtualDisplayProvider: DisplayRuntimeVirtualDisplayProviding {
    private var snapshot: DisplayRuntimeVirtualDisplaySnapshot

    init(snapshot: DisplayRuntimeVirtualDisplaySnapshot) {
        self.snapshot = snapshot
    }

    func makeVirtualDisplaySnapshot() -> DisplayRuntimeVirtualDisplaySnapshot {
        snapshot
    }

    func setSnapshot(_ snapshot: DisplayRuntimeVirtualDisplaySnapshot) {
        self.snapshot = snapshot
    }
}

@MainActor
final class FakeCatalogCommander: DisplayRuntimeCatalogProviding, DisplayRuntimeCatalogCommanding {
    private let recorder: RuntimeOperationRecorder?
    private let onRefresh: (() -> Void)?
    private var refreshResults: [DisplayRuntimeCatalogRefreshResult]
    private var submitContinuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var submitCallWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    var snapshot: DisplayRuntimeCatalogSnapshot
    var requestPermissionResult = true
    var refreshPermissionResults: [Bool]
    var shouldGateSubmitRefresh = false
    private(set) var requestPermissionCallCount = 0
    private(set) var refreshPermissionCallCount = 0
    private(set) var submitCalls: [DisplayRuntimeCatalogSubmitCall] = []
    private(set) var clearLoadErrorMessages: [String?] = []

    init(
        snapshot: DisplayRuntimeCatalogSnapshot = .empty,
        recorder: RuntimeOperationRecorder? = nil,
        refreshPermissionResults: [Bool] = [true],
        refreshResults: [DisplayRuntimeCatalogRefreshResult] = [.reusedSnapshot],
        onRefresh: (() -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.recorder = recorder
        self.refreshPermissionResults = refreshPermissionResults
        self.refreshResults = refreshResults
        self.onRefresh = onRefresh
    }

    func makeCatalogSnapshot() -> DisplayRuntimeCatalogSnapshot {
        snapshot
    }

    func requestPermission() -> Bool {
        requestPermissionCallCount += 1
        return requestPermissionResult
    }

    func refreshPermission() -> Bool {
        refreshPermissionCallCount += 1
        guard !refreshPermissionResults.isEmpty else { return true }
        return refreshPermissionResults.removeFirst()
    }

    func submitRefresh(
        intent: DisplayRuntimeCatalogRefreshIntent
    ) async -> DisplayRuntimeCatalogRefreshOutcome {
        submitCalls.append(.init(intent: intent))
        recorder?.append("refresh:\(intent.rawValue)")
        resumeSubmitCallWaiters()
        onRefresh?()
        let callIndex = submitCalls.count
        if shouldGateSubmitRefresh {
            await withCheckedContinuation { continuation in
                submitContinuations[callIndex] = continuation
            }
        }
        let result = refreshResults.count > 1
            ? refreshResults.removeFirst()
            : refreshResults.first ?? .reusedSnapshot
        return DisplayRuntimeCatalogRefreshOutcome(
            settlementID: UInt64(callIndex),
            result: result,
            catalog: snapshot
        )
    }

    func clearSnapshotForDeniedPermission(
        loadErrorMessage: String?
    ) async -> DisplayRuntimeCatalogRefreshOutcome {
        clearLoadErrorMessages.append(loadErrorMessage)
        let clearedSnapshot = DisplayRuntimeCatalogSnapshot(
            hasScreenCapturePermission: false,
            lastPreflightPermission: false,
            lastRequestPermission: snapshot.lastRequestPermission,
            isLoadingDisplays: false,
            hasLoadError: loadErrorMessage != nil,
            lastLoadError: nil,
            loadedDisplays: [],
            topologySignature: snapshot.topologySignature
        )
        snapshot = clearedSnapshot
        return DisplayRuntimeCatalogRefreshOutcome(
            settlementID: UInt64(submitCalls.count + clearLoadErrorMessages.count),
            result: .clearedSnapshot,
            catalog: clearedSnapshot
        )
    }

    func releaseSubmitRefresh(call: Int) {
        submitContinuations.removeValue(forKey: call)?.resume()
    }

    func waitForSubmitCalls(_ count: Int) async {
        guard submitCalls.count < count else { return }
        await withCheckedContinuation { continuation in
            submitCallWaiters[count, default: []].append(continuation)
        }
    }

    private func resumeSubmitCallWaiters() {
        let readyCounts = submitCallWaiters.keys.filter { submitCalls.count >= $0 }
        for count in readyCounts {
            let waiters = submitCallWaiters.removeValue(forKey: count) ?? []
            for waiter in waiters {
                waiter.resume()
            }
        }
    }
}

@MainActor
final class FakeSharingCommander: DisplayRuntimeSharingProviding, DisplayRuntimeSharingCommanding {
    private let recorder: RuntimeOperationRecorder?
    var snapshot: DisplayRuntimeSharingSnapshot
    private(set) var registeredDisplays: [[DisplayRuntimeShareableDisplayRegistration]] = []

    init(
        snapshot: DisplayRuntimeSharingSnapshot = .empty,
        recorder: RuntimeOperationRecorder? = nil
    ) {
        self.snapshot = snapshot
        self.recorder = recorder
    }

    func makeSharingSnapshot() -> DisplayRuntimeSharingSnapshot {
        snapshot
    }

    func registerShareableDisplays(_ displays: [DisplayRuntimeShareableDisplayRegistration]) {
        registeredDisplays.append(displays)
        let displayIDs = displays.map(\.displayID).sorted()
        recorder?.append("registerShareable:\(displayIDs.map(String.init).joined(separator: ","))")
    }

}

@MainActor
final class FakeCaptureCommander: DisplayRuntimeCaptureProviding {
    var snapshot: DisplayRuntimeCaptureSnapshot

    init(
        snapshot: DisplayRuntimeCaptureSnapshot = .empty
    ) {
        self.snapshot = snapshot
    }

    func makeCaptureSnapshot() -> DisplayRuntimeCaptureSnapshot {
        snapshot
    }
}

@MainActor
final class FakeObservabilityRecorder: DisplayRuntimeObservabilityRecording {
    private(set) var events: [DisplayRuntimeObservabilityEvent] = []
    private(set) var refreshReasons: [DisplayRuntimeObservabilityRefreshReason] = []
    private let onRefreshSnapshot: (@MainActor (DisplayRuntimeObservabilityRefreshReason) -> Void)?

    init(onRefreshSnapshot: (@MainActor () -> Void)? = nil) {
        if let onRefreshSnapshot {
            self.onRefreshSnapshot = { _ in
                onRefreshSnapshot()
            }
        } else {
            self.onRefreshSnapshot = nil
        }
    }

    init(
        onRefreshReason: @escaping @MainActor (DisplayRuntimeObservabilityRefreshReason) -> Void
    ) {
        onRefreshSnapshot = onRefreshReason
    }

    func record(_ event: DisplayRuntimeObservabilityEvent) async {
        events.append(event)
    }

    func refreshSnapshot(reason: DisplayRuntimeObservabilityRefreshReason) async {
        refreshReasons.append(reason)
        onRefreshSnapshot?(reason)
    }
}

@MainActor
final class FakeCaptureIntentCommander: DisplayRuntimeCaptureIntentCommanding {
    typealias ResultProvider = @MainActor (DisplayRuntimeCaptureIntent) -> DisplayRuntimeCaptureIntentApplyResult

    private(set) var intents: [DisplayRuntimeCaptureIntent] = []
    private(set) var returnedResults: [DisplayRuntimeCaptureIntentApplyResult] = []
    var shouldGateApply = false

    private let resultProvider: ResultProvider
    private let recorder: RuntimeOperationRecorder?
    private var applyContinuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var applyCallWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(
        recorder: RuntimeOperationRecorder? = nil,
        resultProvider: @escaping ResultProvider = {
            .applied(revision: $0.revision)
        }
    ) {
        self.recorder = recorder
        self.resultProvider = resultProvider
    }

    func applyPreviewCaptureIntent(
        _ intent: DisplayRuntimeCaptureIntent
    ) async -> DisplayRuntimeCaptureIntentApplyResult {
        recorder?.append("applyPreview:\(intent.kind.rawValue)")
        return await apply(intent)
    }

    func applyLANWebViewCaptureIntent(
        _ intent: DisplayRuntimeCaptureIntent
    ) async -> DisplayRuntimeCaptureIntentApplyResult {
        recorder?.append("applyLAN:\(intent.kind.rawValue)")
        return await apply(intent)
    }

    func waitForApplyCalls(_ count: Int) async {
        guard intents.count < count else { return }
        await withCheckedContinuation { continuation in
            applyCallWaiters[count, default: []].append(continuation)
        }
    }

    func releaseApply(call: Int) {
        applyContinuations.removeValue(forKey: call)?.resume()
    }

    private func apply(_ intent: DisplayRuntimeCaptureIntent) async -> DisplayRuntimeCaptureIntentApplyResult {
        intents.append(intent)
        let callIndex = intents.count
        resumeApplyCallWaiters()
        if shouldGateApply {
            await withCheckedContinuation { continuation in
                applyContinuations[callIndex] = continuation
            }
        }
        let result = resultProvider(intent)
        returnedResults.append(result)
        return result
    }

    private func resumeApplyCallWaiters() {
        let readyCounts = applyCallWaiters.keys.filter { intents.count >= $0 }
        for count in readyCounts {
            let waiters = applyCallWaiters.removeValue(forKey: count) ?? []
            for waiter in waiters {
                waiter.resume()
            }
        }
    }
}

@discardableResult
func attachConsumerForTesting(
    _ runtime: DisplayRuntime,
    surfaceIdentity: DisplaySurfaceIdentity,
    kind: DisplaySurfaceConsumerKind,
    owner: DisplayRuntimeConsumerOwner,
    demand: DisplayRuntimeConsumerDemand
) async -> DisplayRuntimeConsumerLease {
    let outcome: DisplayRuntimeConsumerAttachOutcome
    switch kind {
    case .preview:
        outcome = await runtime.attachPreviewConsumer(
            surfaceIdentity: surfaceIdentity,
            owner: owner,
            demand: demand
        )
    case .lanWebView:
        outcome = await runtime.attachLANWebViewConsumer(
            surfaceIdentity: surfaceIdentity,
            owner: owner,
            demand: demand
        )
    }
    switch outcome {
    case let .attached(lease, _):
        return lease
    case let .rejected(failureCode):
        fatalError("Consumer attach rejected in test setup: \(failureCode)")
    case .invalidated:
        fatalError("Consumer attach invalidated in test setup.")
    }
}

func runtimeConsumerDemand(
    capturesCursor: Bool = false,
    powerProfile: DisplayRuntimeCapturePowerProfile = .automatic,
    activeViewerCount: Int = 0
) -> DisplayRuntimeConsumerDemand {
    DisplayRuntimeConsumerDemand(
        sourcePixelSize: .init(width: 1920, height: 1080),
        preferredPixelSize: .init(width: 1280, height: 720),
        sourceFramesPerSecond: 60,
        preferredFramesPerSecond: 30,
        capturesCursor: capturesCursor,
        powerProfile: powerProfile,
        latencyPreference: .realtime,
        activeViewerCount: activeViewerCount
    )
}

@MainActor
final class FakeVirtualDisplayCommander: DisplayRuntimeVirtualDisplayCommanding, DisplayRuntimeStartupRestoreCommanding {
    private let recorder: RuntimeOperationRecorder?
    private let delayNanoseconds: UInt64
    var rebuildCallCount = 0
    var rebuildConfigIDs: [UUID] = []
    var updatePlan: DisplayRuntimeVirtualDisplayUpdatePlan = .replaceHost
    var plannedUpdates: [DisplayRuntimeVirtualDisplayEditRebuildRequest] = []
    var onRebuild: ((UUID) -> Void)?
    var onRestoreHost: ((UUID) -> Void)?
    var appliedPlans: [DisplayRuntimeVirtualDisplayUpdatePlan] = []
    var onApplyPlan: ((DisplayRuntimeVirtualDisplayUpdatePlan) -> Void)?
    var saveConfigForRebuildCallCount = 0
    var saveConfigForRebuildRequests: [DisplayRuntimeVirtualDisplayEditRebuildRequest] = []
    var restoreConfigAfterFailedEditCallCount = 0
    var restoredConfigsAfterFailedEdit: [DisplayRuntimeVirtualDisplayConfigEditDTO] = []
    var enableCallCount = 0
    var enableConfigIDs: [UUID] = []
    var disableCallCount = 0
    var disableConfigIDs: [UUID] = []
    var createCallCount = 0
    var createRequests: [DisplayRuntimeVirtualDisplayCreateRequest] = []
    var deleteCallCount = 0
    var deleteRequests: [DisplayRuntimeVirtualDisplayDeleteCommandRequest] = []
    var startupConfigLoadCallCount = 0
    var startupRestoreCallCount = 0
    var startupRestoreRequests: [DisplayRuntimeStartupRestoreCommandRequest] = []
    var saveConfigForRebuildError: Error?
    var restoreConfigAfterFailedEditError: Error?
    var saveConfigForRebuildResult: DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult?
    var restoreConfigAfterFailedEditResult: DisplayRuntimeVirtualDisplayPersistenceCommandResult?
    var createResult: DisplayRuntimeVirtualDisplayCreateCommandResult?
    var deleteResult: DisplayRuntimeVirtualDisplayDeleteCommandResult?
    var startupConfigLoadResult: DisplayRuntimeStartupRestoreConfigLoadResult = .succeeded(configs: [])
    var startupRestoreResults: [DisplayRuntimeStartupRestoreCommandResult] = []
    var enableError: Error?
    var disableError: Error?
    var createError: Error?
    var deleteError: Error?
    var startupRestoreError: Error?
    var onSaveConfigForRebuild: ((DisplayRuntimeVirtualDisplayEditRebuildRequest) -> Void)?
    var onRestoreConfigAfterFailedEdit: ((DisplayRuntimeVirtualDisplayConfigEditDTO) -> Void)?
    var onEnable: ((UUID) -> Void)?
    var onDisable: ((UUID) -> Void)?
    var onCreate: ((DisplayRuntimeVirtualDisplayCreateRequest) -> Void)?
    var onDelete: ((DisplayRuntimeVirtualDisplayDeleteCommandRequest) -> Void)?
    var onStartupRestore: ((DisplayRuntimeStartupRestoreCommandRequest) async -> Void)?
    var error: Error?
    var scriptedRebuildErrors: [Error?] = []

    init(
        recorder: RuntimeOperationRecorder? = nil,
        delayNanoseconds: UInt64 = 0
    ) {
        self.recorder = recorder
        self.delayNanoseconds = delayNanoseconds
    }

    var changeRequests: [DisplayRuntimeChange] = []
    var decisions: [(UUID, Bool)] = []
    var onApplyChange: ((DisplayRuntimeChange, UUID) async -> DisplayRuntimeChangeResult)?
    var onFinishChange: ((UUID, Bool) async -> DisplayRuntimeChangeResult)?

    func applyDisplayChange(_ change: DisplayRuntimeChange, transactionID: UUID) async -> DisplayRuntimeChangeResult {
        changeRequests.append(change)
        return await onApplyChange?(change, transactionID) ?? .init(status: .applied)
    }

    func finishDisplayChange(transactionID: UUID, keep: Bool) async -> DisplayRuntimeChangeResult {
        decisions.append((transactionID, keep))
        return await onFinishChange?(transactionID, keep) ?? .init(status: keep ? .applied : .restored)
    }

    var primaryRequests: [DisplayRuntimePrimaryTarget] = []
    var primaryRestores: [UUID?] = []
    var onSetPrimary: ((DisplayRuntimePrimaryTarget) -> DisplayRuntimePrimaryResult)?
    var onRestorePrimary: ((UUID?) -> DisplayRuntimePrimaryResult?)?

    func setPrimary(_ target: DisplayRuntimePrimaryTarget) -> DisplayRuntimePrimaryResult {
        primaryRequests.append(target)
        return onSetPrimary?(target) ?? .init(actual: target)
    }

    func restorePreferredPrimary(after configID: UUID?) -> DisplayRuntimePrimaryResult? {
        primaryRestores.append(configID)
        return onRestorePrimary?(configID)
    }

    var activeConfigs: [UUID: DisplayRuntimeVirtualDisplayConfigEditDTO] = [:]

    func activeConfig(_ configID: UUID) -> DisplayRuntimeVirtualDisplayConfigEditDTO? {
        activeConfigs[configID]
    }

    func preflightUpdate(_ request: DisplayRuntimeVirtualDisplayEditRebuildRequest) -> DisplayRuntimeVirtualDisplayUpdatePlan {
        plannedUpdates.append(request)
        return updatePlan
    }

    func applyVirtualDisplayEdit(
        configID: UUID, plan: DisplayRuntimeVirtualDisplayUpdatePlan, expectedConfigFingerprint: String
    ) async throws {
        guard saveConfigForRebuildRequests.last?.editedConfig.fingerprint == expectedConfigFingerprint else {
            throw DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale
        }
        appliedPlans.append(plan)
        onApplyPlan?(plan)
        if plan != .updateModes {
            _ = try await executeRebuild(configID: configID)
        } else if let error {
            throw error
        }
    }

    var restoredRuntimeConfigs: [DisplayRuntimeVirtualDisplayConfigEditDTO] = []
    var restoredModes: [DisplayRuntimeVirtualDisplayMode?] = []
    var restoredBaselines: [String] = []

    func restoreVirtualDisplayRuntime(
        _ config: DisplayRuntimeVirtualDisplayConfigEditDTO, mode: DisplayRuntimeVirtualDisplayMode?
    ) async throws {
        restoredRuntimeConfigs.append(config)
        restoredModes.append(mode)
        _ = try await executeRebuild(configID: config.id)
        activeConfigs[config.id] = config
        onRestoreHost?(config.id)
    }

    func rebuildVirtualDisplay(configID: UUID) async throws -> DisplayRuntimeVirtualDisplayRebuildCommandResult {
        onRebuild?(configID)
        return try await executeRebuild(configID: configID)
    }

    private func executeRebuild(configID: UUID) async throws -> DisplayRuntimeVirtualDisplayRebuildCommandResult {
        rebuildCallCount += 1
        rebuildConfigIDs.append(configID)
        recorder?.append("rebuild:\(configID.uuidString)")
        if delayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
        }
        if !scriptedRebuildErrors.isEmpty {
            if let scriptedError = scriptedRebuildErrors.removeFirst() {
                throw scriptedError
            }
        } else if let error {
            throw error
        }
        return rebuildCommandResult(configID: configID)
    }

    func saveConfigForRebuild(
        request: DisplayRuntimeVirtualDisplayEditRebuildRequest, plan: DisplayRuntimeVirtualDisplayUpdatePlan
    ) async throws -> DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult {
        saveConfigForRebuildCallCount += 1
        saveConfigForRebuildRequests.append(request)
        recorder?.append("saveConfigForRebuild:\(request.editedConfig.id.uuidString)")
        if let saveConfigForRebuildError {
            throw saveConfigForRebuildError
        }
        onSaveConfigForRebuild?(request)
        if let saveConfigForRebuildResult {
            return saveConfigForRebuildResult
        }
        return editRebuildSaveCommandResult(previousConfigForCompensation: request.editedConfig)
    }

    var confirmedEditIDs: [DisplayRuntimeTransactionID] = []

    func confirmConfigEdit(transactionID: DisplayRuntimeTransactionID) throws {
        confirmedEditIDs.append(transactionID)
    }

    func restoreConfigAfterFailedEdit(
        request: DisplayRuntimeVirtualDisplayEditRebuildRestoreCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayPersistenceCommandResult {
        restoreConfigAfterFailedEditCallCount += 1
        restoredBaselines.append(request.expectedConfigFingerprint)
        restoredConfigsAfterFailedEdit.append(request.previousConfigForCompensation)
        recorder?.append("restoreConfigAfterFailedEdit:\(request.previousConfigForCompensation.id.uuidString)")
        if let restoreConfigAfterFailedEditError {
            throw restoreConfigAfterFailedEditError
        }
        onRestoreConfigAfterFailedEdit?(request.previousConfigForCompensation)
        return restoreConfigAfterFailedEditResult ?? persistenceCommandResult(
            configID: request.previousConfigForCompensation.id,
            persistenceOutcome: .rolledBack
        )
    }

    func enableVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayLifecycleCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayLifecycleCommandResult {
        enableCallCount += 1
        enableConfigIDs.append(request.configID)
        recorder?.append("enable:\(request.configID.uuidString)")
        if delayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
        }
        if let enableError {
            throw enableError
        }
        onEnable?(request.configID)
        return lifecycleCommandResult(
            configID: request.configID,
            isRunning: true,
            preDisplayID: request.targetPreDisplayID,
            postDisplayID: request.targetPreDisplayID
        )
    }

    func disableVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayLifecycleCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayLifecycleCommandResult {
        disableCallCount += 1
        disableConfigIDs.append(request.configID)
        recorder?.append("disable:\(request.configID.uuidString)")
        if delayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
        }
        if let disableError {
            throw disableError
        }
        onDisable?(request.configID)
        return lifecycleCommandResult(
            configID: request.configID,
            isRunning: false,
            preDisplayID: request.targetPreDisplayID,
            postDisplayID: nil
        )
    }

    func createVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayCreateRequest
    ) async throws -> DisplayRuntimeVirtualDisplayCreateCommandResult {
        createCallCount += 1
        createRequests.append(request)
        recorder?.append("create:\(request.serialNumber)")
        if delayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
        }
        if let createError {
            throw createError
        }
        onCreate?(request)
        if let createResult {
            return createResult
        }
        let createdConfigID = UUID()
        return createCommandResult(
            transactionID: request.transactionID,
            createdConfigID: createdConfigID,
            serialNumber: request.serialNumber,
            runtimeCreationOutcome: request.enableImmediately ? .succeeded : .notAttempted,
            physicalWidthMillimeters: request.physicalWidthMillimeters,
            physicalHeightMillimeters: request.physicalHeightMillimeters,
            modeCount: request.modes.count,
            restoreOnLogin: request.restoreOnLogin,
            maximumPixelWidth: request.maximumPixelWidth,
            maximumPixelHeight: request.maximumPixelHeight
        )
    }

    func deleteVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayDeleteCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayDeleteCommandResult {
        deleteCallCount += 1
        deleteRequests.append(request)
        recorder?.append("delete:\(request.configID.uuidString)")
        if delayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
        }
        if let deleteError {
            throw deleteError
        }
        onDelete?(request)
        return deleteResult ?? deleteCommandResult(
            transactionID: request.transactionID,
            configID: request.configID,
            targetWasRunning: request.targetWasRunning,
            preDisplayID: request.targetPreDisplayID,
            postDisplayID: nil
        )
    }

    func loadPersistedVirtualDisplayConfigsForStartupRestore()
        async -> DisplayRuntimeStartupRestoreConfigLoadResult
    {
        startupConfigLoadCallCount += 1
        recorder?.append("loadStartupConfigs")
        return startupConfigLoadResult
    }

    func restoreVirtualDisplayForStartup(
        request: DisplayRuntimeStartupRestoreCommandRequest
    ) async throws -> DisplayRuntimeStartupRestoreCommandResult {
        startupRestoreCallCount += 1
        startupRestoreRequests.append(request)
        recorder?.append("startupRestore:\(request.configID.uuidString)")
        if delayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
        }
        if let startupRestoreError {
            throw startupRestoreError
        }
        await onStartupRestore?(request)
        if !startupRestoreResults.isEmpty {
            var result = startupRestoreResults.removeFirst()
            if result.transactionID != request.transactionID {
                result = startupRestoreCommandResult(
                    transactionID: request.transactionID,
                    configID: result.configID,
                    preDisplayID: result.preDisplayID,
                    postDisplayID: result.postDisplayID,
                    restoreOutcome: result.restoreOutcome,
                    didProduceVerifiableSideEffect: result.didProduceVerifiableSideEffect,
                    failureReason: result.failureReason,
                    underlyingDomain: result.underlyingDomain,
                    underlyingCode: result.underlyingCode,
                    compensationOutcome: result.compensationOutcome,
                    compensationFailureReason: result.compensationFailureReason
                )
            }
            return result
        }
        return startupRestoreCommandResult(
            transactionID: request.transactionID,
            configID: request.configID,
            postDisplayID: 9001
        )
    }
}
