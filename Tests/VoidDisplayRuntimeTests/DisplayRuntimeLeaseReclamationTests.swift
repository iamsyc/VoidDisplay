@testable import VoidDisplayRuntime
import Foundation
import Testing
import VoidDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct DisplayRuntimeLeaseReclamationTests {
    @Test func successivePreviewAndSharingCyclesKeepRuntimeStorageBounded() async throws {
        let identity = DisplaySurfaceIdentity.physicalDisplay(displayID: 42)
        let commander = FakeCaptureIntentCommander()
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalogSnapshot(displayID: 42, isMain: true)),
            captureIntentCommander: commander
        )
        var firstIdleSnapshotSize = 0
        for cycle in 0..<2 {
            let preview = await attachConsumerForTesting(
                runtime, surfaceIdentity: identity, kind: .preview,
                owner: .init(source: .localUI), demand: runtimeConsumerDemand()
            )
            let sharing = await attachConsumerForTesting(
                runtime, surfaceIdentity: identity, kind: .lanWebView,
                owner: .init(source: .sharingService), demand: runtimeConsumerDemand(activeViewerCount: 1)
            )
            _ = await runtime.detachPreviewConsumer(leaseID: preview.id)
            _ = await runtime.detachLANWebViewConsumer(leaseID: sharing.id)
            if cycle == 0 {
                firstIdleSnapshotSize = try JSONEncoder().encode(runtime.makeSnapshot()).count
            }
        }
        let retainedLeaseCount = runtime.consumerLeasesByID.count
        #expect(retainedLeaseCount == 0)
        #expect(runtime.previewLeaseWaiters.isEmpty)
        #expect(runtime.captureIntentApplyTails.isEmpty)
        #expect(runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(runtime.currentEffectiveCaptureIntentSnapshot().allSatisfy { $0.intent.kind == .drain })
        let snapshot = runtime.makeSnapshot()
        #expect(snapshot.consumerSummary.totalLeaseCount == 0)
        #expect(try JSONEncoder().encode(snapshot).count < firstIdleSnapshotSize + 128)
    }

    @Test(arguments: [DisplaySurfaceConsumerKind.preview, .lanWebView])
    func closeDuringAttachInvalidatesOldIDAndPreservesNewInstance(kind: DisplaySurfaceConsumerKind) async throws {
        let identity = DisplaySurfaceIdentity.physicalDisplay(displayID: 42)
        let commander = FakeCaptureIntentCommander()
        commander.shouldGateApply = true
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalogSnapshot(displayID: 42, isMain: true)),
            captureIntentCommander: commander
        )
        defer { commander.applications[1].cancel() }
        let oldAttachment = Task {
            await commander.applications[1].observing {
                await attach(runtime, kind: kind, identity: identity)
            }
        }
        try await commander.applications[1].waitForEntry()
        let oldLease = try #require(runtime.currentConsumerLeaseSnapshot().first)
        var resolved = false
        let waiter = kind == .preview
            ? Task {
                defer { resolved = true }
                return await runtime.waitForPreviewConsumerResolution(leaseID: oldLease.id)
            }
            : nil
        defer { waiter?.cancel() }
        if waiter != nil {
            try await waitUntilRuntime { runtime.previewLeaseWaiters[oldLease.id] != nil }
        }
        let close = Task { await detach(runtime, lease: oldLease) }
        try await waitUntilRuntime { runtime.consumerLease(leaseID: oldLease.id) == nil }
        #expect(runtime.consumerLease(leaseID: oldLease.id) == nil)
        if let waiter {
            try await waitUntilRuntime { resolved }
            #expect(await waiter.value?.state == .released)
        }
        #expect(runtime.previewLeaseWaiters.isEmpty)
        let newAttachment = Task { await attach(runtime, kind: kind, identity: identity) }
        try await waitUntilRuntime { runtime.currentConsumerLeaseSnapshot().contains { $0.id != oldLease.id } }
        commander.shouldGateApply = false
        #expect(commander.applications[1].release())
        let oldResult = await oldAttachment.value
        await close.value
        if case .attached = oldResult { Issue.record("A closed attachment must return invalidated.") }
        guard case let .attached(newLease, result) = await newAttachment.value else {
            Issue.record("Expected a fresh attachment.")
            return
        }
        #expect(result.outcome == .applied)
        #expect(newLease.id != oldLease.id)
        #expect(runtime.consumerLease(leaseID: oldLease.id) == nil)
        #expect(runtime.currentConsumerLeaseSnapshot().map(\.id) == [newLease.id])
        #expect(runtime.currentAggregatedDemandSnapshot().first?.activeLeaseIDs == [newLease.id])
        await detach(runtime, lease: newLease)
    }

    @Test func cancelledWaiterAndRepeatedCloseLeaveNoRetainedState() async throws {
        let identity = DisplaySurfaceIdentity.physicalDisplay(displayID: 42)
        let commander = FakeCaptureIntentCommander()
        commander.shouldGateApply = true
        let runtime = DisplayRuntime(captureIntentCommander: commander)
        defer { commander.applications[1].cancel() }
        let attachment = Task {
            await commander.applications[1].observing {
                await attach(runtime, kind: .preview, identity: identity)
            }
        }
        try await commander.applications[1].waitForEntry()
        let lease = try #require(runtime.currentConsumerLeaseSnapshot().first)
        var resolved = false
        let waiter = Task {
            defer { resolved = true }
            return await runtime.waitForPreviewConsumerResolution(leaseID: lease.id)
        }
        defer { waiter.cancel() }
        try await waitUntilRuntime { runtime.previewLeaseWaiters[lease.id] != nil }
        waiter.cancel()
        try await waitUntilRuntime { resolved }
        _ = await waiter.value
        #expect(runtime.previewLeaseWaiters.isEmpty)
        let close = Task { await runtime.detachPreviewConsumer(leaseID: lease.id) }
        try await waitUntilRuntime { runtime.consumerLease(leaseID: lease.id) == nil }
        let revision = runtime.currentLatestCaptureIntentRevision()
        let repeatedClose = await runtime.detachPreviewConsumer(leaseID: lease.id)
        #expect(repeatedClose.releasedLease == nil)
        #expect(repeatedClose.applyResult == nil)
        #expect(runtime.currentLatestCaptureIntentRevision() == revision)
        #expect(await runtime.waitForPreviewConsumerResolution(leaseID: lease.id) == nil)
        commander.shouldGateApply = false
        #expect(commander.applications[1].release())
        _ = await attachment.value
        #expect(await close.value.releasedLease?.state == .released)
        #expect(runtime.consumerLeasesByID.isEmpty)
        #expect(runtime.captureIntentApplyTails.isEmpty)
    }

    @Test func closeDuringRetryCatalogRefreshCannotRestoreRemovedLease() async throws {
        let identity = DisplaySurfaceIdentity.physicalDisplay(displayID: 42)
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayID: 42, isMain: true))
        let commander = FakeCaptureIntentCommander()
        let runtime = DisplayRuntime(catalogProvider: catalog, catalogCommander: catalog, captureIntentCommander: commander)
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: identity, kind: .preview,
            owner: .init(source: .localUI), demand: runtimeConsumerDemand()
        )
        runtime.captureSessionDidTerminate(displayID: 42)
        catalog.shouldGateSubmitRefresh = true
        defer { catalog.refreshes[1].cancel() }
        let retry = Task {
            await catalog.refreshes[1].observing {
                await runtime.retryPreviewConsumer(leaseID: lease.id)
            }
        }
        try await catalog.refreshes[1].waitForEntry()
        _ = await runtime.detachPreviewConsumer(leaseID: lease.id)
        let callCount = commander.intents.count
        #expect(catalog.refreshes[1].release())
        #expect(await retry.value == nil)
        #expect(runtime.consumerLeasesByID.isEmpty)
        #expect(runtime.currentAggregatedDemandSnapshot().isEmpty)
        #expect(runtime.isConsumerTransitionBusy(surfaceIdentity: identity) == false)
        #expect(commander.intents.count == callCount)
    }

    @Test func closeBeforeRebuildCompletionSkipsRemovedLease() async {
        let identity = DisplaySurfaceIdentity.physicalDisplay(displayID: 42)
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalogSnapshot(displayID: 42, isMain: true)),
            captureIntentCommander: FakeCaptureIntentCommander()
        )
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: identity, kind: .preview,
            owner: .init(source: .localUI), demand: runtimeConsumerDemand()
        )
        let batch = await runtime.beginConsumerTransition(surfaceIdentities: [identity], previousDisplayIDs: [identity: 42])
        _ = await runtime.detachPreviewConsumer(leaseID: lease.id)
        let results = await runtime.completeConsumerTransition(batch, snapshot: runtime.makeSnapshot(), topologyResult: nil)
        #expect(results.map(\.status) == [.skipped])
        #expect(results.first?.failureReason == "consumer_lease_released")
        #expect(runtime.consumerLeasesByID.isEmpty)
        #expect(runtime.previewLeaseWaiters.isEmpty)
        #expect(runtime.currentAggregatedDemandSnapshot().isEmpty)
    }

    @Test func stateUpdatesCannotReinsertAReleasedLease() async {
        let identity = DisplaySurfaceIdentity.physicalDisplay(displayID: 42)
        let runtime = DisplayRuntime(captureIntentCommander: FakeCaptureIntentCommander())
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: identity, kind: .preview,
            owner: .init(source: .localUI), demand: runtimeConsumerDemand()
        )
        _ = await runtime.detachPreviewConsumer(leaseID: lease.id)
        let replacement = await attachConsumerForTesting(
            runtime, surfaceIdentity: identity, kind: .preview,
            owner: .init(source: .localUI), demand: runtimeConsumerDemand()
        )
        _ = runtime.replaceLease(lease, state: .attached, demand: lease.demand, lastFailureCode: nil)
        #expect(runtime.consumerLease(leaseID: lease.id) == nil)
        #expect(runtime.currentConsumerLeaseSnapshot().map(\.id) == [replacement.id])
        #expect(runtime.currentAggregatedDemandSnapshot().first?.activeLeaseIDs == [replacement.id])
        _ = await runtime.detachPreviewConsumer(leaseID: replacement.id)
    }
}

@MainActor
private func attach(_ runtime: DisplayRuntime, kind: DisplaySurfaceConsumerKind, identity: DisplaySurfaceIdentity) async -> DisplayRuntimeConsumerAttachOutcome {
    switch kind {
    case .preview:
        return await runtime.attachPreviewConsumer(surfaceIdentity: identity, owner: .init(source: .localUI), demand: runtimeConsumerDemand())
    case .lanWebView:
        return await runtime.attachLANWebViewConsumer(surfaceIdentity: identity, owner: .init(source: .sharingService), demand: runtimeConsumerDemand())
    }
}

@MainActor
private func detach(_ runtime: DisplayRuntime, lease: DisplayRuntimeConsumerLease) async {
    switch lease.kind {
    case .preview: _ = await runtime.detachPreviewConsumer(leaseID: lease.id)
    case .lanWebView: _ = await runtime.detachLANWebViewConsumer(leaseID: lease.id)
    }
}
