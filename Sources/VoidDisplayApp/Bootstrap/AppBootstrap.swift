import Foundation
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplaySharing
import VoidDisplayVirtualDisplay

@MainActor
package enum AppBootstrap {
    private static let xCTestConfigurationEnvironmentKey = "XCTestConfigurationFilePath"

    package struct StartupPlan {
        var shouldRestoreVirtualDisplays: Bool

        static let standard = StartupPlan(shouldRestoreVirtualDisplays: true)
        static let skipAll = StartupPlan(shouldRestoreVirtualDisplays: false)
    }

    package static func makeEnvironment() -> AppEnvironment {
        guard UITestRuntime.isEnabled else {
            return makeEnvironment(preview: false)
        }

        let facade = UITestVirtualDisplayFacade()
        let scenario = UITestRuntime.scenario
        let runningIDs: ScreenCaptureCatalogService.ActiveDisplayIDsProvider = {
            Set(facade.snapshot.runtimeDisplayIDByConfigId.values)
        }
        let physical = HeadlessDisplayCatalog()
        let catalog = ScreenCaptureCatalogService(
            loadShareableDisplays: UITestScreenCaptureCatalogFixture.makeLoader(for: scenario, runningManagedIDs: runningIDs),
            displayTopologySignatureProvider: {
                UITestScreenCaptureCatalogFixture.topology(
                    displayIDs: UITestScreenCaptureCatalogFixture.activeDisplayIDs(for: scenario, runningManagedIDs: runningIDs()),
                    mainDisplayID: facade.mainDisplayID,
                    managed: facade.snapshot.managedDisplays.filter(\.isLiveRuntime).map { ($0.displayID, $0.configId, $0.serialNum) }
                )
            }
        )
        return makeEnvironment(
            preview: false,
            capturePreviewService: scenario == .menuBarQuickActions
                ? MenuBarQuickActionsUITestFixture.capturePreviewService()
                : nil,
            virtualDisplayFacade: facade,
            physicalDisplayProvider: physical,
            catalogService: catalog,
            startupPlan: .init(
                shouldRestoreVirtualDisplays: ![
                    .menuBarQuickActions, .previewActive, .previewRecovery
                ].contains(scenario)
            )
        )
    }

    package static func makeEnvironment(
        preview: Bool,
        capturePreviewService: (any CapturePreviewServiceProtocol)? = nil,
        sharingService: (any SharingServiceProtocol)? = nil,
        virtualDisplayFacade: (any VirtualDisplayFacade)? = nil,
        physicalDisplayProvider: (any PhysicalDisplayConnectionTracking)? = nil,
        catalogService: ScreenCaptureCatalogService? = nil,
        appliedBadgeDisplayDuration: Duration = .seconds(2.5),
        startupPlan: StartupPlan? = nil,
        isRunningUnderXCTestOverride: Bool? = nil
    ) -> AppEnvironment {
        let configuration = resolveConfiguration(
            preview: preview,
            startupPlan: startupPlan,
            isRunningUnderXCTestOverride: isRunningUnderXCTestOverride
        )
        let persistence = makePersistenceBundle(configuration: configuration)
        let physicalCatalogProvider = physicalDisplayProvider ?? SystemPhysicalDisplayCatalogProvider(
            isManagedDisplay: { vendor, product in
                vendor == ManagedVirtualDisplayIdentity.vendorID && product == ManagedVirtualDisplayIdentity.productID
            },
            managedMode: { displayID, serial in
                guard let reading = ManagedDisplayReadback.shared.observation(
                    displayID: displayID, serialNumber: serial
                ) else { return nil }
                let mode = reading.mode
                return (reading.serialNumber, mode.id, mode.pixelWidth, mode.pixelHeight,
                        mode.refreshRate, reading.sizeInMillimeters)
            }
        )
        let virtualDisplay = makeVirtualDisplayBundle(
            physicalCatalog: physicalCatalogProvider,
            facade: virtualDisplayFacade,
            persistenceContext: persistence.context,
            startupPlan: configuration.startupPlan
        )
        let captureSharing = makeCaptureSharingBundle(
            physicalDisplayProvider: physicalCatalogProvider,
            catalog: catalogService,
            capturePreviewService: capturePreviewService,
            sharingService: sharingService,
            virtualDisplay: virtualDisplay,
            persistence: persistence
        )
        let baseControllers = makeBaseControllerBundle(
            captureSharing: captureSharing,
            persistence: persistence
        )
        installObservabilityFailureBridge(observability: persistence.observability)
        let runtime = makeRuntimeBundle(
            controllers: baseControllers,
            captureSharing: captureSharing,
            virtualDisplay: virtualDisplay,
            persistence: persistence
        )
        let controllers = makeControllerBundle(
            base: baseControllers,
            virtualDisplay: virtualDisplay,
            persistence: persistence,
            runtime: runtime,
            appliedBadgeDisplayDuration: appliedBadgeDisplayDuration
        )
        wireRuntime(
            runtime: runtime,
            captureSharing: captureSharing,
            capturePerformancePreferences: persistence.capturePerformancePreferences
        )
        let startupTask = makeStartupTask(
            configuration: configuration,
            persistence: persistence,
            controllers: controllers,
            runtime: runtime
        )

        return AppEnvironment(
            capture: controllers.capture,
            observability: persistence.observability,
            sharing: controllers.sharing,
            virtualDisplay: controllers.virtualDisplay,
            displayRuntime: runtime.displayRuntime,
            sharingAdapter: runtime.sharingAdapter,
            capturePerformancePreferences: persistence.capturePerformancePreferences,
            feedbackController: persistence.feedbackController,
            launchAtLogin: LaunchAtLoginServiceFactory.makeDefault(),
            wallpaperProvider: SystemDisplayWallpaperProvider(),
            physicalCatalogProvider: physicalCatalogProvider,
            openScreenCapturePrivacySettings: { openURL in
                captureSharing.catalogService.openScreenCapturePrivacySettings(openURL: openURL)
            },
            startupTask: startupTask,
            captureRegistry: captureSharing.captureRegistry
        )
    }

    private static func resolveConfiguration(
        preview: Bool,
        startupPlan: StartupPlan?,
        isRunningUnderXCTestOverride: Bool?
    ) -> AppBootstrapConfiguration {
        let isRunningUnderXCTest = isRunningUnderXCTestOverride
            ?? (ProcessInfo.processInfo.environment[xCTestConfigurationEnvironmentKey] != nil)
        return AppBootstrapConfiguration(
            preview: preview,
            startupPlan: startupPlan ?? (isRunningUnderXCTest ? .skipAll : .standard)
        )
    }
}

struct HeadlessDisplayCatalog: PhysicalDisplayConnectionTracking {
    func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] { [] }
    func disconnect(_ id: UInt32) {}
}
