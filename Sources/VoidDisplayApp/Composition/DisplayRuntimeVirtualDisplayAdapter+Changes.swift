import Foundation
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

extension DisplayRuntimeVirtualDisplayAdapter {
    struct ModeTrial {
        let id: UUID
        let configID: UUID
        let generation: UInt64
        let original: VirtualDisplayConfig.ModeConfig
        let requested: VirtualDisplayConfig.ModeConfig
    }

    package func applyDisplayChange(
        _ change: DisplayRuntimeChange, transactionID: UUID
    ) async -> DisplayRuntimeChangeResult {
        let enhancement: EnhancementChange
        switch change {
        case .mode(let configID, let generation, let mode):
            return await switchMode(configID, generation: generation, requested: mode, transactionID: transactionID)
        case .enhance(let id, let width, let height):
            enhancement = .enhance(connectionID: id, width: width, height: height)
        case .disableEnhancement(let id):
            enhancement = .disableEnhancement(connectionID: id)
        case .remember(let id, let enabled):
            enhancement = .remember(connectionID: id, enabled: enabled)
        case .reconnect(let id):
            enhancement = .reconnect(connectionID: id)
        }
        guard let coordinator = commandFacade.companionCoordinator else {
            return .init(status: .failed, reason: "enhancement_unavailable")
        }
        return .init(await coordinator.apply(enhancement, transactionID: transactionID))
    }

    package func finishDisplayChange(transactionID: UUID, keep: Bool) async -> DisplayRuntimeChangeResult {
        if let trial = modeTrial, trial.id == transactionID {
            modeTrial = nil
            if keep, matches(trial.requested, for: trial) { return .init(status: .applied) }
            return await restoreMode(trial, failure: keep ? "mode_changed_before_confirmation" : nil)
        }
        guard let coordinator = commandFacade.companionCoordinator else {
            return .init(status: .cancelled, reason: "trial_expired")
        }
        return .init(await coordinator.finish(transactionID: transactionID, keep: keep))
    }

    private func switchMode(
        _ configID: UUID, generation: UInt64, requested: DisplayRuntimeVirtualDisplayMode, transactionID: UUID
    ) async -> DisplayRuntimeChangeResult {
        guard let host = commandFacade.snapshot.managedDisplays.first(where: { $0.configId == configID }),
              host.generation == generation, host.isLiveRuntime, let original = host.currentMode,
              let desired = host.activeConfig?.effectiveModes.first(where: {
                  DisplayRuntimeVirtualDisplayMode(adapterMode: $0) == requested
              }) else { return .init(status: .failed, reason: "mode_not_available_on_instance") }
        let trial = ModeTrial(id: transactionID, configID: configID, generation: generation,
                              original: original, requested: desired)
        guard await commandFacade.switchActiveMode(for: configID, generation: generation, mode: desired),
              matches(desired, for: trial) else { return await restoreMode(trial, failure: "mode_switch_failed") }
        modeTrial = trial
        return .init(status: .applied)
    }

    private func matches(_ mode: VirtualDisplayConfig.ModeConfig, for trial: ModeTrial) -> Bool {
        guard let host = commandFacade.snapshot.managedDisplays.first(where: { $0.configId == trial.configID }),
              host.isLiveRuntime, host.generation == trial.generation, let actual = host.currentMode else { return false }
        return mode.matches(actual)
    }

    private func restoreMode(_ trial: ModeTrial, failure: String?) async -> DisplayRuntimeChangeResult {
        if !matches(trial.original, for: trial) {
            guard await commandFacade.switchActiveMode(for: trial.configID, generation: trial.generation, mode: trial.original),
                  matches(trial.original, for: trial) else {
                return .init(status: .recoveryFailed, reason: "mode_restore_failed", unrestored: ["mode"])
            }
        }
        return .init(status: failure == nil ? .restored : .failed, reason: failure)
    }
}

private extension DisplayRuntimeChangeResult {
    init(_ result: EnhancementResult) {
        let status: DisplayRuntimeChangeStatus = switch result.status {
        case .applied: .applied
        case .restored: .restored
        case .cancelled: .cancelled
        case .failed: .failed
        case .recoveryFailed: .recoveryFailed
        }
        self.init(status: status, reason: result.reason, unrestored: result.unrestored)
    }
}
