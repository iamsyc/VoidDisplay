@testable import VoidDisplayApp
@testable import VoidDisplayCapture
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
import CoreGraphics
import Foundation
@testable import VoidDisplayInterface
import Testing

@MainActor
struct MenuBarQuickActionsTests {
    @Test
    func menuBarSetsPrimaryWithoutReorderingOrChangingLoginPreference() async throws {
        let facade = RemoteDisplaySample.makeFacade()
        let initialConfigs = facade.currentDisplayConfigs
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let b = RemoteDisplaySample.r14B.id
        let row = try #require(controller.presentation.items.first { $0.kind.virtualConfigID == b })
        #expect(row.primary.canSelect)
        let result = await controller.perform(.setPrimary(row.reference), from: .menuBar)
        #expect(result.status == .applied)
        let didSetPrimary = await waitUntil { environment.virtualDisplay.preferredPrimary == .independent(b) }
        #expect(didSetPrimary)
        #expect(facade.primaryRequests == [.independent(b)])
        #expect(facade.currentDisplayConfigs == initialConfigs)
        let trace = try #require(environment.displayRuntime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.source == .menuBar)
        #expect(trace.primaryTarget == .independent(b))
        #expect(trace.primaryResult?.succeeded == true)
    }

    @Test
    func studioAndMenuBarUseInstancesWhenLoginPreferencesDisagree() async throws {
        let b = RemoteDisplaySample.r14B.id
        let desktop = RemoteDisplaySample.r27.id
        let facade = RemoteDisplaySample.makeFacade()
        facade.nextDisplayIDByConfigId[desktop] = 304
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let displays = environment.virtualDisplay
        try displays.setRestoreOnLogin(configId: b, enabled: true)
        try displays.setRestoreOnLogin(configId: b, enabled: false)
        try displays.setRestoreOnLogin(configId: desktop, enabled: true)
        let studio = DisplayItemMapper.buildItems(
            snapshot: environment.displayRuntime.makeSnapshot(),
            physicalDisplays: [],
            virtualDisplay: displays,
            sharing: environment.sharing,
            capture: environment.capture,
            displayRuntime: environment.displayRuntime
        )
        let menu = controller.presentation
        #expect(studio.map(\.isEnabled) == [true, true, true, false])
        #expect(menu.items.map(\.isEnabled) == studio.map(\.isEnabled))
        #expect(menu.items.map { $0.virtualConfig?.restoreOnLogin } == [true, false, false, true])
        #expect(MenuBarSummary(menu.items).runningVirtualDisplayCount == 3)
        #expect(facade.disableRuntimeDisplayByConfigIDs.isEmpty)
        #expect(facade.enableRuntimeDisplayConfigIDs.isEmpty)

        let bRow = try #require(menu.items.first { $0.kind.virtualConfigID == b })
        let desktopRow = try #require(menu.items.first { $0.kind.virtualConfigID == desktop })
        #expect(bRow.isEnabled && !desktopRow.isEnabled)
        #expect(bRow.menuMediaTarget == bRow.reference)
        #expect(desktopRow.menuMediaTarget == nil)
        #expect(await controller.perform(.setRunning(bRow.reference, enabled: !bRow.isEnabled), from: .menuBar).status == .applied)
        #expect(!controller.presentation.items.contains { $0.isToggling })
        #expect(await controller.perform(.setRunning(desktopRow.reference, enabled: !desktopRow.isEnabled), from: .menuBar).status == .applied)
        #expect(!controller.presentation.items.contains { $0.isToggling })
        #expect(facade.setRestoreOnLoginRequests.map { $0.0 } == [b, b, desktop])
        #expect(facade.disableRuntimeDisplayByConfigIDs == [b])
        #expect(facade.enableRuntimeDisplayConfigIDs == [desktop])
        #expect(displays.getConfig(b)?.restoreOnLogin == false)
        #expect(displays.getConfig(desktop)?.restoreOnLogin == true)
        #expect(controller.presentation.items.map(\.isEnabled) == [true, true, false, true])
        let updated = controller.presentation.items
        #expect(updated.first { $0.kind.virtualConfigID == b }?.menuMediaTarget == nil)
        let started = try #require(updated.first { $0.kind.virtualConfigID == desktop }?.menuMediaTarget)
        #expect(started.target == desktopRow.reference.target)
        #expect(started.generation != nil)
    }

