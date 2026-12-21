import VoidDisplayCapabilities
@testable import VoidDisplayApp
@testable import VoidDisplayCapture
@testable import VoidDisplayRuntime
@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplayObservability
@testable import VoidDisplayTestingSupport
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing

@MainActor
@Suite(.serialized)
struct DisplayRuntimeAdapterTests {
    @Test(arguments: VirtualDisplayColorMode.allCases)
    func renderingSurvivesCreateAndEditContracts(color: VirtualDisplayColorMode) {
        let rendering = VirtualDisplayRendering(
            colorMode: color, automaticHiDPI: true, targetPixels: .init(width: 1080, height: 1920)
        )
        let config = VirtualDisplayConfig(
            displayName: "Portable", serialNum: 42, physicalWidth: 174, physicalHeight: 310,
            modes: [.init(width: 1080, height: 1920, refreshRate: 60, enableHiDPI: false)],
            rendering: rendering
        )
        let edit = DisplayRuntimeVirtualDisplayConfigEditDTO(adapterConfig: config)
        #expect(edit.fingerprint == config.editRebuildFingerprint)
        #expect(VirtualDisplayConfig(editDTO: edit) == config)
        let request = VirtualDisplayCreateRequest(
            displayName: config.displayName, serialNumber: config.serialNum,
            physicalWidthMillimeters: 174, physicalHeightMillimeters: 310,
            maximumPixelWidth: 2160, maximumPixelHeight: 3840,
            modes: config.resolutionModes, rendering: rendering, enableImmediately: false, restoreOnLogin: true
        )
        let create = DisplayRuntimeVirtualDisplayCreateRequest(request: request, source: .unknown)
        #expect(VirtualDisplayRendering(create.rendering) == rendering)
        #expect(!create.enableImmediately && create.restoreOnLogin)
        var other = config
        other.rendering.automaticHiDPI = false
        #expect(other.editRebuildFingerprint != edit.fingerprint)
        other = config
        other.rendering.colorMode = color == .sRGB ? .displayP3 : .sRGB
        #expect(other.editRebuildFingerprint != edit.fingerprint)
    }

