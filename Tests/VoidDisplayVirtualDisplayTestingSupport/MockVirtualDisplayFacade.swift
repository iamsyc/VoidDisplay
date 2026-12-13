import CoreGraphics
import Foundation
import VoidDisplayFoundation
import VoidDisplayVirtualDisplay

@MainActor
final class MockVirtualDisplayFacade: VirtualDisplayFacade {
    var companionCoordinator: ExternalHiDPICompanionCoordinator? { nil }
    private var settings = VirtualDisplaySettings()
    var currentDisplayConfigs: [VirtualDisplayConfig] {
        get { settings.configs }
        set { settings.configs = newValue }
    }
    var confirmEditError: Error?
    var currentRunningConfigIds: Set<UUID> = []
    var nextDisplayIDByConfigId: [UUID: CGDirectDisplayID] = [:]
    var activeConfigs: [UUID: VirtualDisplayConfig] = [:]
    var generations: [UUID: UInt64] = [:]
    var currentModes: [UUID: VirtualDisplayConfig.ModeConfig] = [:]
    var preferredPrimary: PreferredPrimaryDisplay?
    var currentRestoreFailures: [VirtualDisplayRestoreFailure] = []
    var runtimeDisplayIDByConfigId: [UUID: CGDirectDisplayID] = [:]
    var configStoreState: VirtualDisplayConfigRepositoryState = .ready(
        diagnostics: .init(
            primaryStoreURL: URL(fileURLWithPath: "/tmp/mock-virtual-displays.json"),
            isTestIsolatedPath: true
        )
    )

    var loadPersistedConfigsCallCount = 0
    private var cachedStartupConfigLoadResult: VirtualDisplayStartupRestoreConfigLoadResult?
    var startupRestoreCommandRequests: [VirtualDisplayStartupRestoreCommandRequest] = []
    var startupConfigLoadResult: VirtualDisplayStartupRestoreConfigLoadResult?
    var startupRestoreCommandResultsByConfigID: [UUID: VirtualDisplayStartupRestoreCommandResult] = [:]
    var clearRestoreFailuresCallCount = 0
    var resetAllVirtualDisplayDataCallCount = 0
    var createDisplayResult: Result<UUID, Error> = .failure(
        NSError(domain: "MockVirtualDisplayFacade", code: 1)
    )
    var createRuntimeFailureRollback: VirtualDisplayCommandPersistenceOutcome?
    var reorderConfigsError: Error?
    var createDisplayCommandCallCount = 0
    var createDisplayCommandSerialNumbers: [UInt32] = []
    var rebuildVirtualDisplayCallCount = 0
    var rebuildVirtualDisplayConfigIds: [UUID] = []
    var rebuildVirtualDisplayError: Error?
    var rebuildDelayNanoseconds: UInt64 = 0
    var disableRuntimeDisplayByConfigCallCount = 0
    var disableRuntimeDisplayByConfigIDs: [UUID] = []
    var disableRuntimeDisplayByConfigError: Error?
    var onRuntimeRelease: (@MainActor (UUID) async throws -> Void)?
    var enableRuntimeDisplayCallCount = 0
    var enableRuntimeDisplayConfigIDs: [UUID] = []
    var enableRuntimeDisplayError: Error?
    var setRestoreOnLoginCallCount = 0
    var setRestoreOnLoginRequests: [(UUID, Bool)] = []
    var setRestoreOnLoginError: Error?
    var destroyDisplayByConfigCallCount = 0
    var destroyedConfigIDs: [UUID] = []
    var destroyDisplayError: Error?
    var updateConfigCallCount = 0
    var updateConfigError: Error?
    var updateConfigErrorByCall: [Int: Error] = [:]
    var restoreRuntimeError: Error?
    var resetAllVirtualDisplayDataError: Error?
    var primaryRequests: [PrimaryDisplayTarget] = []
    var primaryRestoreRequests: [UUID?] = []
    var primaryResult: PrimaryDisplayResult?
    var configForEditRebuildCallCount = 0
    var configForEditRebuildIDs: [UUID] = []
    var updatedConfigIDs: [UUID] = []
    var restoredRuntimeConfigIDs: [UUID] = []

