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
import VoidDisplayInterface
import Testing

@MainActor
struct DisplayWorkspaceLifecycleTests {
    @Test(.timeLimit(.minutes(1)))
    func oldSharingInvalidationDoesNotAlertOrStopReplacementLease() async throws {
        let service = MockSharingService()
        service.isWebServiceRunning = true
        let facade = makeFacade()
        let (_, environment) = makeDisplayWorkspace(sharingService: service, virtualDisplayFacade: facade)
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
        let controller = workspaceWithRuntime(runtime, environment: environment)
        let item = try #require(controller.presentation.items.first)
        let displayID = try #require(controller.output(for: item.reference))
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
            return await controller.perform(.share(item.reference, enabled: true), from: .menuBar)
        }
        var firstEntry = firstStartEntered.stream.makeAsyncIterator()
        try #require(await firstEntry.next() != nil, "The first request did not reach the sharing service.")
        let oldLease = try #require(runtime.currentConsumerLeaseSnapshot().first)
        #expect(oldLease.state == .attaching)

        environment.sharing.stopSharing(displayID: displayID)
        runtime.captureSessionDidTerminate(displayID: displayID)
        let stopCountAfterTermination = service.stopSharingCallCount
        #expect(runtime.consumerLease(leaseID: oldLease.id) == nil)

        let retryItem = try #require(controller.presentation.items.first)
        let replacementLeaseCreated = AsyncStream<Void>.makeStream()
        withObservationTracking {
            _ = runtime.currentConsumerLeaseSnapshot()
        } onChange: {
            replacementLeaseCreated.continuation.yield(())
        }
        let newRequest = Task {
            defer { replacementLeaseCreated.continuation.finish() }
            return await controller.perform(.share(retryItem.reference, enabled: true), from: .studio)
        }
        var leaseChange = replacementLeaseCreated.stream.makeAsyncIterator()
        try #require(await leaseChange.next() != nil, "The replacement request did not create a lease.")
        let newLease = try #require(runtime.currentConsumerLeaseSnapshot().first { $0.id != oldLease.id })
        #expect(newLease.state == .attaching)