    @Test func updatePlanRoundTripsAndExecutionRejectsUnannouncedExpansion() async throws {
        let facade = MockVirtualDisplayFacade()
        let config = VirtualDisplayConfig(
            displayName: "Remote", serialNum: 61, physicalWidth: 304, physicalHeight: 171,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)]
        )
        facade.currentDisplayConfigs = [config]
        facade.currentRunningConfigIds = [config.id]
        facade.runtimeDisplayIDByConfigId[config.id] = 63
        facade.generations[config.id] = 8
        facade.activeConfigs[config.id] = config
        facade.currentModes[config.id] = config.modes[0]
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        func plan(for edit: VirtualDisplayConfig) -> DisplayRuntimeVirtualDisplayUpdatePlan {
            adapter.preflightUpdate(.init(
                editedConfig: .init(adapterConfig: edit), expectedConfigFingerprint: config.editRebuildFingerprint,
                source: .editSaveAndRebuild
            ))
        }
        #expect(plan(for: config) == .unchanged)
        var smaller = config
        smaller.modes = [.init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)]
        #expect(plan(for: smaller) == .updateModes)
        facade.currentDisplayConfigs = [smaller]
        try await adapter.applyVirtualDisplayEdit(
            configID: config.id, plan: .updateModes, expectedConfigFingerprint: smaller.editRebuildFingerprint
        )
        let current = try #require(adapter.makeVirtualDisplaySnapshot().liveHost(config.id))
        #expect(current.generation == 8)
        #expect(current.displayID == 63)
        #expect(current.currentMode == current.activeModes.first)
        #expect(current.currentMode?.width == 1600)
        #expect(adapter.activeConfig(config.id) == .init(adapterConfig: smaller))
        var replacement = smaller
        replacement.modes = [.init(width: 1280, height: 720, refreshRate: 60, enableHiDPI: true)]
        let oldPlan = plan(for: replacement)
        #expect(oldPlan == .updateModes)
        facade.currentDisplayConfigs = [replacement]
        // The active descriptor now differs. The in-place plan cannot silently replace the host.
        facade.activeConfigs[config.id]?.displayName = "Changed since preflight"
        #expect(plan(for: replacement) == .replaceHost)
        #expect(plan(for: replacement).driverPlan == .replaceHost)
        await #expect(throws: DisplayRuntimeUpdatePlanChanged.self) {
            try await adapter.applyVirtualDisplayEdit(
                configID: config.id, plan: oldPlan, expectedConfigFingerprint: replacement.editRebuildFingerprint
            )
        }
        #expect(facade.rebuildVirtualDisplayCallCount == 0)
        #expect(adapter.makeVirtualDisplaySnapshot().liveHost(config.id) == current)
    }

    @Test func rebuildingThePreferredPrimaryLeavesBothPeerInstancesAndModesUntouched() async throws {
        let facade = RemoteDisplaySample.makeFacade()
        let target = RemoteDisplaySample.r13.id
        facade.preferredPrimary = .independent(target)
        facade.nextDisplayIDByConfigId[target] = 451
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let before = adapter.makeVirtualDisplaySnapshot()
        let result = try await adapter.rebuildVirtualDisplay(configID: target)
        let after = adapter.makeVirtualDisplaySnapshot()
        #expect(result.configID == target)
        #expect(result.preDisplayID == 301 && result.postDisplayID == 451)
        #expect(after.liveHost(target)?.generation == 2)
        #expect(after.preferredPrimary == before.preferredPrimary)
        #expect(facade.rebuildVirtualDisplayConfigIds == [target])
        for peer in [RemoteDisplaySample.r14A, .r14B] {
            let original = try #require(before.liveHost(peer.id))
            #expect(after.liveHost(peer.id) == original)
        }
    }

    @Test func laterSaveAfterGateCannotBeAppliedOrRolledBackByTheEarlierEdit() async throws {
        let facade = MockVirtualDisplayFacade()
        let active = VirtualDisplayConfig(
            displayName: "Active", serialNum: 99, physicalWidth: 304, physicalHeight: 171,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)]
        )
        facade.currentDisplayConfigs = [active]
        facade.currentRunningConfigIds = [active.id]
        facade.runtimeDisplayIDByConfigId[active.id] = 72
        facade.generations[active.id] = 3
        facade.activeConfigs[active.id] = active
        var earlier = active
        earlier.displayName = "Apply this"
        var later = active
        later.displayName = "Save only"
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let runtime = DisplayRuntime(
            virtualDisplayProvider: adapter, virtualDisplayCommander: adapter,
            observabilityRecorder: InterleavedSaveRecorder {
                #expect(facade.currentDisplayConfigs == [earlier])
                #expect(facade.preflightUpdate(earlier) == .replaceHost)
                #expect(facade.preflightUpdate(later) == .replaceHost)
                try facade.updateConfig(later, expectedConfigFingerprint: earlier.editRebuildFingerprint)
            },
            topologyWaitPolicy: .init(maximumSampleCount: 1, sampleIntervalNanoseconds: 0)
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(
                editedConfig: .init(adapterConfig: earlier), expectedConfigFingerprint: active.editRebuildFingerprint,
                source: .editSaveAndRebuild
            ), source: .editSaveAndRebuild
        )
        let gate = try await operation.waitForSaveGate()
        let result = try await operation.waitForTerminalResult()
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(gate.persistenceOutcome == .saved)
        #expect(result.status == .failed)
        #expect(trace.failure?.reason == "edit_request_stale")
        #expect(trace.virtualDisplayCommandOutcome == .invalidated)
        #expect(facade.updateConfigCallCount == 2)
        #expect(facade.currentDisplayConfigs == [later])
        #expect(facade.activeConfigs[active.id] == active)
        #expect(facade.generations[active.id] == 3)
        #expect(facade.rebuildVirtualDisplayCallCount == 0)
        #expect(facade.restoredRuntimeConfigIDs.isEmpty)
        #expect(runtime.activeSafetyNet == nil)
    }

    @Test func companionSessionMapsToAuxiliaryRuntimeSurface() throws {
        let companion = ExternalHiDPICompanionCoordinator.CompanionSession(
            id: UUID(), connectionID: UUID(), physicalDisplayID: 41, displayID: 91,
            serialNumber: 900_000, scale: .init(logicalWidth: 1600, logicalHeight: 900)
        )
        let snapshot = DisplayRuntimeVirtualDisplaySnapshot(commandSnapshot: MockVirtualDisplayFacade().snapshot, companions: [companion])
        #expect(snapshot.runningConfigIDs == [companion.id])
        #expect(snapshot.configs.isEmpty)
        let managed = try #require(snapshot.managedDisplays.first)
        #expect(managed.isCompanion)
        #expect(managed.companionTargetDisplayID == 41)
        #expect(managed.displayID == 91)
    }

    @Test func previewCancellationDoesNotRecordRuntimeFailure() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8431, width: 1920, height: 1080)
        let harness = previewHarness(display: display, beforeAcquirePreview: {
            throw CancellationError()
        })
        let outcome = await harness.runtime.attachPreviewConsumer(
            surfaceIdentity: .physicalDisplay(displayID: display.displayID),
            owner: .init(source: .localUI), demand: .init(preferredFramesPerSecond: 30, capturesCursor: false, powerProfile: .automatic, latencyPreference: .realtime)
        )
        guard case let .attached(lease, result) = outcome else {
            Issue.record("Expected the runtime attachment result.")
            return
        }
        #expect(result.outcome == .ignored)
        #expect(harness.runtime.makeSnapshot().latestFailure == nil)
        _ = await harness.runtime.detachPreviewConsumer(leaseID: lease.id)
    }

    @Test(arguments: [false, true])
    func sharingCancellationAndInvalidationDoNotRecordRuntimeFailure(cancel: Bool) async throws {
        let display = SharedMockSCDisplay.make(displayID: 8432, width: 1920, height: 1080)
        let harness = lanWebViewHarness(display: display, capturePerformancePreferences: adapterTestPerformancePreferences())
        harness.sharingService.startSharingHandler = { _ in
            if cancel { throw CancellationError() }
            return .invalidated
        }
        let outcome = await harness.runtime.attachLANWebViewConsumer(
            surfaceIdentity: .physicalDisplay(displayID: display.displayID),
            owner: .init(source: .sharingService), demand: .init(preferredFramesPerSecond: 30, capturesCursor: false, powerProfile: .automatic, latencyPreference: .realtime)
        )
        guard case let .attached(lease, result) = outcome else {
            Issue.record("Expected the runtime attachment result.")
            return
        }
        #expect(result.outcome == .ignored)
        #expect(harness.runtime.makeSnapshot().latestFailure == nil)
        _ = await harness.runtime.detachLANWebViewConsumer(leaseID: lease.id)
    }

    @Test func previewClosedDuringInitialAcquireReturnsInvalidated() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8433, width: 1920, height: 1080)
        let acquisition = TestEventGate("acquisition")
        defer { acquisition.cancel() }
        let harness = previewHarness(display: display, beforeAcquirePreview: {
            try await acquisition.pauseIgnoringCancellation()
        })
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller, displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences()
        )
        let start = Task {
            try await actions.startPreview(display, .init(displayName: "Closing Preview", resolutionText: "1920 × 1080", isVirtualDisplay: false))
        }
        try await acquisition.waitForEntry()
        let previewID = try #require(actions.previewIDForDisplayID(display.displayID))
        let close = Task { await actions.closePreview(previewID) }
        #expect(await waitUntil { harness.runtime.currentConsumerLeaseSnapshot().isEmpty })
        #expect(acquisition.release())
        if case .started = try await start.value {
            Issue.record("Closing during acquisition must invalidate the preview request.")
        }
        await close.value
        #expect(actions.previewIDForDisplayID(display.displayID) == nil)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(harness.runtime.makeSnapshot().latestFailure == nil)
    }
    @Test func terminatedInitialPreviewOpensRecoveryWindowAndAllowsFreshStart() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8426, width: 1920, height: 1080)
        let firstAcquisition = TestEventGate("firstAcquisition")
        defer { firstAcquisition.cancel() }
        var acquisitionCount = 0
        let harness = previewHarness(display: display, virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
            configID: UUID(), displayID: display.displayID
        ), beforeAcquirePreview: {
            acquisitionCount += 1
            if acquisitionCount == 1 {
                try await firstAcquisition.pauseIgnoringCancellation()
            }
        })
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller,
            displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences()
        )
        let first = Task {
            try await actions.startPreview(
                display,
                .init(displayName: "Preview Retry", resolutionText: "1920 × 1080", isVirtualDisplay: false)
            )
        }
        try await firstAcquisition.waitForEntry()
        let previewID = try #require(actions.previewIDForDisplayID(display.displayID))
        let leaseID = DisplayRuntimeConsumerLeaseID(rawValue: previewID.rawValue)
        harness.controller.removePreviewSessions(displayID: display.displayID)
        harness.runtime.captureSessionDidTerminate(displayID: display.displayID)
        #expect(firstAcquisition.release())
        guard case let .started(recoveryID) = try await first.value else {
            Issue.record("The interrupted request must open a recovery window for its retained lease.")
            return
        }
        #expect(recoveryID == previewID)
        #expect(harness.runtime.consumerLease(leaseID: leaseID)?.state == .failed)
        #expect(actions.previewSession(previewID) == nil)
        await actions.closePreview(previewID)
        #expect(harness.runtime.consumerLease(leaseID: leaseID) == nil)
        #expect(actions.previewIDForDisplayID(display.displayID) == nil)
        let restarted = try await actions.startPreview(
            display, .init(displayName: "Preview Retry", resolutionText: "1920 × 1080", isVirtualDisplay: true)
        )
        guard case let .started(restartedID) = restarted else {
            Issue.record("A fresh preview request must succeed.")
            return
        }
        #expect(restartedID != previewID)
        #expect(actions.previewSession(restartedID)?.displayID == display.displayID)

        await actions.closePreview(restartedID)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
    }

    @Test func failedInitialPreviewCannotResumeWithoutWindowAfterDisplayTransition() async throws {
        struct StartFailure: Error {}
        let display = SharedMockSCDisplay.make(displayID: 8427, width: 1920, height: 1080)
        var acquisitionCount = 0
        let configID = UUID()
        let harness = previewHarness(display: display, virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
            configID: configID, displayID: display.displayID
        ), beforeAcquirePreview: {
            acquisitionCount += 1
            if acquisitionCount == 1 { throw StartFailure() }
        })
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller, displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences()
        )
        do {
            _ = try await actions.startPreview(
                display,
                .init(displayName: "Preview Retry", resolutionText: "1920 × 1080", isVirtualDisplay: false)
            )
            Issue.record("Expected the injected preview failure.")
        } catch {}
        #expect(harness.controller.screenPreviewSessions.isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(harness.runtime.currentConsumerLeaseSnapshot().isEmpty)
        #expect(actions.previewIDForDisplayID(display.displayID) == nil)
        let surface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let transition = await harness.runtime.beginConsumerTransition(
            surfaceIdentities: [surface], previousDisplayIDs: [surface: display.displayID]
        )
        _ = await harness.runtime.completeConsumerTransition(
            transition, snapshot: harness.runtime.makeSnapshot(), topologyResult: nil
        )
        #expect(acquisitionCount == 1)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        let restarted = try await actions.startPreview(
            display, .init(displayName: "Preview Retry", resolutionText: "1920 × 1080", isVirtualDisplay: true)
        )
        guard case let .started(previewID) = restarted else {
            Issue.record("An explicit new preview request must succeed.")
            return
        }
        #expect(acquisitionCount == 2)
        #expect(actions.previewSession(previewID)?.displayID == display.displayID)
        await actions.closePreview(previewID)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
    }

    @Test func interruptedInitialPreviewOpensWindowForDisplayTransition() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8428, width: 1920, height: 1080)
        let configID = UUID()
        let firstAcquisition = TestEventGate("firstAcquisition")
        defer { firstAcquisition.cancel() }
        var acquisitionCount = 0
        let harness = previewHarness(display: display, virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
            configID: configID, displayID: display.displayID
        ), beforeAcquirePreview: {
            acquisitionCount += 1
            if acquisitionCount == 1 {
                try await firstAcquisition.pauseIgnoringCancellation()
            }
        })
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller, displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences()
        )
        let first = Task {
            try await actions.startPreview(
                display, .init(displayName: "Interrupted Preview", resolutionText: "1920 × 1080", isVirtualDisplay: true)
            )
        }
        try await firstAcquisition.waitForEntry()
        let lease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)
        let surface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let transitionTask = Task {
            await harness.runtime.beginConsumerTransition(
                surfaceIdentities: [surface], previousDisplayIDs: [surface: display.displayID]
            )
        }
        #expect(await waitUntil { harness.runtime.consumerLease(leaseID: lease.id)?.state == .restarting })
        #expect(firstAcquisition.release())
        let outcome = try await first.value
        guard case let .started(previewID) = outcome else {
            Issue.record("The retained preview lease must have a window throughout the transition.")
            return
        }
        #expect(previewID.rawValue == lease.id.rawValue)
        let transition = await transitionTask.value
        _ = await harness.runtime.completeConsumerTransition(
            transition, snapshot: harness.runtime.makeSnapshot(), topologyResult: nil
        )
        #expect(harness.runtime.consumerLease(leaseID: lease.id)?.state == .attached)
        #expect(actions.previewSession(previewID) != nil)
        #expect(acquisitionCount == 2)
        await actions.closePreview(previewID)
        #expect(harness.runtime.consumerLease(leaseID: lease.id) == nil)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
    }

    @Test(arguments: [false, true])
    func initialPreviewCompletionPreservesExplicitRetry(catalogUnavailable: Bool) async throws {
        let display = SharedMockSCDisplay.make(displayID: 8430, width: 1920, height: 1080)
        let firstAcquisition = TestEventGate("firstAcquisition")
        defer { firstAcquisition.cancel() }
        var acquisitionCount = 0
        let harness = previewHarness(display: display, virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
            configID: UUID(), displayID: display.displayID
        ), beforeAcquirePreview: {
            acquisitionCount += 1
            if acquisitionCount == 1 {
                try await firstAcquisition.pauseIgnoringCancellation()
            }
        })
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller, displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences()
        )
        let first = Task {
            try await actions.startPreview(
                display, .init(displayName: "Preview Retry", resolutionText: "1920 × 1080", isVirtualDisplay: false)
            )
        }
        try await firstAcquisition.waitForEntry()
        let previewID = try #require(actions.previewIDForDisplayID(display.displayID))
        let leaseID = DisplayRuntimeConsumerLeaseID(rawValue: previewID.rawValue)
        harness.controller.removePreviewSessions(displayID: display.displayID)
        harness.runtime.captureSessionDidTerminate(displayID: display.displayID)
        #expect(actions.previewIDForDisplayID(display.displayID) == previewID)
        if catalogUnavailable { harness.catalogService.store.displays = [] }
        let retry = Task { await actions.retryPreview(previewID) }
        if catalogUnavailable {
            #expect(await retry.value == .failed(failureCode: DisplayRuntimeCaptureIntentFailureCode.displayUnavailable))
        } else {
            #expect(await waitUntil {
                let state = harness.runtime.consumerLease(leaseID: leaseID)?.state
                return state == .attaching || state == .attached
            })
        }
        #expect(firstAcquisition.release())
        let firstOutcome = try await first.value
        guard case let .started(openedPreviewID) = firstOutcome else {
            Issue.record("The initial request must retain the window that owns the explicit retry.")
            return
        }
        #expect(openedPreviewID == previewID)
        if catalogUnavailable {
            #expect(harness.runtime.consumerLease(leaseID: leaseID)?.state == .failed)
            harness.catalogService.store.displays = [display]
            #expect(await actions.retryPreview(previewID) == .active)
        } else {
            #expect(await retry.value == .active)
        }
        #expect(harness.runtime.consumerLease(leaseID: leaseID)?.state == .attached)
        #expect(actions.previewSession(previewID) != nil)
        await actions.closePreview(previewID)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
    }

    @Test func failedLANLeaseAllowsExplicitStartAfterCatalogRecovery() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8429, width: 1920, height: 1080)
        let harness = lanWebViewHarness(display: display, capturePerformancePreferences: adapterTestPerformancePreferences())
        _ = try await harness.sharingAdapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
        let oldLease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)

        harness.catalogService.store.displays = []
        harness.catalogService.store.hasScreenCapturePermission = false
        await harness.runtime.handleRefreshOutcomeForConvergence(.init(
            settlementID: 1, result: .clearedSnapshot, catalog: harness.runtime.makeSnapshot().catalog
        ))
        #expect(harness.runtime.consumerLease(leaseID: oldLease.id)?.state == .failed)
        #expect(harness.sharingService.activeSharingDisplayIDs.isEmpty)

        harness.catalogService.store.displays = [display]
        harness.catalogService.store.hasScreenCapturePermission = true
        await harness.runtime.handleRefreshOutcomeForConvergence(.init(
            settlementID: 2, result: .reloadedSnapshot, catalog: harness.runtime.makeSnapshot().catalog
        ))
        let outcome = try await harness.sharingAdapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
        guard case .started = outcome else {
            Issue.record("An explicit sharing request must recover after the catalog returns.")
            return
        }
        #expect(harness.runtime.consumerLease(leaseID: oldLease.id) == nil)
        #expect(harness.runtime.currentConsumerLeaseSnapshot().filter { $0.state == .attached }.count == 1)
        #expect(harness.sharingService.activeSharingDisplayIDs == [display.displayID])
        await harness.sharingAdapter.stopLANWebViewSharing(displayID: display.displayID, runtime: harness.runtime)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(harness.sharingService.activeSharingDisplayIDs.isEmpty)
    }

    @Test func failedLANStartReleasesItsLeaseAndAllowsRetry() async throws {
        struct StartFailure: Error {}
        let display = SharedMockSCDisplay.make(displayID: 8425, width: 1920, height: 1080)
        let harness = lanWebViewHarness(display: display, capturePerformancePreferences: adapterTestPerformancePreferences())
        harness.sharingService.startSharingHandler = { _ in throw StartFailure() }

        do {
            _ = try await harness.sharingAdapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
            Issue.record("Expected the injected sharing failure.")
        } catch {}
        #expect(harness.runtime.currentConsumerLeaseSnapshot().isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)

        harness.sharingService.startSharingHandler = nil
        let retried = try await harness.sharingAdapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
        guard case .started = retried else {
            Issue.record("A normal sharing failure must allow the next attempt to succeed.")
            return
        }
        #expect(harness.sharingService.activeSharingDisplayIDs == [display.displayID])
        await harness.sharingAdapter.stopLANWebViewSharing(displayID: display.displayID, runtime: harness.runtime)
        #expect(harness.sharingService.activeSharingDisplayIDs.isEmpty)
    }

    @Test func staleLANFailurePreservesReplacementSharingLease() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8424, width: 1920, height: 1080)
        let harness = lanWebViewHarness(display: display, capturePerformancePreferences: adapterTestPerformancePreferences())
        let firstStart = TestEventGate("firstStart")
        defer { firstStart.cancel() }
        harness.sharingService.startSharingHandler = { _ in
            if harness.sharingService.startSharingCallCount == 1 {
                try await firstStart.pauseIgnoringCancellation()
                return .invalidated
            }
            harness.sharingService.activeSharingDisplayIDs.insert(display.displayID)
            harness.sharingService.hasAnyActiveSharing = true
            return .started(())
        }
        let first = Task {
            try await harness.sharingAdapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
        }
        try await firstStart.waitForEntry()
        let oldLease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)
        harness.captureAdapter.captureSessionDidTerminate(displayID: display.displayID)
        harness.runtime.captureSessionDidTerminate(displayID: display.displayID)
        let replacement = Task {
            try await harness.sharingAdapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
        }
        #expect(await waitUntil { harness.runtime.currentConsumerLeaseSnapshot().contains { $0.id != oldLease.id } })
        let newLease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first { $0.id != oldLease.id })
        #expect(newLease.state == .attaching)
        #expect(harness.runtime.consumerLease(leaseID: oldLease.id) == nil)

        #expect(firstStart.release())
        if case .started = try await first.value {
            Issue.record("The terminated request must be invalidated.")
        }
        if case .failure(let error) = await replacement.result {
            Issue.record("The replacement request must succeed: \(error)")
        }

        #expect(harness.runtime.consumerLease(leaseID: newLease.id)?.state == .attached)
        #expect(harness.sharingService.activeSharingDisplayIDs == [display.displayID])
        await harness.sharingAdapter.stopLANWebViewSharing(displayID: display.displayID, runtime: harness.runtime)
        #expect(harness.runtime.consumerLease(leaseID: newLease.id) == nil)
        #expect(harness.sharingService.activeSharingDisplayIDs.isEmpty)
    }

    @Test(arguments: [false, true])
    func virtualDisplayPixelBoundsRemainConsistentInRuntimeDiagnostics(reverseModes: Bool) async throws {
        let scenarios: [([VirtualDisplayConfig.ModeConfig], UInt32, UInt32)] = [
            ([.init(width: 5120, height: 2880, refreshRate: 60, enableHiDPI: false),
              .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)], 5120, 2880),
            ([.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false),
              .init(width: 1080, height: 1920, refreshRate: 60, enableHiDPI: false)], 1920, 1920),
            ([.init(width: 3000, height: 1000, refreshRate: 60, enableHiDPI: false),
              .init(width: 1000, height: 2000, refreshRate: 60, enableHiDPI: true)], 3000, 4000),
            ([.init(width: 4096, height: 4096, refreshRate: 60, enableHiDPI: true)], 8192, 8192)
        ]
        for (modes, width, height) in scenarios {
            let config = VirtualDisplayConfig(
                displayName: "Diagnostic Bounds", serialNum: 9401, physicalWidth: 600, physicalHeight: 340,
                modes: reverseModes ? Array(modes.reversed()) : modes
            )
            let facade = MockVirtualDisplayFacade()
            facade.currentDisplayConfigs = [config]
            let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
            let runtime = DisplayRuntime(
                virtualDisplayProvider: adapter,
                virtualDisplayCommander: adapter,
                topologyWaitPolicy: .init(maximumSampleCount: 1, sampleIntervalNanoseconds: 0)
            )
            var edited = config
            edited.displayName = "Renamed Diagnostic Bounds"
            let handle = try await runtime.saveVirtualDisplayConfigAndRebuild(
                request: .init(
                    editedConfig: DisplayRuntimeVirtualDisplayConfigEditDTO(adapterConfig: edited),
                    expectedConfigFingerprint: config.editRebuildFingerprint,
                    source: .editSaveAndRebuild
                ),
                source: .editSaveAndRebuild
            )
            let saveGate = try await handle.waitForSaveGate()
            _ = try await handle.waitForTerminalResult()
            // Exercise the same provider and JSON representation exported in support bundles.
            let data = try ObservabilityCodec.encode(DisplayRuntimeSnapshotProvider(runtime: runtime).makeSnapshot())
            let snapshot = try ObservabilityCodec.decode(DisplayRuntimeSnapshot.self, from: data)
            let surface = try #require(snapshot.surfaces.first?.managedVirtualDisplay)
            let trace = try #require(snapshot.transactions.recentTransactions.first)
            let oldEvidence = try #require(trace.oldConfigEvidence)
            let editedEvidence = try #require(trace.editedConfigEvidence)
            let savedEvidence = try #require(trace.savedConfigEvidence)
            let snapshotEvidence = DisplayRuntimeVirtualDisplayConfigEvidence(
                snapshotConfig: try #require(snapshot.virtualDisplay.configs.first)
            )

            #expect(config.maxPixelDimensions.width == width)
            #expect(config.maxPixelDimensions.height == height)
            #expect(surface.maximumPixelWidth == Int(width))
            #expect(surface.maximumPixelHeight == Int(height))
            #expect(oldEvidence == editedEvidence)
            #expect(snapshotEvidence == savedEvidence)
            #expect(savedEvidence == saveGate.savedConfigEvidence)
            #expect(savedEvidence.maximumPixelWidth == width)
            #expect(savedEvidence.maximumPixelHeight == height)
            #expect(facade.updateConfigCallCount == 1)
            #expect(facade.rebuildVirtualDisplayCallCount == 1)
        }
    }

    @Test func physicalCatalogIsAvailableBeforeCaptureRefreshAndWhenPermissionIsDenied() async throws {
        struct PhysicalCatalog: PhysicalDisplayCatalogProviding {
            let connectionID = UUID()
            func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
                [.init(displayID: 300, displayName: "Desk", vendorNumber: 1, modelNumber: 2, serialNumber: 3,
                       isBuiltIn: false, isMain: true, hardwareFormFactor: .externalMonitor, clarityKind: .nativeRetina,
                       logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 3840, pixelHeight: 2160,
                       backingScaleFactor: 2, refreshRateMilliHertz: 60_000, physicalDiagonalInches: 27,
                       mirrorsDisplayID: nil, stableFingerprint: "1-2-serial-3", connectionID: connectionID)]
            }
        }

        let service = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: false, requestResult: false),
            loadShareableDisplays: {
                Issue.record("Physical discovery invoked the shareable display loader")
                return []
            },
            physicalDisplayProvider: PhysicalCatalog()
        )
        let adapter = DisplayRuntimeCatalogAdapter(service: service)
        let initial = adapter.makeCatalogSnapshot()
        #expect(initial.lastPreflightPermission == nil)
        #expect(initial.lastRequestPermission == nil)
        #expect(initial.loadedDisplays.isEmpty)
        let topology = try #require(initial.topologySignature.first)
        #expect(topology.displayID == 300)
        #expect(topology.displayName == "Desk")
        #expect(topology.hardwareFormFactor == .externalMonitor)
        #expect(topology.clarityKind == .nativeRetina)
        #expect(topology.logicalWidth == 1920 && topology.logicalHeight == 1080)
        #expect(topology.physicalDiagonalInches == 27)
        #expect(topology.stableFingerprint == "1-2-serial-3")

        let denied = await adapter.submitRefresh(intent: .permissionChanged)
        #expect(denied.catalog.topologySignature == initial.topologySignature)
        #expect(denied.catalog.loadedDisplays.isEmpty)
        #expect(denied.catalog.lastRequestPermission == nil)
    }

    @Test func catalogAdapterReturnsOnlyCurrentVisibleDisplayDTOsInRefreshSettlement() async {
        let hiddenDisplay = SharedMockSCDisplay.make(displayID: 8101, width: 1920, height: 1080)
        let visibleDisplay = SharedMockSCDisplay.make(displayID: 8102, width: 2560, height: 1440)
        let service = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: { [hiddenDisplay, visibleDisplay] },
            activeDisplayIDsProvider: { [visibleDisplay.displayID] }
        )
        let sut = DisplayRuntimeCatalogAdapter(service: service)

        let outcome = await sut.submitRefresh(intent: .userForcedRefresh)

        #expect(outcome.catalog.loadedDisplays == [
            .init(displayID: visibleDisplay.displayID, pixelWidth: 2560, pixelHeight: 1440)
        ])
    }

    @Test func captureIntentAdapterUnavailableFailsExplicitly() async {
        var controller: CaptureController? = CaptureController(
            capturePreviewService: MockCapturePreviewService()
        )
        let sut = DisplayRuntimeCaptureAdapter(controller: controller!)
        controller = nil

        let result = await sut.applyPreviewCaptureIntent(
            DisplayRuntimeCaptureIntent(
                surfaceIdentity: .physicalDisplay(displayID: 8401),
                surfaceEpoch: .initial,
                resolvedDisplayID: 8401,
                aggregateDemand: nil,
                kind: .capture,
                reason: .attach,
                revision: .init(rawValue: 1)
            )
        )

        #expect(result.outcome == .failed)
        #expect(result.revision.rawValue == 1)
        #expect(result.failureCode == DisplayRuntimeCaptureIntentFailureCode.adapterUnavailable)
    }

    @Test func previewStartAndStopResolveManagedVirtualDisplaySurface() async throws {
        let configID = UUID(uuidString: "13131313-1313-1313-1313-131313131313")!
        let display = SharedMockSCDisplay.make(displayID: 8416, width: 3008, height: 1692)
        let harness = previewHarness(
            display: display,
            virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
                configID: configID,
                displayID: display.displayID
            )
        )
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller,
            displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences(mode: .powerEfficient)
        )

        let outcome = try await actions.startPreview(
            display,
            CapturePreviewDisplayMetadata(
                displayName: "Preview Adapter",
                resolutionText: "3008 x 1692",
                isVirtualDisplay: true
            )
        )

        guard case .started(let previewID) = outcome else {
            Issue.record("Expected managed virtual preview start to succeed.")
            return
        }
        let surfaceIdentity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let attachedLease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)
        let captureIntent = try #require(harness.runtime.currentEffectiveCaptureIntentSnapshot().first)
        #expect(harness.capturePreviewService.addCallCount == 1)
        #expect(actions.previewSession(previewID)?.displayID == display.displayID)
        #expect(attachedLease.surfaceIdentity == surfaceIdentity)
        #expect(attachedLease.resolvedDisplayID == display.displayID)
        #expect(attachedLease.demand.powerProfile == .powerEfficient)
        #expect(captureIntent.intent.surfaceIdentity == surfaceIdentity)
        #expect(captureIntent.intent.resolvedDisplayID == display.displayID)
        #expect(captureIntent.lastApplyResult?.outcome == .applied)

        await actions.closePreview(previewID)

        let drainIntent = try #require(harness.runtime.currentEffectiveCaptureIntentSnapshot().first)
        #expect(harness.runtime.currentConsumerLeaseSnapshot().isEmpty)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(drainIntent.intent.surfaceIdentity == surfaceIdentity)
        #expect(drainIntent.intent.kind == .drain)
        #expect(drainIntent.lastApplyResult?.outcome == .applied)
        #expect(harness.capturePreviewService.removeByDisplayCallCount == 1)
        #expect(harness.controller.screenPreviewSessions.isEmpty)
    }

    @Test func previewIDSurvivesCaptureSessionReplacementAndResolvesNewDisplay() async throws {
        let configID = UUID(uuidString: "14141414-1414-1414-1414-141414141415")!
        let firstDisplay = SharedMockSCDisplay.make(displayID: 8417, width: 1920, height: 1080)
        let replacementDisplay = SharedMockSCDisplay.make(displayID: 8418, width: 2560, height: 1440)
        let harness = previewHarness(
            display: firstDisplay,
            activeDisplayIDs: [firstDisplay.displayID, replacementDisplay.displayID],
            virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
                configID: configID,
                displayID: firstDisplay.displayID
            )
        )
        let actions = CaptureUIComposition.previewActions(
            capture: harness.controller,
            displayRuntime: harness.runtime,
            capturePerformancePreferences: adapterTestPerformancePreferences()
        )
        let outcome = try await actions.startPreview(
            firstDisplay,
            CapturePreviewDisplayMetadata(
                displayName: "Stable Preview",
                resolutionText: "1920 × 1080",
                isVirtualDisplay: true
            )
        )
        guard case let .started(previewID) = outcome else {
            Issue.record("Expected preview to start")
            return
        }
        let firstSessionID = try #require(actions.previewSession(previewID)?.id)
        let virtualDisplayProvider = try #require(harness.virtualDisplayProvider)

        virtualDisplayProvider.setSnapshot(
            managedVirtualDisplaySnapshot(configID: configID, displayID: replacementDisplay.displayID)
        )
        harness.catalogService.store.displays = [replacementDisplay]
        harness.controller.removePreviewSessions(displayID: firstDisplay.displayID)
        _ = harness.runtime.advanceSurfaceEpoch(
            surfaceIdentity: .managedVirtualDisplay(configID: configID)
        )

        let restoredState = await actions.retryPreview(previewID)
        let replacementSession = try #require(actions.previewSession(previewID))

        #expect(restoredState == .active)
        #expect(replacementSession.id != firstSessionID)
        #expect(replacementSession.displayID == replacementDisplay.displayID)
        #expect(actions.previewIDForDisplayID(replacementDisplay.displayID) == previewID)
        #expect(harness.runtime.consumerLease(
            leaseID: .init(rawValue: previewID.rawValue)
        )?.resolvedDisplayID == replacementDisplay.displayID)
    }

    @Test func lanWebViewStartAttachesRuntimeLeaseAndStartsSharingThroughIntent() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8421, width: 3840, height: 2160)
        let capturePerformancePreferences = adapterTestPerformancePreferences(mode: .powerEfficient)
        let harness = lanWebViewHarness(
            display: display,
            capturePerformancePreferences: capturePerformancePreferences
        )
        let outcome = try await harness.sharingAdapter.beginLANWebViewSharing(
            display: display,
            runtime: harness.runtime
        )

        guard case .started = outcome else {
            Issue.record("Expected LAN Web View sharing start to succeed.")
            return
        }
        let lease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)
        let effectiveIntent = try #require(harness.runtime.currentEffectiveCaptureIntentSnapshot().first)
        #expect(harness.sharingService.startSharingCallCount == 1)
        #expect(harness.sharingService.startedSharingDisplayIDs == [display.displayID])
        #expect(lease.kind == .lanWebView)
        #expect(lease.state == .attached)
        #expect(lease.demand.sourcePixelSize == .init(width: 3840, height: 2160))
        #expect(lease.demand.activeViewerCount == 0)
        #expect(lease.demand.powerProfile == .powerEfficient)
        #expect(effectiveIntent.intent.kind == .capture)
        #expect(effectiveIntent.intent.reason == .attach)
        #expect(effectiveIntent.intent.aggregateDemand?.consumerKinds == [.lanWebView])
        #expect(effectiveIntent.lastApplyResult?.outcome == .applied)
    }

    @Test func lanWebViewStartResolvesManagedVirtualDisplaySurface() async throws {
        let configID = UUID(uuidString: "15151515-1515-1515-1515-151515151515")!
        let display = SharedMockSCDisplay.make(displayID: 8422, width: 2560, height: 1440)
        let capturePerformancePreferences = adapterTestPerformancePreferences()
        let harness = lanWebViewHarness(
            display: display,
            capturePerformancePreferences: capturePerformancePreferences,
            virtualDisplaySnapshot: managedVirtualDisplaySnapshot(
                configID: configID,
                displayID: display.displayID
            )
        )
        let outcome = try await harness.sharingAdapter.beginLANWebViewSharing(
            display: display,
            runtime: harness.runtime
        )

        guard case .started = outcome else {
            Issue.record("Expected managed virtual LAN Web View sharing start to succeed.")
            return
        }
        let surfaceIdentity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let lease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)
        let effectiveIntent = try #require(harness.runtime.currentEffectiveCaptureIntentSnapshot().first)
        #expect(lease.surfaceIdentity == surfaceIdentity)
        #expect(lease.resolvedDisplayID == display.displayID)
        #expect(effectiveIntent.intent.surfaceIdentity == surfaceIdentity)
        #expect(effectiveIntent.intent.resolvedDisplayID == display.displayID)
        #expect(effectiveIntent.lastApplyResult?.outcome == .applied)
    }

    @Test func stopAllLANWebViewSharingReleasesRestartingLease() async throws {
        let display = SharedMockSCDisplay.make(displayID: 8423, width: 1920, height: 1080)
        let capturePerformancePreferences = adapterTestPerformancePreferences()
        let harness = lanWebViewHarness(
            display: display,
            capturePerformancePreferences: capturePerformancePreferences
        )
        let adapter = DisplayRuntimeSharingAdapter(
            controller: harness.sharingController,
            capturePerformancePreferences: capturePerformancePreferences
        )
        _ = try await adapter.beginLANWebViewSharing(display: display, runtime: harness.runtime)
        let lease = try #require(harness.runtime.currentConsumerLeaseSnapshot().first)
        _ = harness.runtime.advanceSurfaceEpoch(surfaceIdentity: lease.surfaceIdentity)

        await adapter.stopAllLANWebViewSharing(runtime: harness.runtime)

        #expect(harness.runtime.consumerLease(leaseID: lease.id) == nil)
        #expect(harness.runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(harness.sharingService.activeSharingDisplayIDs.isEmpty)
    }

    @Test func virtualDisplayAdapterSnapshotMapsConfigAndManagedDisplayDTOFields() throws {
        let config = VirtualDisplayConfig(
            displayName: "Snapshot Mapping",
            serialNum: 9300,
            physicalWidth: 610,
            physicalHeight: 350,
            modes: [
                .init(width: 2560, height: 1440, refreshRate: 75, enableHiDPI: true),
                .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)
            ],
            restoreOnLogin: true
        )
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [config]
        facade.currentRunningConfigIds = [config.id]
        facade.runtimeDisplayIDByConfigId[config.id] = 8300
        facade.generations[config.id] = 7
        var active = config
        active.modes = [.init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)]
        facade.activeConfigs[config.id] = active
        facade.currentModes[config.id] = active.modes[0]
        let sut = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)

        let snapshot = sut.makeVirtualDisplaySnapshot()
        let dto = try #require(snapshot.configs.first)

        #expect(snapshot.runningConfigIDs == [config.id])
        #expect(snapshot.managedDisplays == [
            DisplayRuntimeManagedVirtualDisplay(
                configID: config.id,
                serialNumber: 9300,
                displayID: 8300,
                isLiveRuntime: true,
                generation: 7,
                activeModes: [.init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)],
                currentMode: .init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)
            )
        ])
        #expect(dto.id == config.id)
        #expect(dto.serialNumber == 9300)
        #expect(dto.restoreOnLogin)
        #expect(dto.physicalWidthMillimeters == 610)
        #expect(dto.physicalHeightMillimeters == 350)
        #expect(dto.modes == [
            .init(width: 2560, height: 1440, refreshRate: 75, enableHiDPI: true),
            .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)
        ])
    }

    @Test(arguments: [false, true])
    func failedApplyRestoresRunningModeSeparatelyFromSavedVersion(failPersistenceRollback: Bool) async throws {
        let active = VirtualDisplayConfig(
            displayName: "Portable", serialNum: 77, physicalWidth: 310, physicalHeight: 174,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true),
                    .init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)]
        )
        var saved = active
        saved.modes = [.init(width: 1280, height: 720, refreshRate: 60, enableHiDPI: true)]
        var edited = saved
        edited.displayName = "New name"
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [saved]
        facade.currentRunningConfigIds = [active.id]
        facade.runtimeDisplayIDByConfigId[active.id] = 10_077
        facade.generations[active.id] = 2
        facade.activeConfigs[active.id] = active
        facade.currentModes[active.id] = active.modes[1]
        facade.rebuildVirtualDisplayError = CocoaError(.fileReadUnknown)
        if failPersistenceRollback { facade.updateConfigErrorByCall[2] = CocoaError(.fileWriteNoPermission) }
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let runtime = DisplayRuntime(
            virtualDisplayProvider: adapter, virtualDisplayCommander: adapter,
            topologyWaitPolicy: .init(maximumSampleCount: 1, sampleIntervalNanoseconds: 0)
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(
                editedConfig: .init(adapterConfig: edited), expectedConfigFingerprint: saved.editRebuildFingerprint,
                source: .editSaveAndRebuild
            ), source: .editSaveAndRebuild
        )
        let save = try await operation.waitForSaveGate()
        let result = try await operation.waitForTerminalResult()
        #expect(save.persistenceOutcome == .saved)
        #expect(result.status == (failPersistenceRollback ? .recoveryFailed : .failed))
        if failPersistenceRollback {
            #expect(throws: VirtualDisplayInterruption.recoveryFailed) {
                try AppBootstrap.requireSuccessfulRuntimeResult(
                    status: result.status, commandSucceeded: result.virtualDisplayCommandSucceeded, operation: .editAndRebuild
                )
            }
        } else {
            #expect(throws: DisplayRuntimeExecutorError.self) {
                try AppBootstrap.requireSuccessfulRuntimeResult(
                    status: result.status, commandSucceeded: result.virtualDisplayCommandSucceeded, operation: .editAndRebuild
                )
            }
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.status == result.status)
        #expect(trace.failure?.reason == "virtual_display_command_failed")
        #expect(trace.compensation.persistenceOutcome == (failPersistenceRollback ? .rollbackFailed : .rolledBack))
        #expect(trace.compensation.virtualDisplayCommandOutcome == .succeeded)
        #expect(facade.currentDisplayConfigs == [failPersistenceRollback ? edited : saved])
        #expect(facade.restoredRuntimeConfigIDs == [active.id])
        #expect(facade.activeConfigs[active.id] == active)
        #expect(facade.currentModes[active.id] == active.modes[1])
    }

    @Test func startupRestoreAdapterMapsLowerFailureEvidence() async throws {
        let configID = UUID(uuidString: "14141414-1414-1414-1414-141414141414")!
        let transactionID = DisplayRuntimeTransactionID()
        let facade = MockVirtualDisplayFacade()
        facade.startupRestoreCommandResultsByConfigID[configID] = VirtualDisplayStartupRestoreCommandResult(
            transactionID: transactionID.rawValue,
            configID: configID,
            preDisplayID: nil,
            postDisplayID: nil,
            restoreOutcome: .failed,
            didProduceVerifiableSideEffect: false,
            failureReason: "startup_restore_lower_command_failed",
            underlyingDomain: "CGVirtualDisplay",
            underlyingCode: -7
        )
        let sut = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)

        let result = try await sut.restoreVirtualDisplayForStartup(
            request: DisplayRuntimeStartupRestoreCommandRequest(
                transactionID: transactionID,
                runID: .init(),
                configID: configID,
                configEvidence: DisplayRuntimeVirtualDisplayConfigEvidence(
                    id: configID,
                    serialNumber: 14,
                    restoreOnLogin: true,
                    physicalWidthMillimeters: 300,
                    physicalHeightMillimeters: 200,
                    modeCount: 1,
                    maximumPixelWidth: 1920,
                    maximumPixelHeight: 1080
                )
            )
        )

        #expect(result.failureReason == "startup_restore_lower_command_failed")
        #expect(result.underlyingDomain == "CGVirtualDisplay")
        #expect(result.underlyingCode == -7)
    }
}