    var configStorePresentation: VirtualDisplayConfigStorePresentation {
        switch configStoreState {
        case .ready(let diagnostics):
            .init(
                hasLoadFailure: false,
                loadErrorMessage: nil,
                diagnosticsSummary: diagnostics.summary
            )
        case .loadFailed(let error, let diagnostics):
            .init(
                hasLoadFailure: true,
                loadErrorMessage: error.userFacingMessage,
                diagnosticsSummary: diagnostics.summary
            )
        }
    }

    var snapshot: VirtualDisplaySnapshot {
        let managedDisplays: [ManagedVirtualDisplayRuntimeSnapshot] = currentDisplayConfigs.compactMap { config in
            guard let displayID = runtimeDisplayIDByConfigId[config.id] else { return nil }
            return ManagedVirtualDisplayRuntimeSnapshot(
                configId: config.id,
                serialNum: activeConfigs[config.id]?.serialNum ?? config.serialNum,
                displayID: displayID,
                isLiveRuntime: currentRunningConfigIds.contains(config.id),
                generation: currentRunningConfigIds.contains(config.id) ? generations[config.id] ?? 1 : nil,
                activeConfig: currentRunningConfigIds.contains(config.id) ? activeConfigs[config.id] ?? config : nil,
                currentMode: currentModes[config.id] ?? activeConfigs[config.id]?.effectiveModes.first ?? config.effectiveModes.first
            )
        }
        return VirtualDisplaySnapshot(
            managedDisplays: managedDisplays,
            configs: currentDisplayConfigs,
            runningConfigIds: currentRunningConfigIds,
            restoreFailures: currentRestoreFailures,
            configStorePresentation: configStorePresentation,
            runtimeDisplayIDByConfigId: runtimeDisplayIDByConfigId,
            preferredPrimary: preferredPrimary
        )
    }

    func loadPersistedVirtualDisplayConfigsForStartupRestoreCommand() -> VirtualDisplayStartupRestoreConfigLoadResult {
        if let cachedStartupConfigLoadResult {
            return cachedStartupConfigLoadResult
        }
        loadPersistedConfigsCallCount += 1
        let result = startupConfigLoadResult ?? .succeeded(configs: currentDisplayConfigs)
        cachedStartupConfigLoadResult = result
        return result
    }

    func restoreVirtualDisplayForStartupCommand(
        _ request: VirtualDisplayStartupRestoreCommandRequest
    ) async -> VirtualDisplayStartupRestoreCommandResult {
        startupRestoreCommandRequests.append(request)
        if let result = startupRestoreCommandResultsByConfigID[request.configID] {
            return result
        }
        let preDisplayID = runtimeDisplayIDByConfigId[request.configID]
        guard let config = currentDisplayConfigs.first(where: { $0.id == request.configID }) else {
            return startupRestoreCommandResult(
                request: request,
                preDisplayID: preDisplayID,
                postDisplayID: preDisplayID,
                restoreOutcome: .failed,
                didProduceVerifiableSideEffect: false,
                failureReason: "config_not_found"
            )
        }
        guard config.restoreOnLogin else {
            return startupRestoreCommandResult(
                request: request,
                preDisplayID: preDisplayID,
                postDisplayID: preDisplayID,
                restoreOutcome: .notAttempted,
                didProduceVerifiableSideEffect: false,
                failureReason: "restore_on_login_disabled"
            )
        }
        start(config)
        return startupRestoreCommandResult(
            request: request,
            preDisplayID: preDisplayID,
            postDisplayID: runtimeDisplayIDByConfigId[request.configID],
            restoreOutcome: .succeeded,
            didProduceVerifiableSideEffect: true,
            failureReason: nil
        )
    }

    func clearRestoreFailures() {
        clearRestoreFailuresCallCount += 1
        currentRestoreFailures = []
    }

    @discardableResult
    func resetAllVirtualDisplayData() throws -> Int {
        resetAllVirtualDisplayDataCallCount += 1
        if let resetAllVirtualDisplayDataError {
            throw resetAllVirtualDisplayDataError
        }
        let removed = currentDisplayConfigs.count
        settings = .init()
        currentRunningConfigIds = []
        currentRestoreFailures = []
        runtimeDisplayIDByConfigId = [:]
        currentModes.removeAll()
        activeConfigs.removeAll()
        preferredPrimary = nil
        cachedStartupConfigLoadResult = .succeeded(configs: [])
        return removed
    }

