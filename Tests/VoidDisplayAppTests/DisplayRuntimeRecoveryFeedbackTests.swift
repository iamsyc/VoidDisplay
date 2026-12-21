import Foundation
import Testing
import VoidDisplayTestingSupport
@testable import VoidDisplayApp
@testable import VoidDisplayRuntime
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
struct DisplayRuntimeRecoveryFeedbackTests {
    @Test(arguments: [false, true])
    func executorWaitsForHostReleaseAndReportsFailureAfterTrackingWasCleared(deleting: Bool) async throws {
        let target = RemoteDisplaySample.r14B
        let facade = RemoteDisplaySample.makeFacade(online: [target: 72])
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let desktop = RecoveryDesktop(failRestore: false)
        let runtime = DisplayRuntime(
            catalogProvider: desktop, virtualDisplayProvider: adapter,
            captureIntentCommander: desktop, virtualDisplayCommander: adapter
        )
        let executors = AppBootstrap.makeVirtualDisplayRuntimeExecutors(runtime: runtime)
        let release = TestEventGate("runtime release")
        defer { release.cancel() }
        var releaseRequests: [UUID] = []
        facade.onRuntimeRelease = { id in
            releaseRequests.append(id)
            try await release.pause()
            let snapshot = runtime.makeSnapshot()
            #expect(snapshot.transactions.activeTransactions.first?.targetConfigID == id)
            #expect(snapshot.transactions.recentTransactions.isEmpty)
            #expect(snapshot.virtualDisplay.managedDisplays.isEmpty)
            if deleting {
                throw VirtualDisplayDeleteCommandFailure(
                    reason: "runtime_release_failed",
                    result: .init(
                        configID: id, targetWasRunning: true, preDisplayID: 72, postDisplayID: nil,
                        persistenceOutcome: .saved, virtualDisplayCommandOutcome: .failed,
                        runtimeTrackingClearOutcome: .cleared
                    ),
                    underlyingError: VirtualDisplayOperationError.teardownTimedOut
                )
            }
            throw VirtualDisplayOperationError.teardownTimedOut
        }
        defer { facade.onRuntimeRelease = nil }
        let request = Task {
            try await release.observing {
                if deleting { try await executors.delete(target.id) }
                else { try await executors.setRunning(target.id, false, .studio) }
            }
        }
        try await release.waitForEntry()
        #expect(runtime.makeSnapshot().transactions.recentTransactions.isEmpty)
        #expect(release.release())
        await #expect(throws: DisplayRuntimeExecutorError.self) { try await request.value }
        let snapshot = runtime.makeSnapshot()
        #expect(releaseRequests == [target.id])
        #expect(snapshot.transactions.activeTransactions.isEmpty)
        let trace = try #require(snapshot.transactions.recentTransactions.first)
        #expect(trace.status == .failed)
        #expect(trace.failure?.reason == (deleting ? "runtime_release_failed" : "virtual_display_command_failed"))
        #expect(trace.persistenceOutcome == (deleting ? .saved : .notAttempted))
        #expect(trace.virtualDisplayCommandOutcome == .failed)
        #expect(trace.runtimeTrackingClearOutcome == (deleting ? .cleared : .notAttempted))
        #expect(!snapshot.virtualDisplay.runningConfigIDs.contains(target.id))
        #expect(snapshot.virtualDisplay.configs.contains { $0.id == target.id } == !deleting)
    }

