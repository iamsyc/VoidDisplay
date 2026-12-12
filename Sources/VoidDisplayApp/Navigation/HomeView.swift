import Foundation
import SwiftUI
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplaySharing
import VoidDisplaySupport
import VoidDisplayVirtualDisplay

package struct HomeView: View {
    private let observability: ObservabilityCenter
    private let feedbackController: AppSettingsFeedbackController
    private let displayRuntime: DisplayRuntime
    private let sharingAdapter: DisplayRuntimeSharingAdapter
    private let launchAtLogin: any LaunchAtLoginServing
    private let wallpaperProvider: any DisplayWallpaperProviding
    private let physicalCatalogProvider: any PhysicalDisplayCatalogProviding
    private let openScreenCapturePrivacySettings: @MainActor (@escaping (URL) -> Void) -> Void

    package init(
        observability: ObservabilityCenter,
        feedbackController: AppSettingsFeedbackController,
        displayRuntime: DisplayRuntime,
        sharingAdapter: DisplayRuntimeSharingAdapter,
        launchAtLogin: any LaunchAtLoginServing = LaunchAtLoginServiceFactory.makeDefault(),
        wallpaperProvider: any DisplayWallpaperProviding = SystemDisplayWallpaperProvider(),
        physicalCatalogProvider: any PhysicalDisplayCatalogProviding = SystemPhysicalDisplayCatalogProvider(),
        openScreenCapturePrivacySettings: @escaping @MainActor (@escaping (URL) -> Void) -> Void
    ) {
        self.observability = observability
        self.feedbackController = feedbackController
        self.displayRuntime = displayRuntime
        self.sharingAdapter = sharingAdapter
        self.launchAtLogin = launchAtLogin
        self.wallpaperProvider = wallpaperProvider
        self.physicalCatalogProvider = physicalCatalogProvider
        self.openScreenCapturePrivacySettings = openScreenCapturePrivacySettings
    }

    package var body: some View {
        StudioWindowView(
            observability: observability,
            feedbackController: feedbackController,
            displayRuntime: displayRuntime,
            sharingAdapter: sharingAdapter,
            launchAtLogin: launchAtLogin,
            wallpaperProvider: wallpaperProvider,
            physicalCatalogProvider: physicalCatalogProvider,
            openScreenCapturePrivacySettings: openScreenCapturePrivacySettings
        )
    }
}
