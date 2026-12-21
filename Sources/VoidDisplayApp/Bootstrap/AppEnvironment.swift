import Foundation
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplaySharing
import VoidDisplaySupport
import VoidDisplayVirtualDisplay

@MainActor
package struct AppEnvironment {
    package let capture: CaptureController
    package let observability: ObservabilityCenter
    package let sharing: SharingController
    package let virtualDisplay: VirtualDisplayController
    package let displayRuntime: DisplayRuntime
    package let sharingAdapter: DisplayRuntimeSharingAdapter
    package let capturePerformancePreferences: CapturePerformancePreferences
    package let feedbackController: AppSettingsFeedbackController
    package let launchAtLogin: any LaunchAtLoginServing
    package let wallpaperProvider: any DisplayWallpaperProviding
    package let physicalCatalogProvider: any PhysicalDisplayCatalogProviding
    package let openScreenCapturePrivacySettings: @MainActor (@escaping (URL) -> Void) -> Void
    private let startupTask: Task<Void, Never>
    private let captureRegistry: DisplayCaptureRegistry
    var authorizeCapture: DisplayCaptureRegistry.AuthorizeCapture? { captureRegistry.authorizeCapture }

    package init(
        capture: CaptureController,
        observability: ObservabilityCenter,
        sharing: SharingController,
        virtualDisplay: VirtualDisplayController,
        displayRuntime: DisplayRuntime,
        sharingAdapter: DisplayRuntimeSharingAdapter,
        capturePerformancePreferences: CapturePerformancePreferences,
        feedbackController: AppSettingsFeedbackController,
        launchAtLogin: any LaunchAtLoginServing = LaunchAtLoginServiceFactory.makeDefault(),
        wallpaperProvider: any DisplayWallpaperProviding = SystemDisplayWallpaperProvider(),
        physicalCatalogProvider: any PhysicalDisplayCatalogProviding = SystemPhysicalDisplayCatalogProvider(),
        openScreenCapturePrivacySettings: @escaping @MainActor (@escaping (URL) -> Void) -> Void,
        startupTask: Task<Void, Never>,
        captureRegistry: DisplayCaptureRegistry
    ) {
        self.capture = capture
        self.observability = observability
        self.sharing = sharing
        self.virtualDisplay = virtualDisplay
        self.displayRuntime = displayRuntime
        self.sharingAdapter = sharingAdapter
        self.capturePerformancePreferences = capturePerformancePreferences
        self.feedbackController = feedbackController
        self.launchAtLogin = launchAtLogin
        self.wallpaperProvider = wallpaperProvider
        self.physicalCatalogProvider = physicalCatalogProvider
        self.openScreenCapturePrivacySettings = openScreenCapturePrivacySettings
        self.startupTask = startupTask
        self.captureRegistry = captureRegistry
    }

    package func waitForStartupTasks() async {
        await startupTask.value
    }

    package func prepareForTermination() async {
        AppLog.general.notice("Stopping capture before application termination.")
        startupTask.cancel()
        displayRuntime.cancelStartupRestore()
        await displayRuntime.prepareForTermination()
        await sharingAdapter.stopAllLANWebViewSharing(runtime: displayRuntime)
        sharing.stopWebService()
        await captureRegistry.shutdown()
        await startupTask.value
        virtualDisplay.shutdownDisplays()
        AppLog.general.notice("Capture stopped; application may terminate.")
    }
}