    @discardableResult
    func createDisplayCommand(
        name: String,
        serialNum: UInt32,
        physicalSize: CGSize,
        maxPixels: (width: UInt32, height: UInt32),
        modes: [ResolutionSelection],
        rendering: VirtualDisplayRendering = .init(),
        enableImmediately: Bool = true,
        restoreOnLogin: Bool = true
    ) async throws -> VirtualDisplayCreateCommandResult {
        createDisplayCommandCallCount += 1
        createDisplayCommandSerialNumbers.append(serialNum)
        do {
            let configID = try createDisplayResult.get()
            let config = VirtualDisplayConfig(
                id: configID, displayName: name, serialNum: serialNum,
                physicalWidth: Int(physicalSize.width), physicalHeight: Int(physicalSize.height),
                modes: modes.map { .init(width: $0.width, height: $0.height, refreshRate: $0.refreshRate, enableHiDPI: $0.enableHiDPI) },
                rendering: rendering, restoreOnLogin: restoreOnLogin
            )
            currentDisplayConfigs.append(config)
            if enableImmediately, let rollback = createRuntimeFailureRollback {
                if rollback == .rolledBack { currentDisplayConfigs.removeLast() }
                refreshCachedStartupConfigLoadResult()
                throw VirtualDisplayCreateCommandFailure(
                    reason: "creation_failed", result: .init(
                        createdConfigID: configID, persistenceOutcome: rollback, runtimeCreationOutcome: .failed,
                        rollbackOutcome: rollback
                    ), underlyingError: VirtualDisplayOperationError.creationFailed
                )
            }
            if enableImmediately { start(config) }
            refreshCachedStartupConfigLoadResult()
            return VirtualDisplayCreateCommandResult(
                createdConfigID: configID,
                persistenceOutcome: .saved,
                runtimeCreationOutcome: enableImmediately ? .succeeded : .notAttempted,
                rollbackOutcome: .notAttempted
            )
        } catch let failure as VirtualDisplayCreateCommandFailure {
            throw failure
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
    }

    func setRestoreOnLogin(_ configId: UUID, enabled: Bool) throws {
        setRestoreOnLoginCallCount += 1
        setRestoreOnLoginRequests.append((configId, enabled))
        if let setRestoreOnLoginError {
            throw setRestoreOnLoginError
        }
        guard let index = currentDisplayConfigs.firstIndex(where: { $0.id == configId }) else { return }
        currentDisplayConfigs[index].restoreOnLogin = enabled
        refreshCachedStartupConfigLoadResult()
    }

    func enableRuntimeDisplay(_ configId: UUID) async throws -> VirtualDisplayLifecycleCommandResult {
        enableRuntimeDisplayCallCount += 1
        enableRuntimeDisplayConfigIDs.append(configId)
        if let enableRuntimeDisplayError {
            throw enableRuntimeDisplayError
        }
        let preDisplayID = runtimeDisplayIDByConfigId[configId]
        if let config = currentDisplayConfigs.first(where: { $0.id == configId }) {
            start(config)
        } else {
            throw VirtualDisplayOperationError.configNotFound
        }
        let postDisplayID = runtimeDisplayIDByConfigId[configId]
        return VirtualDisplayLifecycleCommandResult(
            configID: configId,
            isRunning: true,
            preDisplayID: preDisplayID,
            postDisplayID: postDisplayID
        )
    }

    func disableRuntimeDisplayByConfig(_ configId: UUID) async throws -> VirtualDisplayLifecycleCommandResult {
        disableRuntimeDisplayByConfigCallCount += 1
        disableRuntimeDisplayByConfigIDs.append(configId)
        if let disableRuntimeDisplayByConfigError {
            throw disableRuntimeDisplayByConfigError
        }
        let preDisplayID = runtimeDisplayIDByConfigId[configId]
        currentRunningConfigIds.remove(configId)
        activeConfigs[configId] = nil
        currentModes[configId] = nil
        runtimeDisplayIDByConfigId[configId] = nil
        try await onRuntimeRelease?(configId)
        return VirtualDisplayLifecycleCommandResult(
            configID: configId,
            isRunning: false,
            preDisplayID: preDisplayID,
            postDisplayID: nil
        )
    }

    func deleteDisplayCommand(_ configId: UUID) async throws -> VirtualDisplayDeleteCommandResult {
        destroyDisplayByConfigCallCount += 1
        guard currentDisplayConfigs.contains(where: { $0.id == configId }) else {
            let result = VirtualDisplayDeleteCommandResult(
                configID: configId,
                targetWasRunning: currentRunningConfigIds.contains(configId),
                preDisplayID: runtimeDisplayIDByConfigId[configId],
                postDisplayID: runtimeDisplayIDByConfigId[configId],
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
        destroyedConfigIDs.append(configId)
        if let destroyDisplayError {
            let result = VirtualDisplayDeleteCommandResult(
                configID: configId,
                targetWasRunning: currentRunningConfigIds.contains(configId),
                preDisplayID: runtimeDisplayIDByConfigId[configId],
                postDisplayID: runtimeDisplayIDByConfigId[configId],
                persistenceOutcome: .failed,
                virtualDisplayCommandOutcome: .failed,
                runtimeTrackingClearOutcome: .notAttempted
            )
            throw VirtualDisplayDeleteCommandFailure(
                reason: "config_delete_failed",
                result: result,
                underlyingError: destroyDisplayError
            )
        }
        let preDisplayID = runtimeDisplayIDByConfigId[configId]
        let targetWasRunning = currentRunningConfigIds.contains(configId) || preDisplayID != nil
        currentDisplayConfigs.removeAll { $0.id == configId }
        if preferredPrimary == .independent(configId) { preferredPrimary = nil }
        currentRunningConfigIds.remove(configId)
        activeConfigs[configId] = nil
        currentModes[configId] = nil
        runtimeDisplayIDByConfigId[configId] = nil
        refreshCachedStartupConfigLoadResult()
        try await onRuntimeRelease?(configId)
        return VirtualDisplayDeleteCommandResult(
            configID: configId,
            targetWasRunning: targetWasRunning,
            preDisplayID: preDisplayID,
            postDisplayID: nil,
            persistenceOutcome: .saved,
            virtualDisplayCommandOutcome: .succeeded,
            runtimeTrackingClearOutcome: .cleared
        )
    }

    func updateConfig(
        _ updated: VirtualDisplayConfig, expectedConfigFingerprint: String, write: VirtualDisplayConfigWrite = .save
    ) throws {
        updateConfigCallCount += 1
        updatedConfigIDs.append(updated.id)
        if let error = updateConfigErrorByCall[updateConfigCallCount] ?? updateConfigError {
            throw error
        }
        let previous = currentDisplayConfigs.first { $0.id == updated.id }
        try settings.updateConfig(updated, expectedConfigFingerprint: expectedConfigFingerprint, write: write)
        if currentRunningConfigIds.contains(updated.id), activeConfigs[updated.id] == nil {
            activeConfigs[updated.id] = previous
        }
        refreshCachedStartupConfigLoadResult()
    }

    func confirmEdit(transactionID: UUID) throws {
        if let confirmEditError { throw confirmEditError }
        try settings.confirmEdit(transactionID: transactionID)
    }

    func configForEditRebuild(_ configId: UUID) -> VirtualDisplayConfig? {
        configForEditRebuildCallCount += 1
        configForEditRebuildIDs.append(configId)
        return currentDisplayConfigs.first { $0.id == configId }
    }

    func restoreVirtualDisplayRuntime(_ config: VirtualDisplayConfig, mode: VirtualDisplayConfig.ModeConfig?) async throws {
        restoredRuntimeConfigIDs.append(config.id)
        if let restoreRuntimeError { throw restoreRuntimeError }
        if preflightUpdate(config) == .replaceHost {
            start(config, replacing: true)
        } else {
            activeConfigs[config.id] = config
        }
        currentModes[config.id] = mode
    }

    private func start(_ config: VirtualDisplayConfig, replacing: Bool = false) {
        let id = config.id
        let wasRunning = currentRunningConfigIds.contains(id)
        guard !wasRunning || replacing else { return }
        generations[id] = (generations[id] ?? (wasRunning ? 1 : 0)) + 1
        activeConfigs[id] = config
        currentModes[id] = config.effectiveModes.first
        if let nextID = nextDisplayIDByConfigId.removeValue(forKey: id) {
            runtimeDisplayIDByConfigId[id] = nextID
        }
        currentRunningConfigIds.insert(id)
    }

    @discardableResult
    func reorderConfigs(orderedIDs: [UUID]) throws -> Bool {
        if let reorderConfigsError { throw reorderConfigsError }
        guard let reordered = VirtualDisplayConfigManager.reorderedConfigs(currentDisplayConfigs, orderedIDs: orderedIDs) else { return false }
        currentDisplayConfigs = reordered
        return true
    }

    func switchActiveMode(for configID: UUID, generation: UInt64, mode: VirtualDisplayConfig.ModeConfig) -> Bool {
        guard generations[configID] == generation, activeConfigs[configID]?.effectiveModes.contains(mode) == true else { return false }
        currentModes[configID] = mode
        return true
    }

    func shutdownDisplays() {
        activeConfigs.removeAll()
        currentModes.removeAll()
        generations.removeAll()
        currentRunningConfigIds.removeAll()
        runtimeDisplayIDByConfigId.removeAll()
    }

    func setPrimary(_ target: PrimaryDisplayTarget) -> PrimaryDisplayResult {
        primaryRequests.append(target)
        if let primaryResult { return primaryResult }
        guard case .independent(let id) = target, currentRunningConfigIds.contains(id) else { return .init(failure: .unavailable) }
        preferredPrimary = .independent(id)
        return .init(actual: target, persistence: .saved)
    }

    func restorePreferredPrimary(after configID: UUID?) -> PrimaryDisplayResult? {
        primaryRestoreRequests.append(configID)
        guard case .independent(let id) = preferredPrimary, currentRunningConfigIds.contains(id),
              configID == nil || id == configID else { return nil }
        return primaryResult ?? .init(actual: .independent(id))
    }

    func isHDRDisplay(_ displayID: CGDirectDisplayID) -> Bool { false }

    func preflightUpdate(_ config: VirtualDisplayConfig) -> VirtualDisplayUpdatePlan {
        let active = currentRunningConfigIds.contains(config.id) ? activeConfigs[config.id] ?? currentDisplayConfigs.first(where: { $0.id == config.id }) : nil
        return config.updatePlan(from: active)
    }

    func applyVirtualDisplayEdit(
        configId: UUID, plan: VirtualDisplayUpdatePlan, expectedConfigFingerprint: String
    ) async throws {
        guard let config = currentDisplayConfigs.first(where: { $0.id == configId }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        guard config.editRebuildFingerprint == expectedConfigFingerprint else {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        }
        guard preflightUpdate(config) == plan else { throw VirtualDisplayOperationError.updatePlanChanged }
        switch plan {
        case .unchanged:
            return
        case .updateModes:
            activeConfigs[configId] = config
            if !config.effectiveModes.contains(where: { $0 == currentModes[configId] }) {
                currentModes[configId] = config.effectiveModes.first
            }
        case .replaceHost:
            try await rebuildVirtualDisplay(configId: configId)
        }
    }

    func rebuildVirtualDisplay(configId: UUID) async throws {
        rebuildVirtualDisplayCallCount += 1
        rebuildVirtualDisplayConfigIds.append(configId)
        if rebuildDelayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(rebuildDelayNanoseconds))
        }
        if let rebuildVirtualDisplayError {
            throw rebuildVirtualDisplayError
        }
        if let config = currentDisplayConfigs.first(where: { $0.id == configId }) { start(config, replacing: true) }
    }

    func nextAvailableSerialNumber() -> UInt32 {
        1
    }

    private func refreshCachedStartupConfigLoadResult() {
        guard cachedStartupConfigLoadResult != nil else { return }
        cachedStartupConfigLoadResult = .succeeded(configs: currentDisplayConfigs)
    }

    private func startupRestoreCommandResult(
        request: VirtualDisplayStartupRestoreCommandRequest,
        preDisplayID: CGDirectDisplayID?,
        postDisplayID: CGDirectDisplayID?,
        restoreOutcome: VirtualDisplayStartupRestoreCommandOutcome,
        didProduceVerifiableSideEffect: Bool,
        failureReason: String?
    ) -> VirtualDisplayStartupRestoreCommandResult {
        VirtualDisplayStartupRestoreCommandResult(
            transactionID: request.transactionID,
            configID: request.configID,
            preDisplayID: preDisplayID,
            postDisplayID: postDisplayID,
            restoreOutcome: restoreOutcome,
            didProduceVerifiableSideEffect: didProduceVerifiableSideEffect,
            failureReason: failureReason
        )
    }
}
