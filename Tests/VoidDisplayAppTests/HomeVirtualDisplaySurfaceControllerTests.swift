@testable import VoidDisplayApp
@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
@testable import VoidDisplayRuntime
@testable import VoidDisplaySharing
@testable import VoidDisplayTestingSupport
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
import Foundation
import Observation
import Testing

@MainActor
struct HomeVirtualDisplaySurfaceControllerTests {
    @Test(.timeLimit(.minutes(1)))
    func oldSharingInvalidationDoesNotAlertOrStopNewHomeRequest() async throws {
        let service = MockSharingService()
        service.isWebServiceRunning = true
        let facade = makeFacade()
        let (_, environment) = makeHomeController(sharingService: service, virtualDisplayFacade: facade)
        environment.sharing.configureObservability(nil)
        let captureAdapter = DisplayRuntimeCaptureAdapter(controller: environment.capture, sharingController: environment.sharing)
        let catalog = environment.capture.displayCatalogState
        let catalogService = ScreenCaptureCatalogService(
            store: catalog, displayTopologySignatureProvider: { catalog.lastLoadedActiveDisplayTopologySignature ?? [] }
        )
        // Keep catalog refresh outside this lifecycle test so it never consults real permissions.
        let runtime = DisplayRuntime(
            catalogProvider: DisplayRuntimeCatalogAdapter(service: catalogService),
            captureProvider: captureAdapter,
            sharingProvider: environment.sharingAdapter,
            virtualDisplayProvider: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade),
            sharingCommander: environment.sharingAdapter,
            captureIntentCommander: captureAdapter
        )
        let controller = HomeVirtualDisplaySurfaceController(
            capture: environment.capture, sharing: environment.sharing, virtualDisplay: environment.virtualDisplay,
            capturePerformancePreferences: environment.capturePerformancePreferences,
            displayRuntime: runtime, sharingAdapter: environment.sharingAdapter
        )
        let item = try #require(controller.makeRenderState().presentation.items.first)
        let displayID = try #require(item.displayID)
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        catalog.displays = [display]
        catalog.hasScreenCapturePermission = true
        catalog.lastPreflightPermission = true
        catalog.lastLoadedActiveDisplayTopologySignature = [.init(displayID: displayID)]
        let firstStartEntered = AsyncStream<Void>.makeStream()
        let finishFirstStart = AsyncStream<Void>.makeStream()
        defer { finishFirstStart.continuation.finish() }
        service.startSharingHandler = { _ in
            if service.startSharingCallCount == 1 {
                firstStartEntered.continuation.yield(())
                var finish = finishFirstStart.stream.makeAsyncIterator()
                _ = await finish.next()
                return .invalidated
            }
            service.activeSharingDisplayIDs.insert(displayID)
            service.hasAnyActiveSharing = true
            return .started(())
        }
        let oldRequest = Task {
            defer { firstStartEntered.continuation.finish() }
            await controller.startWebView(item) { _ in
                Issue.record("The invalidated request must not open the share window.")
            }
        }
        var firstEntry = firstStartEntered.stream.makeAsyncIterator()
        try #require(await firstEntry.next() != nil, "The first request did not reach the sharing service.")
        let oldLease = try #require(runtime.currentConsumerLeaseSnapshot().first)
        #expect(oldLease.state == .attaching)

        environment.sharing.stopSharing(displayID: displayID)
        runtime.captureSessionDidTerminate(displayID: displayID)
        let stopCountAfterTermination = service.stopSharingCallCount
        #expect(runtime.consumerLease(leaseID: oldLease.id) == nil)

