import VoidDisplayCGVirtualDisplay
import VoidDisplayFoundation
import VoidDisplayVirtualDisplay

@MainActor
struct AppBootstrapVirtualDisplayBundle {
    let facade: any VirtualDisplayFacade
}

extension AppBootstrap {
    static func makeVirtualDisplayBundle(
        physicalCatalog: any PhysicalDisplayConnectionTracking,
        facade: (any VirtualDisplayFacade)?,
        persistenceContext: PersistenceContext,
        startupPlan: StartupPlan
    ) -> AppBootstrapVirtualDisplayBundle {
        let resolvedFacade = facade ?? makeVirtualDisplayFacade(
            persistenceContext: persistenceContext, restoreEnhancements: startupPlan.shouldRestoreVirtualDisplays,
            physicalCatalog: physicalCatalog
        )
        if startupPlan.shouldRestoreVirtualDisplays {
            _ = resolvedFacade.loadPersistedVirtualDisplayConfigsForStartupRestoreCommand()
        }
        return AppBootstrapVirtualDisplayBundle(facade: resolvedFacade)
    }

    private static func makeVirtualDisplayFacade(
        persistenceContext: PersistenceContext,
        restoreEnhancements: Bool,
        physicalCatalog: any PhysicalDisplayConnectionTracking
    ) -> any VirtualDisplayFacade {
        let store = VirtualDisplayStore(
            storeURL: persistenceContext.virtualDisplayConfigsURL,
            mode: persistenceContext.mode
        )
        return VirtualDisplayOrchestrator(
            configRepository: VirtualDisplayConfigRepository(store: store),
            runtimeDriver: makeVirtualDisplayRuntimeDriver(),
            enhancementRepository: restoreEnhancements ? .init(persistenceContext: persistenceContext) : nil,
            physicalCatalog: physicalCatalog
        )
    }
}