private final class AdapterTestPortPreferences: SharingPortPreferencesProtocol {
    var preferredPort: UInt16 = 8081

    func savePreferredPort(_ port: UInt16) {
        preferredPort = port
    }
}

@MainActor
private func previewHarness(
    display: SCDisplay,
    activeDisplayIDs: Set<CGDirectDisplayID>? = nil,
    virtualDisplaySnapshot: DisplayRuntimeVirtualDisplaySnapshot? = nil,
    beforeAcquirePreview: @escaping @MainActor () async throws -> Void = {}
) -> (
    catalogService: ScreenCaptureCatalogService,
    capturePreviewService: MockCapturePreviewService,
    controller: CaptureController,
    runtime: DisplayRuntime,
    virtualDisplayProvider: AdapterTestVirtualDisplayProvider?
) {
    let activeDisplayIDs = activeDisplayIDs ?? [display.displayID]
    let catalogService = ScreenCaptureCatalogService(
        permissionProvider: FailingScreenCapturePermissionProvider(),
        loadShareableDisplays: {
            Issue.record("Preview wiring tests must not load real shareable displays.")
            return [display]
        },
        activeDisplayIDsProvider: { activeDisplayIDs }
    )
    catalogService.store.hasScreenCapturePermission = true
    catalogService.store.lastPreflightPermission = true
    catalogService.store.displays = [display]
    catalogService.store.lastLoadedActiveDisplayTopologySignature =
        catalogService.currentActiveDisplayTopologySignature()

    let capturePreviewService = MockCapturePreviewService()
    let lifecycleService = CapturePreviewLifecycleService(
        capturePreviewService: capturePreviewService,
        acquirePreview: { captureDisplay, _ in
            try await beforeAcquirePreview()
            return .started(
                DisplayPreviewSubscription(
                    displayID: captureDisplay.displayID,
                    resolutionText: "\(captureDisplay.width) × \(captureDisplay.height)",
                    session: TestAppDisplayCaptureSession(),
                    cancelClosure: {}
                )
            )
        }
    )
    let controller = CaptureController(
        capturePreviewService: capturePreviewService,
        capturePreviewLifecycleService: lifecycleService,
        catalogService: catalogService
    )
    let adapter = DisplayRuntimeCaptureAdapter(controller: controller)
    let virtualDisplayProvider = virtualDisplaySnapshot.map(AdapterTestVirtualDisplayProvider.init)
    let runtime = DisplayRuntime(
        catalogProvider: DisplayRuntimeCatalogAdapter(service: catalogService),
        captureProvider: adapter,
        virtualDisplayProvider: virtualDisplayProvider,
        captureIntentCommander: adapter
    )
    return (
        catalogService: catalogService,
        capturePreviewService: capturePreviewService,
        controller: controller,
        runtime: runtime,
        virtualDisplayProvider: virtualDisplayProvider
    )
}