    @Test(arguments: [false, true], [false, true])
    func executorDistinguishesTheCommandErrorFromAnUnrestoredPreview(
        deleting: Bool, failRestore: Bool
    ) async throws {
        let config = VirtualDisplayConfig(
            displayName: "Desk", serialNum: 99, physicalWidth: 304, physicalHeight: 171,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)]
        )
        let facade = MockVirtualDisplayFacade()
        facade.currentDisplayConfigs = [config]
        facade.currentRunningConfigIds = [config.id]
        facade.runtimeDisplayIDByConfigId[config.id] = 72
        facade.generations[config.id] = 3
        facade.activeConfigs[config.id] = config
        facade.disableRuntimeDisplayByConfigError = CocoaError(.fileWriteNoPermission)
        facade.destroyDisplayError = CocoaError(.fileWriteNoPermission)
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let desktop = RecoveryDesktop(failRestore: failRestore)
        let runtime = DisplayRuntime(
            catalogProvider: desktop, virtualDisplayProvider: adapter,
            captureIntentCommander: desktop, virtualDisplayCommander: adapter
        )
        let executors = AppBootstrap.makeVirtualDisplayRuntimeExecutors(runtime: runtime)
        let attached = await runtime.attachPreviewConsumer(
            surfaceIdentity: .managedVirtualDisplay(configID: config.id),
            owner: .init(source: .localUI),
            demand: .init(preferredFramesPerSecond: 30, capturesCursor: false, powerProfile: .automatic,
                          latencyPreference: .realtime)
        )
        guard case let .attached(lease, initial) = attached else {
            Issue.record("Unable to attach the preview before the operation.")
            return
        }
        #expect(initial.outcome == .applied)
        func perform() async throws {
            if deleting { try await executors.delete(config.id) }
            else { try await executors.setRunning(config.id, false, .studio) }
        }
        if failRestore {
            await #expect(throws: VirtualDisplayInterruption.recoveryFailed) { try await perform() }
        } else {
            await #expect(throws: DisplayRuntimeExecutorError.self) { try await perform() }
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.status == (failRestore ? .recoveryFailed : .failed))
        #expect(trace.compensation.status == (failRestore ? .degraded : .completed))
        #expect(trace.restoreResults.first?.status == (failRestore ? .failed : .restored))
        #expect(trace.failure?.reason == (deleting ? "config_delete_failed" : "virtual_display_command_failed"))
        #expect(trace.persistenceOutcome == (deleting ? .failed : .notAttempted))
        #expect(trace.virtualDisplayCommandOutcome == .failed)
        #expect(trace.runtimeTrackingClearOutcome == .notAttempted)
        #expect(runtime.consumerLease(leaseID: lease.id)?.state == (failRestore ? .failed : .attached))
        #expect(facade.currentRunningConfigIds == [config.id])
        #expect(facade.currentDisplayConfigs == [config])
    }
}

@MainActor
private struct RecoveryDesktop: DisplayRuntimeCatalogProviding, DisplayRuntimeCaptureIntentCommanding {
    let failRestore: Bool
    let connection = UUID()

    func makeCatalogSnapshot() -> DisplayRuntimeCatalogSnapshot {
        .init(
            hasScreenCapturePermission: true, lastPreflightPermission: true, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil,
            loadedDisplays: [.init(displayID: 72, pixelWidth: 3840, pixelHeight: 2160)],
            topologySignature: [
                .init(displayID: 72, isMain: false, pixelWidth: 3840, pixelHeight: 2160,
                      refreshRateMilliHertz: 60_000, mirrorsDisplayID: nil, hardwareFormFactor: .virtualCanvas),
                .init(displayID: 73, isMain: true, pixelWidth: 1920, pixelHeight: 1080,
                      refreshRateMilliHertz: 60_000, mirrorsDisplayID: nil, hardwareFormFactor: .externalMonitor,
                      connectionID: connection)
            ]
        )
    }

    func applyPreviewCaptureIntent(_ intent: DisplayRuntimeCaptureIntent) async -> DisplayRuntimeCaptureIntentApplyResult {
        if failRestore && intent.reason == .epochChanged && intent.aggregateDemand != nil {
            return .failed(revision: intent.revision, failureCode: DisplayRuntimeCaptureIntentFailureCode.applyFailed)
        }
        return .applied(revision: intent.revision)
    }

    func applyLANWebViewCaptureIntent(_ intent: DisplayRuntimeCaptureIntent) async -> DisplayRuntimeCaptureIntentApplyResult {
        Issue.record("A preview operation must not affect a sharing session.")
        return .failed(revision: intent.revision, failureCode: DisplayRuntimeCaptureIntentFailureCode.applyFailed)
    }
}
