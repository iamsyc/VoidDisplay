import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplaySharing

@MainActor
struct AppBootstrapCaptureSharingBundle {
    let capturePreviewService: any CapturePreviewServiceProtocol
    let catalogService: ScreenCaptureCatalogService
    let captureRegistry: DisplayCaptureRegistry
    let sharingService: any SharingServiceProtocol
}

extension AppBootstrap {
    static func makeCaptureSharingBundle(
        physicalDisplayProvider: any PhysicalDisplayCatalogProviding,
        catalog: ScreenCaptureCatalogService?,
        capturePreviewService: (any CapturePreviewServiceProtocol)?,
        sharingService: (any SharingServiceProtocol)?,
        virtualDisplay: AppBootstrapVirtualDisplayBundle,
        persistence: AppBootstrapPersistenceBundle
    ) -> AppBootstrapCaptureSharingBundle {
        let resolvedCapturePreviewService = capturePreviewService ?? CapturePreviewService()
        let catalogService = catalog ?? ScreenCaptureCatalogService(
            permissionProvider: ScreenCapturePermissionProviderFactory.makeDefault(environment: persistence.environment),
            loadShareableDisplays: ScreenCaptureShareableDisplayLoaderFactory.makeDefault(environment: persistence.environment),
            physicalDisplayProvider: physicalDisplayProvider
        )
        let relayProcessController = RelayProcessController()
        #if DEBUG
        let authorizeCapture = AcceptanceLaunch.captureAuthorization(for: virtualDisplay.facade)
        #else
        let authorizeCapture: DisplayCaptureRegistry.AuthorizeCapture? = nil
        #endif
        let captureRegistry = DisplayCaptureRegistry(
            performanceMode: persistence.capturePerformancePreferences.mode,
            isHDRDisplay: { virtualDisplay.facade.isHDRDisplay($0) },
            authorizeCapture: authorizeCapture,
            makeShareFrameConsumer: {
                RelaySessionHub(relayProcessController: relayProcessController)
            }
        )

        let resolvedSharingService = sharingService ?? makeSharingService(
            persistence: persistence,
            relayProcessController: relayProcessController,
            captureRegistry: captureRegistry
        )
        return AppBootstrapCaptureSharingBundle(
            capturePreviewService: resolvedCapturePreviewService,
            catalogService: catalogService,
            captureRegistry: captureRegistry,
            sharingService: resolvedSharingService
        )
    }

    private static func makeSharingService(
        persistence: AppBootstrapPersistenceBundle,
        relayProcessController: RelayProcessController,
        captureRegistry: DisplayCaptureRegistry
    ) -> any SharingServiceProtocol {
        let idStore = DisplayShareIDStore(persistenceContext: persistence.context)
        let capture: DisplaySharingCoordinator.AcquireShare = { display, invalidationContext in
            try await captureRegistry.acquireShare(
                display: SendableDisplay(display),
                invalidationContext: invalidationContext
            )
        }
        let sharingCoordinator = DisplaySharingCoordinator(
            idStore: idStore,
            acquireShare: persistence.useCaptureFixture ? UITestCaptureFixture.acquireShare() : capture
        )
        return SharingService(
            webServiceController: WebServiceController(relayProcessController: relayProcessController),
            sharingCoordinator: sharingCoordinator
        )
    }
}
