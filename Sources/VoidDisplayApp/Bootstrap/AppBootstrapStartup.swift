import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay
import VoidDisplayFoundation

extension AppBootstrap {
    static func makeStartupTask(
        configuration: AppBootstrapConfiguration,
        persistence: AppBootstrapPersistenceBundle,
        controllers: AppBootstrapControllerBundle,
        runtime: AppBootstrapRuntimeBundle
    ) -> Task<Void, Never> {
        Task { @MainActor in
            await persistence.observability.registerSnapshotProvider(
                AnyObservabilitySnapshotProvider(
                    DisplayRuntimeSnapshotProvider(runtime: runtime.displayRuntime)
                ),
                AnyObservabilitySnapshotProvider(
                    SystemSnapshotProvider(environment: persistence.environment)
                ),
                AnyObservabilitySnapshotProvider(
                    PersistenceSnapshotProvider(context: persistence.context)
                )
            )
            guard !Task.isCancelled else { return }
            if configuration.preview == false,
               configuration.startupPlan.shouldRestoreVirtualDisplays {
                _ = await runtime.displayRuntime.restoreStartupVirtualDisplays(source: .startup)
                guard !Task.isCancelled else { return }
                controllers.virtualDisplay.refreshVirtualDisplayState()
                if let coordinator = controllers.virtualDisplay.companionCoordinator {
                    let runtime = runtime.displayRuntime
                    coordinator.onDisconnected = { [weak runtime] in runtime?.invalidateConnection($0) }
                    coordinator.onReconnect = { [weak runtime] id in
                        Task { @MainActor in
                            guard let runtime else { return }
                            do {
                                _ = try await runtime.applyDisplayChange(.reconnect(connectionID: id), source: .automaticReconnect)
                            } catch {
                                AppErrorMapper.logFailure("Restore external display", error: error, logger: AppLog.virtualDisplay)
                            }
                        }
                    }
                    coordinator.synchronizeConnections()
                }
            }
            await persistence.observability.refreshSnapshot(reason: .startup)
        }
    }
}