        let retryItem = try #require(controller.makeRenderState().presentation.items.first)
        let replacementLeaseCreated = AsyncStream<Void>.makeStream()
        withObservationTracking {
            _ = runtime.currentConsumerLeaseSnapshot()
        } onChange: {
            replacementLeaseCreated.continuation.yield(())
        }
        var openedConfigID: UUID?
        let newRequest = Task {
            defer { replacementLeaseCreated.continuation.finish() }
            await controller.startWebView(retryItem) { openedConfigID = $0 }
        }
        var leaseChange = replacementLeaseCreated.stream.makeAsyncIterator()
        try #require(await leaseChange.next() != nil, "The replacement request did not create a lease.")
        let newLease = try #require(runtime.currentConsumerLeaseSnapshot().first { $0.id != oldLease.id })
        #expect(newLease.state == .attaching)

        finishFirstStart.continuation.finish()
        await oldRequest.value
        await newRequest.value

        #expect(runtime.consumerLease(leaseID: newLease.id)?.state == .attached)
        #expect(controller.actionAlert == nil)
        #expect(openedConfigID == retryItem.id)
        #expect(service.stopSharingCallCount == stopCountAfterTermination)
        #expect(service.activeSharingDisplayIDs == [displayID])
        await environment.sharingAdapter.stopLANWebViewSharing(displayID: displayID, runtime: runtime)
        #expect(service.activeSharingDisplayIDs.isEmpty)
    }

    @Test
    func sharingPortDraftValidatesBeforePersisting() {
        let (controller, environment) = makeHomeController()
        let originalPort = environment.sharing.preferredWebServicePort

        controller.updateSharingPortDraft("70000")
        controller.applySharingPortDraft()

        #expect(controller.sharingPortErrorMessage != nil)
        #expect(environment.sharing.preferredWebServicePort == originalPort)

        controller.updateSharingPortDraft("18082")
        controller.applySharingPortDraft()

        #expect(controller.sharingPortInput == "18082")
        #expect(controller.sharingPortErrorMessage == nil)
        #expect(environment.sharing.preferredWebServicePort == 18082)
    }

    @Test
    func externalPortChangeDoesNotReplaceInvalidDraft() {
        let (controller, environment) = makeHomeController()
        let originalPort = environment.sharing.preferredWebServicePort

        controller.updateSharingPortDraft("70000")
        controller.applySharingPortDraft()
        environment.sharing.savePreferredWebServicePort(18083)
        controller.handlePreferredSharingPortChanged(from: originalPort, to: 18083)

        #expect(controller.sharingPortInput == "70000")
        #expect(controller.sharingPortErrorMessage != nil)
    }

    @Test
    func startingSharingRejectsInvalidPortBeforeStartingService() async throws {
        let service = MockSharingService()
        let facade = makeFacade()
        let (controller, environment) = makeHomeController(sharingService: service, virtualDisplayFacade: facade)
        let item = try #require(controller.makeRenderState().presentation.items.first)
        controller.updateSharingPortDraft("70000")

        controller.perform(.webView, for: item, openPreviewWindow: { _ in }, openSharePage: { _ in }, editConfig: { _ in })

        #expect(await waitUntil { controller.sharingPortErrorMessage != nil })
        #expect(service.startWebServiceCallCount == 0)
        #expect(service.startSharingCallCount == 0)
        #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func serviceStartFailureSurfacesErrorWithoutCreatingSharingLease() async throws {
        let service = MockSharingService()
        let failure = WebServiceStartFailure.listenerFailed(port: 18_085, message: "injected bind failure")
        service.startResult = .failed(failure)
        let (controller, environment) = makeHomeController(sharingService: service, virtualDisplayFacade: makeFacade())
        let item = try #require(controller.makeRenderState().presentation.items.first)
        controller.updateSharingPortDraft("18085")
        let alertChanges = AsyncStream<Void> { continuation in
            withObservationTracking {
                _ = controller.actionAlert
            } onChange: {
                continuation.yield(())
                continuation.finish()
            }
        }

        controller.perform(.webView, for: item, openPreviewWindow: { _ in }, openSharePage: { _ in }, editConfig: { _ in })

        for await _ in alertChanges { break }
        let alert = try #require(controller.actionAlert)
        #expect(alert.message == failure.userMessage)
        #expect(service.startWebServiceCallCount == 1)
        #expect(service.startSharingCallCount == 0)
        #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
        #expect(controller.isWebServiceRunning == false)
        controller.dismissActionAlert()
        #expect(controller.actionAlert == nil)
    }

    @Test(arguments: [HomeVirtualDisplayItemAction.moveUp, .moveDown])
    func reorderFailurePreservesConfigsAndExposesPersistenceError(action: HomeVirtualDisplayItemAction) throws {
        let facade = makeFacade()
        let originalConfigs = facade.currentDisplayConfigs
        facade.moveConfigError = NSError(domain: "surface-tests", code: 1)
        let (controller, environment) = makeHomeController(virtualDisplayFacade: facade)
        let item: HomeVirtualDisplayItemPresentation
        if case .moveUp = action {
            item = try #require(controller.makeRenderState().presentation.items.last)
        } else {
            item = try #require(controller.makeRenderState().presentation.items.first)
        }

        controller.perform(action, for: item, openPreviewWindow: { _ in }, openSharePage: { _ in }, editConfig: { _ in })

        #expect(environment.virtualDisplay.persistenceAlert?.title == String(localized: "Save Failed"))
        #expect(environment.virtualDisplay.displayConfigs == originalConfigs)
        #expect(facade.destroyDisplayByConfigCallCount == 0)
        #expect(facade.reconcileMainDisplayPolicyIfNeededCallCount == 0)
    }

    @Test
    func failedResetKeepsConfigsAndAllowsRetry() {
        let facade = makeFacade()
        let originalConfigs = facade.currentDisplayConfigs
        facade.resetAllVirtualDisplayDataError = NSError(domain: "surface-tests", code: 2)
        let (controller, environment) = makeHomeController(virtualDisplayFacade: facade)

        controller.resetConfigStore()

        #expect(environment.virtualDisplay.persistenceAlert?.title == String(localized: "Reset Failed"))
        #expect(environment.virtualDisplay.displayConfigs == originalConfigs)
        facade.resetAllVirtualDisplayDataError = nil
        controller.resetConfigStore()

        #expect(facade.resetAllVirtualDisplayDataCallCount == 2)
        #expect(environment.virtualDisplay.displayConfigs.isEmpty)
        #expect(environment.virtualDisplay.persistenceAlert == nil)
    }

    @Test func creationWithoutPreviewOnlyOpensTheGuideForItsConfig() async throws {
        let facade = makeFacade()
        let (controller, environment) = makeHomeController(virtualDisplayFacade: facade)
        let configID = try #require(facade.currentDisplayConfigs.last?.id)
        await controller.handleCreatedDisplay(.init(configID: configID, shouldOpenPreview: false)) { _ in
            Issue.record("Preview must stay closed")
        }
        #expect(controller.contentGuideConfigID == configID)
        #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
    }

    @Test func failedCreatedDisplayPreviewKeepsTheConfigAndRetryTarget() async throws {
        let facade = makeFacade()
        let configs = facade.currentDisplayConfigs
        let configID = try #require(configs.last?.id)
        facade.runtimeDisplayIDByConfigId[configID] = nil
        let (controller, environment) = makeHomeController(virtualDisplayFacade: facade)
        for _ in 0..<2 {
            await controller.handleCreatedDisplay(.init(configID: configID, shouldOpenPreview: true)) { _ in
                Issue.record("Unavailable display must not open a preview")
            }
            #expect(controller.contentGuideConfigID == configID)
            #expect(controller.previewFailureConfigID == configID)
            #expect(environment.virtualDisplay.displayConfigs == configs)
            #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
        }
    }

    @Test func oneRenderPassReadsEachRuntimeProviderOnce() {
        let facade = makeFacade()
        let (_, environment) = makeHomeController(virtualDisplayFacade: facade)
        let provider = CountingHomeRuntimeProvider(
            virtualDisplay: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade).makeVirtualDisplaySnapshot()
        )
        let runtime = DisplayRuntime(
            catalogProvider: provider, captureProvider: provider,
            sharingProvider: provider, virtualDisplayProvider: provider
        )
        let controller = HomeVirtualDisplaySurfaceController(
            capture: environment.capture, sharing: environment.sharing, virtualDisplay: environment.virtualDisplay,
            capturePerformancePreferences: environment.capturePerformancePreferences,
            displayRuntime: runtime, sharingAdapter: environment.sharingAdapter
        )
        let render = controller.makeRenderState()
        #expect(render.itemStates.count == 2)
        #expect(provider.readCounts == [1, 1, 1, 1])
        #expect(!controller.isCatalogLoading)
        #expect(provider.readCounts == [2, 1, 1, 1])
    }

    @Test func shareAddressQueryReadsOnlyCurrentVirtualDisplayAndRejectsUnknownConfiguration() throws {
        let facade = makeFacade()
        let config = try #require(facade.currentDisplayConfigs.first)
        let currentDisplayID = config.serialNum + 100_000
        let service = MockSharingService()
        service.isWebServiceRunning = true
        service.activeSharingDisplayIDs = [currentDisplayID]
        service.sharePagePathByDisplayID = [currentDisplayID: "/display/query-test"]
        let (_, environment) = makeHomeController(sharingService: service, virtualDisplayFacade: facade)
        facade.runtimeDisplayIDByConfigId[config.id] = currentDisplayID
        let provider = CountingHomeRuntimeProvider(
            virtualDisplay: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade).makeVirtualDisplaySnapshot()
        )
        let runtime = DisplayRuntime(
            catalogProvider: provider, captureProvider: provider,
            sharingProvider: provider, virtualDisplayProvider: provider
        )
        let controller = HomeVirtualDisplaySurfaceController(
            capture: environment.capture, sharing: environment.sharing, virtualDisplay: environment.virtualDisplay,
            capturePerformancePreferences: environment.capturePerformancePreferences,
            displayRuntime: runtime, sharingAdapter: environment.sharingAdapter
        )
        #expect(environment.virtualDisplay.runtimeDisplayID(for: config.id) == config.serialNum)
        #expect(controller.sharePageAddress(for: config.id) == environment.sharing.sharePageAddress(for: currentDisplayID))
        #expect(controller.sharePageAddress(for: UUID()) == nil)
        #expect(provider.readCounts == [0, 0, 0, 1])

        environment.sharing.stopWebService()
        #expect(controller.sharePageAddress(for: config.id) == nil)
        #expect(provider.readCounts == [0, 0, 0, 2])
    }

    @Test(arguments: [false, true])
    func openingExistingPreviewUsesCurrentRuntimeDisplayBeforeControllerRefresh(hasCachedDisplay: Bool) async throws {
        let facade = makeFacade()
        let config = try #require(facade.currentDisplayConfigs.first)
        if !hasCachedDisplay { facade.runtimeDisplayIDByConfigId.removeAll() }
        let (controller, environment) = makeHomeController(virtualDisplayFacade: facade)
        let currentDisplayID: UInt32 = 45_009
        facade.runtimeDisplayIDByConfigId[config.id] = currentDisplayID
        facade.currentRunningConfigIds.insert(config.id)
        let lease = makeHomeConsumerLease(
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            displayID: currentDisplayID, kind: .preview, state: .attached
        )
        environment.displayRuntime.consumerLeasesByID[lease.id] = lease

        #expect(environment.virtualDisplay.runtimeDisplayID(for: config.id) != currentDisplayID)
        let state = try #require(controller.makeRenderState().itemStates.first { $0.id == config.id })
        #expect(state.item.displayID == currentDisplayID)
        #expect(!state.isPreviewActionDisabled)
        var openedID: UUID?
        await controller.openPreview(configID: config.id) { openedID = $0.rawValue }
        #expect(openedID == lease.id.rawValue)
        #expect(controller.actionAlert == nil)
    }

    @Test func openingExistingPreviewSkipsUnrelatedRenderProviders() async throws {
        let facade = makeFacade()
        let config = try #require(facade.currentDisplayConfigs.first)
        let (_, environment) = makeHomeController(virtualDisplayFacade: facade)
        let provider = CountingHomeRuntimeProvider(
            virtualDisplay: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade).makeVirtualDisplaySnapshot()
        )
        let runtime = DisplayRuntime(
            catalogProvider: provider, captureProvider: provider,
            sharingProvider: provider, virtualDisplayProvider: provider
        )
        let lease = makeHomeConsumerLease(
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            displayID: config.serialNum, kind: .preview, state: .attached
        )
        runtime.consumerLeasesByID[lease.id] = lease
        let controller = HomeVirtualDisplaySurfaceController(
            capture: environment.capture, sharing: environment.sharing, virtualDisplay: environment.virtualDisplay,
            capturePerformancePreferences: environment.capturePerformancePreferences,
            displayRuntime: runtime, sharingAdapter: environment.sharingAdapter
        )
        let renderDisplayID = controller.makeRenderState().presentation.items.first { $0.id == config.id }?.displayID
        #expect(renderDisplayID == config.serialNum)
        #expect(provider.readCounts == [1, 1, 1, 1])
        let legacyPreviewID = CaptureUIComposition.previewActions(
            capture: environment.capture, displayRuntime: runtime,
            capturePerformancePreferences: environment.capturePerformancePreferences
        ).previewIDForDisplayID(try #require(renderDisplayID))
        #expect(legacyPreviewID?.rawValue == lease.id.rawValue)
        let legacyReads = provider.readCounts.reduce(0, +)
        provider.readCounts = [0, 0, 0, 0]
        var openedID: UUID?
        await controller.openPreview(configID: config.id) { openedID = $0.rawValue }
        #expect(openedID == lease.id.rawValue)
        #expect(provider.readCounts == [1, 0, 0, 2])
        let currentReads = provider.readCounts.reduce(0, +)
        print("OPTIMIZATION_METRIC preview_reuse before_provider_reads=\(legacyReads) after_provider_reads=\(currentReads)")
    }

    private func makeFacade() -> MockVirtualDisplayFacade {
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [UInt32(9_904), 9_905].map { serial in
            VirtualDisplayConfig(
                displayName: "Surface test", serialNum: serial,
                physicalWidth: 300, physicalHeight: 190,
                modes: [.init(width: 1_920, height: 1_080, refreshRate: 60, enableHiDPI: false)],
                desiredEnabled: false
            )
        }
        facade.runtimeDisplayIDByConfigId = Dictionary(uniqueKeysWithValues: facade.currentDisplayConfigs.map { ($0.id, $0.serialNum) })
        return facade
    }

}

@MainActor
private final class CountingHomeRuntimeProvider: DisplayRuntimeCatalogProviding, DisplayRuntimeCaptureProviding,
    DisplayRuntimeSharingProviding, DisplayRuntimeVirtualDisplayProviding {
    var readCounts = [0, 0, 0, 0]
    let virtualDisplay: DisplayRuntimeVirtualDisplaySnapshot

    init(virtualDisplay: DisplayRuntimeVirtualDisplaySnapshot) { self.virtualDisplay = virtualDisplay }

    func makeCatalogSnapshot() -> DisplayRuntimeCatalogSnapshot {
        readCounts[0] += 1
        return .empty
    }

    func makeCaptureSnapshot() -> DisplayRuntimeCaptureSnapshot {
        readCounts[1] += 1
        return .empty
    }

    func makeSharingSnapshot() -> DisplayRuntimeSharingSnapshot {
        readCounts[2] += 1
        return .empty
    }

    func makeVirtualDisplaySnapshot() -> DisplayRuntimeVirtualDisplaySnapshot {
        readCounts[3] += 1
        return virtualDisplay
    }
}