        finishFirstStart.continuation.finish()
        #expect(await oldRequest.value.status == .cancelled)
        #expect(await newRequest.value.status == .applied)
        #expect(runtime.consumerLease(leaseID: newLease.id)?.state == .attached)
        #expect(controller.presentation.failureMessage == nil)
        #expect(controller.output(for: retryItem.reference) == displayID)
        #expect(service.stopSharingCallCount == stopCountAfterTermination)
        #expect(service.activeSharingDisplayIDs == [displayID])
        await environment.sharingAdapter.stopLANWebViewSharing(displayID: displayID, runtime: runtime)
        #expect(service.activeSharingDisplayIDs.isEmpty)
    }

    @Test
    func sharingPortDraftValidatesBeforePersisting() {
        let (_, environment) = makeDisplayWorkspace()
        let originalPort = environment.sharing.preferredWebServicePort
        var draft = SharingPortDraft(preferredPort: originalPort)

        draft.input = "70000"
        draft.apply(to: environment.sharing)

        #expect(draft.errorMessage != nil)
        #expect(environment.sharing.preferredWebServicePort == originalPort)

        draft.input = "18082"
        draft.apply(to: environment.sharing)

        #expect(draft.input == "18082")
        #expect(draft.errorMessage == nil)
        #expect(environment.sharing.preferredWebServicePort == 18082)
    }

    @Test
    func externalPortChangeDoesNotReplaceInvalidDraft() {
        let (_, environment) = makeDisplayWorkspace()
        let originalPort = environment.sharing.preferredWebServicePort
        var draft = SharingPortDraft(preferredPort: originalPort)

        draft.input = "70000"
        draft.apply(to: environment.sharing)
        environment.sharing.savePreferredWebServicePort(18083)
        draft.update(from: originalPort, to: 18083)

        #expect(draft.input == "70000")
        #expect(draft.errorMessage != nil)
    }

    @Test
    func startingSharingRejectsInvalidPortBeforeStartingService() async throws {
        let service = MockSharingService()
        let (_, environment) = makeDisplayWorkspace(sharingService: service, virtualDisplayFacade: makeFacade())
        var draft = SharingPortDraft(preferredPort: environment.sharing.preferredWebServicePort)
        draft.input = "70000"
        draft.apply(to: environment.sharing)
        #expect(draft.errorMessage != nil)
        #expect(service.startWebServiceCallCount == 0)
        #expect(service.startSharingCallCount == 0)
        #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func serviceStartFailureSurfacesErrorWithoutCreatingSharingLease() async throws {
        let service = MockSharingService()
        let failure = WebServiceStartFailure.listenerFailed(port: 18_085, message: "injected bind failure")
        service.startResult = .failed(failure)
        let (_, environment) = makeDisplayWorkspace(sharingService: service, virtualDisplayFacade: makeFacade())
        environment.sharing.savePreferredWebServicePort(18085)
        let alert = await environment.sharingAdapter.ensureSharingService(runtime: environment.displayRuntime)
        #expect(alert?.userMessage == failure.userMessage)
        #expect(service.startWebServiceCallCount == 1)
        #expect(service.startSharingCallCount == 0)
        #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
        #expect(!environment.sharing.isWebServiceRunning)
    }

    @Test(arguments: [true, false])
    func reorderFailurePreservesConfigsAndExposesPersistenceError(firstToLast: Bool) async throws {
        let facade = makeFacade()
        let originalConfigs = facade.currentDisplayConfigs
        facade.reorderConfigsError = NSError(domain: "surface-tests", code: 1)
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        var order = originalConfigs.map(\.id)
        if firstToLast { order.append(order.removeFirst()) }
        else { order.insert(order.removeLast(), at: 0) }
        let result = await controller.perform(.reorder(order), from: .studio)
        #expect(result.status == .failed && result.message != nil)
        #expect(environment.virtualDisplay.persistenceAlert?.title == String(localized: "Save Failed"))
        #expect(environment.virtualDisplay.displayConfigs == originalConfigs)
        #expect(facade.destroyDisplayByConfigCallCount == 0)
        #expect(facade.primaryRequests.isEmpty && facade.primaryRestoreRequests.isEmpty)
    }

    @Test func staleOrderIsNotReportedAsSavedAndCurrentOrderIsIdempotent() async {
        let facade = makeFacade()
        let initial = facade.currentDisplayConfigs
        let (workspace, _) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let ids = initial.map(\.id)
        let stale = await workspace.perform(.reorder(ids + [UUID()]), from: .studio)
        #expect(stale.status == .cancelled && !stale.saved)
        let current = await workspace.perform(.reorder(ids), from: .compact)
        #expect(current.status == .saved && current.saved)
        #expect(facade.currentDisplayConfigs == initial)
        #expect(facade.primaryRequests.isEmpty && facade.primaryRestoreRequests.isEmpty)
    }

    @Test
    func failedResetKeepsConfigsAndAllowsRetry() throws {
        let facade = makeFacade()
        let originalConfigs = facade.currentDisplayConfigs
        facade.resetAllVirtualDisplayDataError = NSError(domain: "surface-tests", code: 2)
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)

        #expect(throws: (any Error).self) { try controller.displays.resetVirtualDisplayData() }

        #expect(environment.virtualDisplay.persistenceAlert?.title == String(localized: "Reset Failed"))
        #expect(environment.virtualDisplay.displayConfigs == originalConfigs)
        facade.resetAllVirtualDisplayDataError = nil
        _ = try controller.displays.resetVirtualDisplayData()

        #expect(facade.resetAllVirtualDisplayDataCallCount == 2)
        #expect(environment.virtualDisplay.displayConfigs.isEmpty)
        #expect(environment.virtualDisplay.persistenceAlert == nil)
    }

    @Test func createOnlyReturnsTheNewTargetWithoutOpeningPreview() async throws {
        let facade = MockVirtualDisplayFacade()
        let configID = UUID()
        facade.createDisplayResult = .success(configID)
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        controller.openPreview = { _ in Issue.record("Preview must stay closed") }
        let result = await controller.perform(.create(.init(), enableImmediately: false), from: .studio)
        #expect(result.configID == configID && result.saved)
        #expect(controller.presentation.items.first?.reference.target == .independent(configID))
        #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
    }

    @Test func missingPreviewTargetDoesNotOpenOrDeleteConfiguration() async throws {
        let facade = makeFacade()
        let configs = facade.currentDisplayConfigs
        let configID = try #require(configs.last?.id)
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let ref = try #require(controller.presentation.items.last?.reference)
        facade.runtimeDisplayIDByConfigId[configID] = nil
        controller.openPreview = { _ in Issue.record("Unavailable display must not open a preview") }
        for _ in 0..<2 {
            let stale = await controller.perform(.preview(ref, enabled: true), from: .studio)
            #expect(stale.status == .cancelled)
            #expect(controller.presentation.items.last?.reference.target == ref.target)
            #expect(environment.virtualDisplay.displayConfigs == configs)
            #expect(environment.displayRuntime.currentConsumerLeaseSnapshot().isEmpty)
        }
    }

    @Test func oneRenderPassReadsEachRuntimeProviderOnce() {
        let facade = makeFacade()
        let (_, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let provider = CountingRuntimeProvider(
            virtualDisplay: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade).makeVirtualDisplaySnapshot()
        )
        let runtime = DisplayRuntime(
            catalogProvider: provider, captureProvider: provider,
            sharingProvider: provider, virtualDisplayProvider: provider
        )
        let controller = workspaceWithRuntime(runtime, environment: environment)
        let render = controller.presentation
        #expect(render.items.count == 2)
        #expect(provider.readCounts == [1, 1, 1, 1])
        #expect(!controller.runtime.currentCatalogSnapshot().isLoadingDisplays)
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
        let (_, environment) = makeDisplayWorkspace(sharingService: service, virtualDisplayFacade: facade)
        facade.runtimeDisplayIDByConfigId[config.id] = currentDisplayID
        let provider = CountingRuntimeProvider(
            virtualDisplay: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade).makeVirtualDisplaySnapshot()
        )
        let runtime = DisplayRuntime(
            catalogProvider: provider, captureProvider: provider,
            sharingProvider: provider, virtualDisplayProvider: provider
        )
        let controller = workspaceWithRuntime(runtime, environment: environment)
        #expect(environment.virtualDisplay.runtimeDisplayID(for: config.id) == config.serialNum)
        #expect(controller.shareAddress(for: .init(target: .independent(config.id), generation: 1)) == environment.sharing.sharePageAddress(for: currentDisplayID))
        #expect(controller.shareAddress(for: .init(target: .independent(UUID()), generation: 1)) == nil)
        #expect(provider.readCounts == [0, 0, 0, 1])

        environment.sharing.stopWebService()
        #expect(controller.shareAddress(for: .init(target: .independent(config.id), generation: 1)) == nil)
        #expect(provider.readCounts == [0, 0, 0, 2])
    }

    @Test(arguments: [false, true])
    func openingExistingPreviewUsesCurrentRuntimeDisplayBeforeControllerRefresh(hasCachedDisplay: Bool) async throws {
        let facade = makeFacade()
        let config = try #require(facade.currentDisplayConfigs.first)
        if !hasCachedDisplay { facade.runtimeDisplayIDByConfigId.removeAll() }
        let (controller, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let currentDisplayID: UInt32 = 45_009
        facade.runtimeDisplayIDByConfigId[config.id] = currentDisplayID
        facade.currentRunningConfigIds.insert(config.id)
        let lease = makeDisplayConsumerLease(
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            displayID: currentDisplayID, kind: .preview, state: .attached
        )
        environment.displayRuntime.consumerLeasesByID[lease.id] = lease

        #expect(environment.virtualDisplay.runtimeDisplayID(for: config.id) != currentDisplayID)
        let item = try #require(controller.presentation.items.first { $0.kind.virtualConfigID == config.id })
        #expect(controller.output(for: item.reference) == currentDisplayID)
        #expect(item.isPreviewing && !item.isTransitionBusy)
        var openedID: UUID?
        controller.openPreview = { openedID = $0.rawValue }
        let result = await controller.perform(.preview(item.reference, enabled: true), from: .menuBar)
        #expect(openedID == lease.id.rawValue)
        #expect(result.status == .applied && controller.presentation.failureMessage == nil)
    }

    @Test func openingExistingPreviewSkipsUnrelatedRenderProviders() async throws {
        let facade = makeFacade()
        let config = try #require(facade.currentDisplayConfigs.first)
        let (_, environment) = makeDisplayWorkspace(virtualDisplayFacade: facade)
        let provider = CountingRuntimeProvider(
            virtualDisplay: DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade).makeVirtualDisplaySnapshot()
        )
        let runtime = DisplayRuntime(
            catalogProvider: provider, captureProvider: provider,
            sharingProvider: provider, virtualDisplayProvider: provider
        )
        let lease = makeDisplayConsumerLease(
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            displayID: config.serialNum, kind: .preview, state: .attached
        )
        runtime.consumerLeasesByID[lease.id] = lease
        let controller = workspaceWithRuntime(runtime, environment: environment)
        let ref = try #require(controller.presentation.items.first { $0.kind.virtualConfigID == config.id }?.reference)
        #expect(ref == DisplayReference(target: .independent(config.id), generation: 1))
        #expect(provider.readCounts == [1, 1, 1, 1])
        let legacyPreviewID = CaptureUIComposition.previewActions(
            capture: environment.capture, displayRuntime: runtime,
            capturePerformancePreferences: environment.capturePerformancePreferences
        ).previewIDForDisplayID(config.serialNum)
        #expect(legacyPreviewID?.rawValue == lease.id.rawValue)
        let legacyReads = provider.readCounts.reduce(0, +)
        provider.readCounts = [0, 0, 0, 0]
        var openedID: UUID?
        controller.openPreview = { openedID = $0.rawValue }
        let result = await controller.perform(.preview(ref, enabled: true), from: .menuBar)
        #expect(result.status == .applied)
        #expect(openedID == lease.id.rawValue)
        #expect(provider.readCounts == [1, 0, 0, 2])
        let currentReads = provider.readCounts.reduce(0, +)
        #expect(currentReads < legacyReads)
        print("OPTIMIZATION_METRIC preview_reuse before_provider_reads=\(legacyReads) after_provider_reads=\(currentReads)")
    }

    private func makeFacade() -> MockVirtualDisplayFacade {
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [UInt32(9_904), 9_905].map { serial in
            VirtualDisplayConfig(
                displayName: "Surface test", serialNum: serial,
                physicalWidth: 300, physicalHeight: 190,
                modes: [.init(width: 1_920, height: 1_080, refreshRate: 60, enableHiDPI: false)],
                restoreOnLogin: false
            )
        }
        facade.currentRunningConfigIds = Set(facade.currentDisplayConfigs.map(\.id))
        facade.runtimeDisplayIDByConfigId = Dictionary(uniqueKeysWithValues: facade.currentDisplayConfigs.map { ($0.id, $0.serialNum) })
        return facade
    }

}

@MainActor
private final class CountingRuntimeProvider: DisplayRuntimeCatalogProviding, DisplayRuntimeCaptureProviding,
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