    @Test
    func menuBarDefersLastDisplayDisableUntilTheWindowCanReviewIt() async throws {
        let facade = RemoteDisplaySample.makeFacade(online: [.r13: 301])
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let runtime = environment.displayRuntime
        let row = try #require(controller.presentation.items.first)
        var reviews = 0
        controller.openMain = { reviews += 1 }
        let result = await controller.perform(.setRunning(row.reference, enabled: false), from: .menuBar)
        #expect(result.status == .awaitingConfirmation)
        #expect(reviews == 1)
        #expect(controller.presentation.failureMessage == nil)
        #expect(facade.disableRuntimeDisplayByConfigIDs.isEmpty)
        let request = try #require(runtime.pendingRemovalConfirmation)
        #expect(request.source == .menuBar)
        #expect(request.configID == RemoteDisplaySample.r13.id)
        #expect(request.generation == 1)
        let cancelled = try await runtime.resolveRemovalConfirmation(id: request.id, allow: false)
        #expect(cancelled == .cancelled)
        #expect(runtime.pendingRemovalConfirmation == nil)
        let replay = try await runtime.resolveRemovalConfirmation(id: request.id, allow: true)
        #expect(replay == nil)
        #expect(facade.disableRuntimeDisplayByConfigIDs.isEmpty)
        #expect(controller.presentation.items.first?.isEnabled == true)
    }

    @Test
    func openPreviewReusesExistingSession() async throws {
        let displayID = CGDirectDisplayID(9_901)
        let previewID = UUID(uuidString: "00000000-0000-0000-0000-000000009901")!
        let config = makeConfig(restoreOnLogin: true)
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [config]
        facade.currentRunningConfigIds = [config.id]
        facade.runtimeDisplayIDByConfigId[config.id] = displayID
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let now = Date.now
        let leaseID = DisplayRuntimeConsumerLeaseID(rawValue: previewID)
        environment.displayRuntime.consumerLeasesByID[leaseID] = DisplayRuntimeConsumerLease(
            id: leaseID,
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            surfaceEpoch: .initial,
            resolvedDisplayID: displayID,
            kind: .preview,
            owner: .init(source: .localUI),
            createdAt: now,
            updatedAt: now,
            state: .attached,
            demand: .init(
                capturesCursor: false,
                powerProfile: .automatic,
                latencyPreference: .realtime
            )
        )
        let item = try #require(controller.presentation.items.first)
        var openedPreviewID: CapturePreviewID?
        controller.openPreview = { openedPreviewID = $0 }
        let result = await controller.perform(.preview(item.reference, enabled: true), from: .menuBar)
        #expect(result.status == .applied)
        let didOpenPreview = await waitUntil { openedPreviewID != nil }

        #expect(didOpenPreview)
        #expect(openedPreviewID?.rawValue == previewID)
    }