private final class AdapterTestVirtualDisplayProvider: DisplayRuntimeVirtualDisplayProviding {
    private var snapshot: DisplayRuntimeVirtualDisplaySnapshot

    init(snapshot: DisplayRuntimeVirtualDisplaySnapshot) {
        self.snapshot = snapshot
    }

    func makeVirtualDisplaySnapshot() -> DisplayRuntimeVirtualDisplaySnapshot {
        snapshot
    }

    func setSnapshot(_ snapshot: DisplayRuntimeVirtualDisplaySnapshot) {
        self.snapshot = snapshot
    }
}

@MainActor
private func lanWebViewHarness(
    display: SCDisplay,
    capturePerformancePreferences: CapturePerformancePreferences,
    virtualDisplaySnapshot: DisplayRuntimeVirtualDisplaySnapshot? = nil
) -> (
    catalogService: ScreenCaptureCatalogService,
    sharingService: MockSharingService,
    sharingController: SharingController,
    sharingAdapter: DisplayRuntimeSharingAdapter,
    captureController: CaptureController,
    captureAdapter: DisplayRuntimeCaptureAdapter,
    runtime: DisplayRuntime
) {
    let catalogService = ScreenCaptureCatalogService(
        permissionProvider: FailingScreenCapturePermissionProvider(),
        loadShareableDisplays: {
            Issue.record("LAN Web View runtime tests must not load real shareable displays.")
            return [display]
        },
        activeDisplayIDsProvider: { [display.displayID] }
    )
    catalogService.store.hasScreenCapturePermission = true
    catalogService.store.lastPreflightPermission = true
    catalogService.store.displays = [display]
    catalogService.store.lastLoadedActiveDisplayTopologySignature =
        catalogService.currentActiveDisplayTopologySignature()

    let target = ShareTarget.id(9400 + UInt32(display.displayID % 100))
    let sharingService = MockSharingService()
    sharingService.isWebServiceRunning = true
    sharingService.webServiceLifecycleState = .running(
        WebServiceBinding(requestedPort: 8081, boundPort: 8081)
    )
    if case .id(let shareID) = target {
        sharingService.shareIDByDisplayID[display.displayID] = shareID
    }
    sharingService.shareTargetByDisplayID[display.displayID] = target

    let sharingController = SharingController(
        sharingService: sharingService,
        portPreferences: AdapterTestPortPreferences(),
        catalogService: catalogService
    )
    let captureController = CaptureController(
        capturePreviewService: MockCapturePreviewService(),
        catalogService: catalogService
    )
    let sharingAdapter = DisplayRuntimeSharingAdapter(
        controller: sharingController,
        capturePerformancePreferences: capturePerformancePreferences
    )
    let captureAdapter = DisplayRuntimeCaptureAdapter(
        controller: captureController,
        sharingController: sharingController
    )
    let runtime = DisplayRuntime(
        catalogProvider: DisplayRuntimeCatalogAdapter(service: catalogService),
        captureProvider: captureAdapter,
        sharingProvider: sharingAdapter,
        virtualDisplayProvider: virtualDisplaySnapshot.map(AdapterTestVirtualDisplayProvider.init),
        sharingCommander: sharingAdapter,
        captureIntentCommander: captureAdapter
    )
    sharingAdapter.configureLANWebViewDemandSync(runtime: runtime)
    return (
        catalogService: catalogService,
        sharingService: sharingService,
        sharingController: sharingController,
        sharingAdapter: sharingAdapter,
        captureController: captureController,
        captureAdapter: captureAdapter,
        runtime: runtime
    )
}

