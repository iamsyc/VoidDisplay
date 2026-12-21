import VoidDisplayObservability
import VoidDisplayFoundation
import CoreGraphics
import Foundation

@MainActor
package final class UITestVirtualDisplayFacade: VirtualDisplayFacade {
    package var companionCoordinator: ExternalHiDPICompanionCoordinator? { nil }
    private var settings = VirtualDisplaySettings()
    private var configs: [VirtualDisplayConfig] {
        get { settings.configs }
        set { settings.configs = newValue }
    }
    private var preferredPrimary: PreferredPrimaryDisplay?
    package private(set) var mainDisplayID: CGDirectDisplayID?
    private var displayIDs: [UUID: CGDirectDisplayID]
    private var activeConfigs: [UUID: VirtualDisplayConfig] = [:]
    private var generations: [UUID: UInt64] = [:]
    private var currentModes: [UUID: VirtualDisplayConfig.ModeConfig] = [:]
    private var runningConfigIds: Set<UUID> { Set(activeConfigs.keys) }
    private var restoreFailures: [VirtualDisplayRestoreFailure] = []
    package var configStoreState: VirtualDisplayConfigRepositoryState = .ready(
        diagnostics: .init(
            primaryStoreURL: URL(fileURLWithPath: "/tmp/ui-test-virtual-displays.json"),
            isTestIsolatedPath: true
        )
    )

    package var configStorePresentation: VirtualDisplayConfigStorePresentation {
        switch configStoreState {
        case .ready(let diagnostics):
            return .init(
                hasLoadFailure: false,
                loadErrorMessage: nil,
                diagnosticsSummary: diagnostics.summary
            )
        case .loadFailed(let error, let diagnostics):
            return .init(
                hasLoadFailure: true,
                loadErrorMessage: error.userFacingMessage,
                diagnosticsSummary: diagnostics.summary
            )
        }
    }

    package init() {
        let fixtureConfigs = UITestFixture.virtualDisplayConfigs()
        precondition(
            fixtureConfigs.count == UITestRuntime.managedVirtualDisplayIDs.count,
            "UI test virtual display configs and managed display identities must stay aligned."
        )
        self.settings.configs = fixtureConfigs
        self.displayIDs = Dictionary(uniqueKeysWithValues: zip(fixtureConfigs.map(\.id), UITestRuntime.managedVirtualDisplayIDs))
        if let first = configs.first { start(first) }
    }

    package func loadPersistedVirtualDisplayConfigsForStartupRestoreCommand() -> VirtualDisplayStartupRestoreConfigLoadResult {
        .succeeded(configs: configs)
    }

    package func restoreVirtualDisplayForStartupCommand(
        _ request: VirtualDisplayStartupRestoreCommandRequest
    ) async -> VirtualDisplayStartupRestoreCommandResult {
        let preDisplayID = runtimeDisplayIDs()[request.configID]
        guard let config = configs.first(where: { $0.id == request.configID }) else {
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
        if activeConfigs[config.id] == nil { start(config) }
        return startupRestoreCommandResult(
            request: request,
            preDisplayID: preDisplayID,
            postDisplayID: runtimeDisplayIDs()[request.configID],
            restoreOutcome: .succeeded,
            didProduceVerifiableSideEffect: true,
            failureReason: nil
        )
    }

    package var snapshot: VirtualDisplaySnapshot {
        let runtimeDisplayIDByConfigId = runtimeDisplayIDs()
        let managedDisplays: [ManagedVirtualDisplayRuntimeSnapshot] = configs.compactMap { config in
            guard let displayID = runtimeDisplayIDByConfigId[config.id] else { return nil }
            return ManagedVirtualDisplayRuntimeSnapshot(
                configId: config.id,
                serialNum: activeConfigs[config.id]?.serialNum ?? config.serialNum,
                displayID: displayID,
                isLiveRuntime: true,
                generation: generations[config.id],
                activeConfig: activeConfigs[config.id],
                currentMode: currentModes[config.id]
            )
        }
        return VirtualDisplaySnapshot(
            managedDisplays: managedDisplays,
            configs: configs,
            runningConfigIds: runningConfigIds,
            restoreFailures: restoreFailures,
            configStorePresentation: configStorePresentation,
            runtimeDisplayIDByConfigId: runtimeDisplayIDByConfigId,
            preferredPrimary: preferredPrimary
        )
    }

    package func clearRestoreFailures() {
        restoreFailures = []
    }

    @discardableResult
    package func resetAllVirtualDisplayData() throws -> Int {
        let removed = configs.count
        settings = .init()
        displayIDs.removeAll()
        mainDisplayID = nil
        preferredPrimary = nil
        activeConfigs.removeAll()
        currentModes.removeAll()
        restoreFailures = []
        return removed
    }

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
        guard !configs.contains(where: { $0.serialNum == serialNum }) else {
            throw VirtualDisplayOperationError.duplicateSerialNumber(serialNum)
        }
        let config = VirtualDisplayConfig(
            displayName: name, serialNum: serialNum, physicalWidth: Int(physicalSize.width),
            physicalHeight: Int(physicalSize.height),
            modes: modes.map { .init(width: $0.width, height: $0.height, refreshRate: $0.refreshRate, enableHiDPI: $0.enableHiDPI) },
            rendering: rendering, restoreOnLogin: restoreOnLogin
        )
        configs.append(config)
        displayIDs[config.id] = (displayIDs.values.max() ?? 90_000) + 1
        if enableImmediately { start(config) }
        return .init(
            createdConfigID: config.id, persistenceOutcome: .saved,
            runtimeCreationOutcome: enableImmediately ? .succeeded : .notAttempted, rollbackOutcome: .notAttempted
        )
    }

    package func setRestoreOnLogin(_ configId: UUID, enabled: Bool) throws {
        guard let index = configs.firstIndex(where: { $0.id == configId }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        var updated = configs[index]
        updated.restoreOnLogin = enabled
        configs[index] = updated
    }

    package func enableRuntimeDisplay(_ configId: UUID) async throws -> VirtualDisplayLifecycleCommandResult {
        guard let config = configs.first(where: { $0.id == configId }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        let previousDisplayID = runtimeDisplayIDs()[configId]
        if activeConfigs[configId] == nil { start(config) }
        let displayID = runtimeDisplayIDs()[configId]
        return VirtualDisplayLifecycleCommandResult(
            configID: configId,
            isRunning: true,
            preDisplayID: previousDisplayID,
            postDisplayID: displayID
        )
    }

    package func disableRuntimeDisplayByConfig(_ configId: UUID) throws -> VirtualDisplayLifecycleCommandResult {
        guard configs.contains(where: { $0.id == configId }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        let preDisplayID = runtimeDisplayIDs()[configId]
        stop(configId)
        return VirtualDisplayLifecycleCommandResult(
            configID: configId,
            isRunning: false,
            preDisplayID: preDisplayID,
            postDisplayID: nil
        )
    }

    package func deleteDisplayCommand(_ configId: UUID) throws -> VirtualDisplayDeleteCommandResult {
        let preDisplayID = runtimeDisplayIDs()[configId]
        guard configs.contains(where: { $0.id == configId }) else {
            let result = VirtualDisplayDeleteCommandResult(
                configID: configId,
                targetWasRunning: preDisplayID != nil,
            preDisplayID: preDisplayID,
            postDisplayID: preDisplayID,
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
        configs.removeAll { $0.id == configId }
        stop(configId)
        displayIDs[configId] = nil
        if preferredPrimary == .independent(configId) { preferredPrimary = nil }
        return VirtualDisplayDeleteCommandResult(
            configID: configId,
            targetWasRunning: preDisplayID != nil,
            preDisplayID: preDisplayID,
            postDisplayID: nil,
            persistenceOutcome: .saved,
            virtualDisplayCommandOutcome: .succeeded,
            runtimeTrackingClearOutcome: .cleared
        )
    }

    package func updateConfig(
        _ updated: VirtualDisplayConfig, expectedConfigFingerprint: String, write: VirtualDisplayConfigWrite = .save
    ) throws {
        try settings.updateConfig(updated, expectedConfigFingerprint: expectedConfigFingerprint, write: write)
    }

    package func confirmEdit(transactionID: UUID) throws {
        try settings.confirmEdit(transactionID: transactionID)
    }

    package func configForEditRebuild(_ configId: UUID) -> VirtualDisplayConfig? {
        configs.first { $0.id == configId }
    }

    package func restoreVirtualDisplayRuntime(_ config: VirtualDisplayConfig, mode: VirtualDisplayConfig.ModeConfig?) async throws {
        if preflightUpdate(config) == .replaceHost {
            start(config)
        } else {
            activeConfigs[config.id] = config
        }
        currentModes[config.id] = mode
    }

    @discardableResult
    package func reorderConfigs(orderedIDs: [UUID]) throws -> Bool {
        guard let reordered = VirtualDisplayConfigManager.reorderedConfigs(configs, orderedIDs: orderedIDs) else { return false }
        configs = reordered
        return true
    }

    package func switchActiveMode(for configID: UUID, generation: UInt64, mode: VirtualDisplayConfig.ModeConfig) -> Bool {
        guard generations[configID] == generation, activeConfigs[configID]?.effectiveModes.contains(mode) == true else { return false }
        currentModes[configID] = mode
        return true
    }

    package func shutdownDisplays() {
        activeConfigs.removeAll()
        currentModes.removeAll()
        generations.removeAll()
        displayIDs.removeAll()
        mainDisplayID = nil
    }

    package func setPrimary(_ target: PrimaryDisplayTarget) -> PrimaryDisplayResult {
        guard case .independent(let id) = target, activeConfigs[id] != nil else { return .init(failure: .unavailable) }
        mainDisplayID = displayIDs[id]
        preferredPrimary = .independent(id)
        return .init(actual: target, persistence: .saved)
    }

    package func restorePreferredPrimary(after configID: UUID?) -> PrimaryDisplayResult? {
        guard case .independent(let id) = preferredPrimary, activeConfigs[id] != nil,
              configID == nil || configID == id else { return nil }
        mainDisplayID = displayIDs[id]
        return .init(actual: .independent(id))
    }

    package func isHDRDisplay(_ displayID: CGDirectDisplayID) -> Bool { false }

    package func preflightUpdate(_ config: VirtualDisplayConfig) -> VirtualDisplayUpdatePlan {
        config.updatePlan(from: activeConfigs[config.id])
    }

    package func applyVirtualDisplayEdit(
        configId: UUID, plan: VirtualDisplayUpdatePlan, expectedConfigFingerprint: String
    ) async throws {
        guard let config = configs.first(where: { $0.id == configId }) else {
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

    package func rebuildVirtualDisplay(configId: UUID) async throws {
        guard let config = configs.first(where: { $0.id == configId }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        start(config)
    }

    package func nextAvailableSerialNumber() -> UInt32 {
        let usedNumbers = Set(configs.map(\.serialNum))
        var next: UInt32 = 1
        while usedNumbers.contains(next) {
            next += 1
        }
        return next
    }

    private func start(_ config: VirtualDisplayConfig) {
        if mainDisplayID == nil { mainDisplayID = displayIDs[config.id] }
        generations[config.id, default: 0] += 1
        currentModes[config.id] = config.effectiveModes.first
        activeConfigs[config.id] = config
    }

    private func stop(_ id: UUID) {
        activeConfigs[id] = nil
        currentModes[id] = nil
        if displayIDs[id] == mainDisplayID {
            mainDisplayID = runtimeDisplayIDs().values.min()
        }
    }

    private func runtimeDisplayIDs() -> [UUID: CGDirectDisplayID] {
        displayIDs.filter { activeConfigs[$0.key] != nil }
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
