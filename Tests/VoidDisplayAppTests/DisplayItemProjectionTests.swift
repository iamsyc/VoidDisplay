@testable import VoidDisplayApp
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
import Foundation
@testable import VoidDisplayInterface
@testable import VoidDisplayVirtualDisplayTestingSupport
import Testing

@MainActor
struct DisplayItemProjectionTests {
    @Test func mapsSummaryAndItemsInConfigOrder() throws {
        let firstID = try #require(UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))
        let secondID = try #require(UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"))
        let firstIdentity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: firstID)
        let previewLease = makeDisplayConsumerLease(
            surfaceIdentity: firstIdentity,
            displayID: 7101,
            kind: .preview,
            state: .attached
        )
        let webViewLease = makeDisplayConsumerLease(
            surfaceIdentity: firstIdentity,
            displayID: 7101,
            kind: .lanWebView,
            state: .attached,
            activeViewerCount: 2
        )
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedSurface(
                    configID: firstID,
                    displayID: 7101,
                    restoreOnLogin: true,
                    isRunning: true,
                    isLiveRuntime: true,
                    sharing: DisplayRuntimeSharingSurfaceState(
                        displayID: 7101,
                        isStarting: false,
                        isActive: true,
                        viewerCount: 2,
                        hasRoute: true
                    )
                ),
                managedSurface(
                    configID: secondID,
                    displayID: nil,
                    restoreOnLogin: false
                )
            ],
            catalog: .empty,
            capture: .empty,
            sharing: .empty,
            virtualDisplay: .empty,
            consumerLeases: [previewLease, webViewLease].map(DisplayRuntimeConsumerLeaseSnapshot.init),
            aggregatedDemands: [
                DisplayRuntimeAggregatedDemand(
                    surfaceIdentity: firstIdentity,
                    surfaceEpoch: .initial,
                    resolvedDisplayID: 7101,
                    activeLeaseIDs: [previewLease.id, webViewLease.id],
                    consumerKinds: [.preview, .lanWebView],
                    effectivePixelSize: DisplayRuntimePixelSize(width: 1920, height: 1080),
                    effectiveFramesPerSecond: 60,
                    capturesCursor: false,
                    qualityProfile: .mixed,
                    powerProfile: .automatic,
                    latencyPreference: .realtime,
                    activeViewerCount: 2,
                    permitsExplicitDowngrade: false
                )
            ]
        )

        let presentation = mapDisplayItems(
            snapshot: snapshot,
            displayConfigs: [
                config(id: firstID, name: "Desk Display", restoreOnLogin: true),
                config(id: secondID, name: "Spare Display", restoreOnLogin: false)
            ]
        )

        #expect(presentation.compactMap { $0.kind.virtualConfigID } == [firstID, secondID])
        #expect(presentation[0].name == "Desk Display")
        #expect(presentation[0].reference.target == .independent(firstID))
        #expect(snapshot.surfaces.first?.currentDisplayID == 7101)
        #expect(presentation[0].isEnabled)
        #expect(presentation[0].isPreviewing)
        #expect(presentation[0].isSharing)
        #expect(presentation[0].viewerCount == 2)
        #expect(presentation[0].accessibilitySummary.contains("Preview: Previewing"))
        #expect(presentation[0].accessibilitySummary.contains("Web Sharing: Sharing"))
        #expect(presentation[0].accessibilitySummary.contains(SharingConnectionText.status(2)))
        #expect(presentation[0].statusLabel == "Running")
        #expect(presentation[1].name == "Spare Display")
        #expect(presentation[1].reference.generation == nil)
        #expect(!presentation[1].hasShareLink)
        #expect(presentation[1].statusLabel == "Not Running")
        #expect(MenuBarSummary(presentation).virtualDisplayCount == 2)
        #expect(MenuBarSummary(presentation).runningVirtualDisplayCount == 1)
        #expect(MenuBarSummary(presentation).previewingCount == 1)
        #expect(MenuBarSummary(presentation).sharingCount == 1)
        #expect(MenuBarSummary(presentation).activeViewerCount == 2)
    }

    @Test func marksItemWhenVirtualDisplayNeedsAttention() throws {
        let configID = try #require(UUID(uuidString: "cccccccc-cccc-cccc-cccc-cccccccccccc"))
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedSurface(
                    configID: configID,
                    displayID: nil,
                    restoreOnLogin: true,
                    hasRestoreFailure: true
                )
            ],
            catalog: .empty,
            capture: .empty,
            sharing: .empty,
            virtualDisplay: .empty
        )

        let presentation = mapDisplayItems(
            snapshot: snapshot,
            displayConfigs: [config(id: configID, name: "Broken Display", restoreOnLogin: true)]
        )

        let item = try #require(presentation.first)
        #expect(item.unavailableReason != nil)
        #expect(item.statusLabel == "Startup Failed")
    }

    @Test func restoreOnLoginDoesNotMakeStoppedVirtualDisplayReadAsRunning() throws {
        let configID = try #require(UUID(uuidString: "dddddddd-dddd-dddd-dddd-dddddddddddd"))
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedSurface(
                    configID: configID,
                    displayID: nil,
                    restoreOnLogin: true,
                    isRunning: false,
                    isLiveRuntime: false
                )
            ],
            catalog: .empty,
            capture: .empty,
            sharing: .empty,
            virtualDisplay: .empty
        )

        let presentation = mapDisplayItems(
            snapshot: snapshot,
            displayConfigs: [config(id: configID, name: "Stopped Display", restoreOnLogin: true)]
        )

        let item = try #require(presentation.first)
        #expect(item.statusLabel == "Not Running")
        #expect(!item.isEnabled)
        #expect(MenuBarSummary(presentation).runningVirtualDisplayCount == 0)
    }

    @Test func routeWithoutSharingDoesNotExposeACapability() throws {
        let configID = try #require(UUID(uuidString: "12121212-1212-1212-1212-121212121212"))
        let displayID: DisplayRuntimeDisplayID = 7404
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedSurface(
                    configID: configID,
                    displayID: displayID,
                    restoreOnLogin: true,
                    isRunning: true,
                    isLiveRuntime: true,
                    sharing: DisplayRuntimeSharingSurfaceState(
                        displayID: displayID,
                        isStarting: false,
                        isActive: false,
                        viewerCount: 0,
                        hasRoute: true
                    )
                )
            ],
            catalog: .empty,
            capture: .empty,
            sharing: DisplayRuntimeSharingSnapshot(
                activeSharingDisplayIDs: [],
                startingDisplayIDs: [],
                isSharing: false,
                isWebServiceRunning: true,
                preferredPort: nil,
                sharingClientCount: 0,
                sharingClientCounts: [],
                lifecycle: DisplayRuntimeSharingLifecycle(
                    phase: .running,
                    requestedPort: nil,
                    boundPort: nil,
                    failureReason: nil,
                    hasFailureMessage: false
                ),
                routes: [DisplayRuntimeShareRoute(displayID: displayID, hasConcreteRoute: true)]
            ),
            virtualDisplay: .empty
        )

        let presentation = mapDisplayItems(
            snapshot: snapshot,
            displayConfigs: [config(id: configID, name: "Link Ready Display", restoreOnLogin: true)]
        )

        let item = try #require(presentation.first)
        // Route existence alone must not turn a stale capability into a copyable link.
        #expect(snapshot.sharing.routes.first?.hasConcreteRoute == true)
        #expect(!item.hasShareLink)
        #expect(!item.isSharing)
        #expect(!item.isPreviewing)
        #expect(item.viewerCount == 0)
        #expect(item.accessibilitySummary.contains("Preview: Off"))
        #expect(item.accessibilitySummary.contains("Web Sharing: Off"))
    }

    @Test func summaryUsesCurrentConfigItemsOnly() throws {
        let currentID = try #require(UUID(uuidString: "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"))
        let staleID = try #require(UUID(uuidString: "ffffffff-ffff-ffff-ffff-ffffffffffff"))
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedSurface(
                    configID: currentID,
                    displayID: nil,
                    restoreOnLogin: true
                ),
                managedSurface(
                    configID: staleID,
                    displayID: 7202,
                    restoreOnLogin: true,
                    isRunning: true,
                    isLiveRuntime: true
                )
            ],
            catalog: .empty,
            capture: .empty,
            sharing: .empty,
            virtualDisplay: .empty
        )

        let presentation = mapDisplayItems(
            snapshot: snapshot,
            displayConfigs: [config(id: currentID, name: "Current Display", restoreOnLogin: true)]
        )

        #expect(MenuBarSummary(presentation).virtualDisplayCount == 1)
        #expect(MenuBarSummary(presentation).runningVirtualDisplayCount == 0)
    }

    @Test func marksItemWhenSharingLifecycleFails() throws {
        let configID = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let snapshot = makeHomeRuntimeSnapshot(
            surfaces: [
                managedSurface(
                    configID: configID,
                    displayID: 7303,
                    restoreOnLogin: true,
                    isRunning: true,
                    isLiveRuntime: true,
                    sharing: DisplayRuntimeSharingSurfaceState(
                        displayID: 7303,
                        isStarting: false,
                        isActive: false,
                        viewerCount: 0,
                        hasRoute: false
                    )
                )
            ],
            catalog: .empty,
            capture: .empty,
            sharing: DisplayRuntimeSharingSnapshot(
                activeSharingDisplayIDs: [],
                startingDisplayIDs: [],
                isSharing: false,
                isWebServiceRunning: false,
                preferredPort: nil,
                sharingClientCount: 0,
                sharingClientCounts: [],
                lifecycle: DisplayRuntimeSharingLifecycle(
                    phase: .failed,
                    requestedPort: nil,
                    boundPort: nil,
                    failureReason: "sharing_lifecycle_failed",
                    hasFailureMessage: true
                ),
                routes: []
            ),
            virtualDisplay: .empty
        )

        let presentation = mapDisplayItems(
            snapshot: snapshot,
            displayConfigs: [config(id: configID, name: "Web Display", restoreOnLogin: true)]
        )

        let item = try #require(presentation.first)
        #expect(item.unavailableReason != nil)
    }

    private func config(
        id: UUID,
        name: String,
        restoreOnLogin: Bool
    ) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            id: id,
            displayName: name,
            serialNum: 91,
            physicalWidth: 300,
            physicalHeight: 190,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: restoreOnLogin
        )
    }

    private func managedSurface(
        configID: UUID,
        displayID: DisplayRuntimeDisplayID?,
        restoreOnLogin: Bool?,
        isRunning: Bool = false,
        isLiveRuntime: Bool = false,
        sharing: DisplayRuntimeSharingSurfaceState? = nil,
        hasRestoreFailure: Bool = false
    ) -> DisplaySurface {
        DisplaySurface(
            identity: .managedVirtualDisplay(configID: configID),
            kind: .managedVirtualDisplay,
            currentDisplayID: displayID,
            isAuxiliary: false,
            catalog: nil,
            capture: nil,
            sharing: sharing,
            managedVirtualDisplay: DisplayRuntimeManagedVirtualDisplaySurfaceState(
                configID: configID,
                serialNumber: 91,
                restoreOnLogin: restoreOnLogin,
                isRunning: isRunning,
                isLiveRuntime: isLiveRuntime,
                hasRestoreFailure: hasRestoreFailure,
                modeCount: 1,
                maximumPixelWidth: 1920,
                maximumPixelHeight: 1080
            )
        )
    }

}

@MainActor
func mapDisplayItems(snapshot: DisplayRuntimeSnapshot, displayConfigs: [VirtualDisplayConfig]) -> [DisplayItem] {
    let facade = MockVirtualDisplayFacade()
    facade.currentDisplayConfigs = displayConfigs
    let (_, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
    return DisplayItemMapper.buildItems(
        snapshot: snapshot, physicalDisplays: [], virtualDisplay: environment.virtualDisplay,
        sharing: environment.sharing, capture: environment.capture, displayRuntime: environment.displayRuntime
    )
}