@MainActor
private func adapterTestPerformancePreferences(
    mode: CapturePerformanceMode = .automatic
) -> CapturePerformancePreferences {
    let suiteName = "DisplayRuntimeAdapterTests.performance.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    defaults.set(mode.rawValue, forKey: CapturePerformancePreferenceKeys.mode)
    return CapturePerformancePreferences(defaults: defaults)
}

private func managedVirtualDisplaySnapshot(
    configID: UUID,
    displayID: DisplayRuntimeDisplayID
) -> DisplayRuntimeVirtualDisplaySnapshot {
    .init(
        runningConfigIDs: [configID],
        configStoreHasLoadFailure: false,
        configStoreHasDiagnostics: false,
        managedDisplays: [
            .init(configID: configID, serialNumber: 9416, displayID: displayID, isLiveRuntime: true)
        ],
        configs: [
            .init(
                id: configID,
                serialNumber: 9416,
                restoreOnLogin: true,
                physicalWidthMillimeters: 600,
                physicalHeightMillimeters: 340,
                modes: [.init(width: 1504, height: 846, refreshRate: 60, enableHiDPI: true)],
                maximumPixelWidth: 3008,
                maximumPixelHeight: 1692
            )
        ],
        restoreFailureConfigIDs: []
    )
}

private struct FailingScreenCapturePermissionProvider: ScreenCapturePermissionProvider {
    nonisolated func preflight() -> Bool {
        Issue.record("Adapter tests must not preflight screen capture permission.")
        return false
    }

    nonisolated func request() -> Bool {
        Issue.record("Adapter tests must not request screen capture permission.")
        return false
    }
}

@MainActor
private final class InterleavedSaveRecorder: DisplayRuntimeObservabilityRecording {
    let save: () throws -> Void

    init(save: @escaping () throws -> Void) {
        self.save = save
    }

    func record(_ event: DisplayRuntimeObservabilityEvent) async {
        guard event.metadata[DisplayRuntimeTransactionObservability.phaseMetadataKey]
                == DisplayRuntimeTransactionPhase.executingVirtualDisplayCommand.rawValue else { return }
        do { try save() } catch { Issue.record(error) }
    }

    func refreshSnapshot(reason: DisplayRuntimeObservabilityRefreshReason) async {}
}
