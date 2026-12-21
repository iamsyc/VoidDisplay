@testable import VoidDisplayApp
@testable import VoidDisplayCapture
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
import Foundation
import Observation
import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport

/// Observe the first trial publication. A stalled transaction must still fail
/// within one trial window, even if the runtime never publishes a state.
@MainActor
func waitForDisplayTrial(_ runtime: DisplayRuntime) async -> Bool {
    let (changes, signal) = AsyncStream<Void>.makeStream()
    let current = withObservationTracking {
        runtime.activeSafetyNet
    } onChange: {
        signal.finish()
    }
    if let current { return current.phase == .awaitingTrial }
    let deadline = Task {
        try await Task.sleep(for: .seconds(15))
        signal.finish()
    }
    defer { deadline.cancel() }
    var iterator = changes.makeAsyncIterator()
    _ = await iterator.next()
    return runtime.activeSafetyNet?.phase == .awaitingTrial
}

@MainActor
func makeDisplayWorkspace(
    captureService: MockCapturePreviewService = MockCapturePreviewService(),
    sharingService: MockSharingService = MockSharingService(),
    virtualDisplayFacade: MockVirtualDisplayFacade = MockVirtualDisplayFacade()
) -> (DisplayWorkspace, AppEnvironment) {
    let runningDisplayIDs: ScreenCaptureCatalogService.ActiveDisplayIDsProvider = {
        Set(virtualDisplayFacade.currentRunningConfigIds.compactMap { virtualDisplayFacade.runtimeDisplayIDByConfigId[$0] })
    }
    let catalog = ScreenCaptureCatalogService(
        permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: false),
        loadShareableDisplays: {
            runningDisplayIDs().sorted().map { SharedMockSCDisplay.make(displayID: $0, width: 1920, height: 1080) }
        },
        physicalDisplayProvider: HeadlessDisplayCatalog(),
        displayTopologySignatureProvider: {
            UITestScreenCaptureCatalogFixture.topology(
                displayIDs: runningDisplayIDs(), mainDisplayID: nil,
                managed: virtualDisplayFacade.snapshot.managedDisplays.filter(\.isLiveRuntime).map { ($0.displayID, $0.configId, $0.serialNum) }
            )
        }
    )
    let environment = AppBootstrap.makeEnvironment(
        preview: true,
        capturePreviewService: captureService,
        sharingService: sharingService,
        virtualDisplayFacade: virtualDisplayFacade,
        physicalDisplayProvider: HeadlessDisplayCatalog(),
        catalogService: catalog,
        startupPlan: .init(shouldRestoreVirtualDisplays: false),
        isRunningUnderXCTestOverride: true
    )
    let workspace = DisplayWorkspace(environment: environment)
    workspace.copyLink = { _ in }
    workspace.openURL = { _ in }
    return (workspace, environment)
}

@MainActor
func workspaceWithRuntime(
    _ runtime: DisplayRuntime, environment: AppEnvironment, captureRegistry: DisplayCaptureRegistry = DisplayCaptureRegistry()
) -> DisplayWorkspace {
    let workspace = DisplayWorkspace(environment: AppEnvironment(
        capture: environment.capture, observability: environment.observability, sharing: environment.sharing,
        virtualDisplay: environment.virtualDisplay, displayRuntime: runtime, sharingAdapter: environment.sharingAdapter,
        capturePerformancePreferences: environment.capturePerformancePreferences, feedbackController: environment.feedbackController,
        launchAtLogin: environment.launchAtLogin, wallpaperProvider: environment.wallpaperProvider,
        physicalCatalogProvider: environment.physicalCatalogProvider, openScreenCapturePrivacySettings: { _ in },
        startupTask: Task {}, captureRegistry: captureRegistry
    ))
    workspace.copyLink = { _ in }
    workspace.openURL = { _ in }
    return workspace
}

func makeDisplayConsumerLease(
    surfaceIdentity: DisplaySurfaceIdentity,
    displayID: DisplayRuntimeDisplayID,
    kind: DisplaySurfaceConsumerKind,
    state: DisplayRuntimeConsumerLeaseState,
    activeViewerCount: Int = 0,
    lastFailureCode: String? = nil
) -> DisplayRuntimeConsumerLease {
    DisplayRuntimeConsumerLease(
        surfaceIdentity: surfaceIdentity,
        surfaceEpoch: .initial,
        resolvedDisplayID: displayID,
        kind: kind,
        owner: .init(source: .localUI, redactedLabel: nil),
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2),
        state: state,
        demand: DisplayRuntimeConsumerDemand(
            sourcePixelSize: DisplayRuntimePixelSize(width: 1920, height: 1080),
            preferredPixelSize: nil,
            maximumPixelSize: nil,
            sourceFramesPerSecond: 60,
            preferredFramesPerSecond: nil,
            capturesCursor: false,
            powerProfile: .automatic,
            latencyPreference: .realtime,
            activeViewerCount: activeViewerCount
        ),
        lastFailureCode: lastFailureCode
    )
}

func makeHomeRuntimeSnapshot(
    surfaces: [DisplaySurface],
    catalog: DisplayRuntimeCatalogSnapshot = .empty,
    capture: DisplayRuntimeCaptureSnapshot = .empty,
    sharing: DisplayRuntimeSharingSnapshot = .empty,
    virtualDisplay: DisplayRuntimeVirtualDisplaySnapshot = .empty,
    transactions: DisplayRuntimeTransactionSnapshot = .empty,
    consumerLeases: [DisplayRuntimeConsumerLeaseSnapshot] = [],
    aggregatedDemands: [DisplayRuntimeAggregatedDemand] = [],
    effectiveCaptureIntents: [DisplayRuntimeEffectiveCaptureIntent] = []
) -> DisplayRuntimeSnapshot {
    DisplayRuntimeSnapshot(
        surfaces: surfaces,
        catalog: catalog,
        capture: capture,
        sharing: sharing,
        virtualDisplay: virtualDisplay,
        transactions: transactions,
        consumerLeases: consumerLeases,
        aggregatedDemands: aggregatedDemands,
        effectiveCaptureIntents: effectiveCaptureIntents
    )
}