    @Test
    func toggleUsesSharedVirtualDisplayRuntime() async throws {
        let config = makeConfig(restoreOnLogin: false)
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [config]
        facade.nextDisplayIDByConfigId[config.id] = 9_902
        let (controller, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let item = try #require(controller.presentation.items.first)

        let request = Task { await controller.perform(.setRunning(item.reference, enabled: true), from: .menuBar) }
        let didRouteToggle = await waitUntil { facade.enableRuntimeDisplayCallCount == 1 }
        #expect(didRouteToggle)
        #expect(await request.value.status == .applied)
        #expect(controller.presentation.items.first?.isToggling == false)
        #expect(facade.currentDisplayConfigs == [config])
        #expect(facade.currentRunningConfigIds == [config.id])
        #expect(facade.runtimeDisplayIDByConfigId[config.id] == 9_902)
        #expect(facade.enableRuntimeDisplayConfigIDs == [config.id])
    }

    @Test
    func toggleFailureUsesExistingUserFacingErrorState() async throws {
        let config = makeConfig(restoreOnLogin: false)
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [config]
        facade.enableRuntimeDisplayError = VirtualDisplayOperationError.creationFailed
        let (controller, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let item = try #require(controller.presentation.items.first)

        let result = await controller.perform(.setRunning(item.reference, enabled: true), from: .menuBar)
        #expect(result.status == .failed)
        #expect(result.message?.isEmpty == false)
        #expect(controller.presentation.items.first?.isEnabled == false)
    }

    @Test func settingsUseSavedSharingPort() {
        let (_, environment) = makeDisplayWorkspace()
        var draft = SharingPortDraft(preferredPort: 8081)
        environment.sharing.savePreferredWebServicePort(18_084)
        draft.update(from: 8081, to: environment.sharing.preferredWebServicePort)
        #expect(environment.sharing.preferredWebServicePort == 18_084)
        #expect(draft.input == "18084")
    }

    @Test func copyShareAddressWritesExpectedURL() async throws {
        let service = MockSharingService()
        service.isWebServiceRunning = true
        service.activeSharingDisplayIDs = [301]
        service.hasAnyActiveSharing = true
        service.sharePagePathByDisplayID = [301: "/display/301/test-only"]
        let (workspace, environment) = makeDisplayWorkspace(
            sharingService: service, virtualDisplayFacade: RemoteDisplaySample.makeFacade()
        )
        let expectedAddress = try #require(environment.sharing.sharePageAddress(for: 301))
        let item = try #require(workspace.presentation.items.first)
        var copied: [String] = []
        workspace.copyLink = { copied.append($0) }
        let result = await workspace.perform(.copyLink(item.reference), from: .menuBar)
        #expect(result.status == .applied)
        #expect(copied == [expectedAddress])
        #expect(expectedAddress.hasSuffix("/display/301/test-only"))
        environment.sharing.stopWebService()
        #expect(workspace.shareAddress(for: item.reference) == nil)
        #expect(await workspace.perform(.copyLink(item.reference), from: .menuBar).status != .applied)
        #expect(copied == [expectedAddress])
    }

    @Test
    func stopWebViewReleasesExistingRuntimeLease() async throws {
        let displayID = CGDirectDisplayID(9_903)
        let config = makeConfig(restoreOnLogin: true)
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [config]
        facade.currentRunningConfigIds = [config.id]
        facade.runtimeDisplayIDByConfigId[config.id] = displayID
        let sharingService = MockSharingService()
        sharingService.activeSharingDisplayIDs = [displayID]
        sharingService.hasAnyActiveSharing = true
        let (controller, environment) = makeDisplayWorkspace(
            sharingService: sharingService,
            virtualDisplayFacade: facade
        )
        let leaseID = DisplayRuntimeConsumerLeaseID(rawValue: UUID())
        let now = Date.now
        environment.displayRuntime.consumerLeasesByID[leaseID] = DisplayRuntimeConsumerLease(
            id: leaseID,
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            surfaceEpoch: .initial,
            resolvedDisplayID: displayID,
            kind: .lanWebView,
            owner: .init(source: .sharingService, redactedLabel: "lan"),
            createdAt: now,
            updatedAt: now,
            state: .attached,
            demand: .init(
                capturesCursor: false,
                powerProfile: .automatic,
                latencyPreference: .realtime
            )
        )
        let item = try #require(controller.presentation.items.first)
        let result = await controller.perform(.share(item.reference, enabled: false), from: .menuBar)
        #expect(result.status == .applied)
        let didReleaseLease = await waitUntil {
            environment.displayRuntime.consumerLeasesByID[leaseID] == nil
        }

        #expect(didReleaseLease)
    }

    private func makeConfig(restoreOnLogin: Bool) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            displayName: "Menu Display",
            serialNum: 9_902,
            physicalWidth: 300,
            physicalHeight: 190,
            modes: [
                .init(width: 1_920, height: 1_080, refreshRate: 60, enableHiDPI: false)
            ],
            restoreOnLogin: restoreOnLogin
        )
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<2_000 {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}
