import Foundation
import Testing
import VoidDisplayTestingSupport
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimeEnhancementSessionTests {
    private let connection = UUID()
    private let companion = UUID()
    private let virtual = FakeVirtualDisplayProvider(snapshot: .empty)
    private let catalog = FakeCatalogCommander()
    private let capture = FakeCaptureIntentCommander()
    private let commander = FakeVirtualDisplayCommander()

    private func updatePanel(connection: UUID, mirrored: Bool) {
        updateCatalog(connection: connection, mirror: mirrored ? 81 : nil, hostOnline: mirrored)
        virtual.setSnapshot(mirrored ? .init(
            runningConfigIDs: [companion], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [.init(configID: companion, serialNumber: 900_101, displayID: 81, isLiveRuntime: true,
                                    isCompanion: true, companionTargetDisplayID: 71, companionConnectionID: connection)],
            configs: [], restoreFailureConfigIDs: []
        ) : .empty)
    }

    /// Change only the OS side. The host and the managed snapshot can outlive a detached mirror.
    private func updateCatalog(connection: UUID, mirror: UInt32?, hostOnline: Bool = true) {
        var topology = catalogSnapshot(displayID: 12, isMain: true).topologySignature
        topology.append(.init(displayID: 71, isMain: false, pixelWidth: 1920, pixelHeight: 1080,
                              refreshRateMilliHertz: 60_000, mirrorsDisplayID: mirror,
                              hardwareFormFactor: .externalMonitor, connectionID: connection, isActive: mirror == nil))
        if hostOnline {
            topology.append(.init(displayID: 81, isMain: false, pixelWidth: 3200, pixelHeight: 1800,
                                  refreshRateMilliHertz: 60_000, mirrorsDisplayID: nil,
                                  hardwareFormFactor: .virtualCanvas, isActive: true))
        }
        catalog.snapshot = .init(
            hasScreenCapturePermission: true, lastPreflightPermission: true, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil,
            loadedDisplays: topology.filter(\.isActive).map { .init(displayID: $0.displayID) },
            topologySignature: topology
        )
    }

    private func makeRuntime() -> DisplayRuntime {
        updatePanel(connection: connection, mirrored: false)
        return DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: virtual, catalogCommander: catalog,
            captureIntentCommander: capture, virtualDisplayCommander: commander
        )
    }

    @Test(arguments: [true, false])
    func detachedLiveHostLosesBothRoutesAndConsumersFollowPanel(reloadSucceeded: Bool) async throws {
        let runtime = makeRuntime()
        updatePanel(connection: connection, mirrored: true)
        let target = DisplaySurfaceIdentity.physicalConnection(connection)
        #expect(runtime.surfaceIdentityForDisplayID(81) == target)
        #expect(runtime.makeSnapshot().surfaces.captureSource(for: target) == 81)
        #expect(runtime.makeSnapshot().surfaces.captureSource(for: .managedVirtualDisplay(configID: companion)) == nil)
        let preview = await attachConsumerForTesting(
            runtime, surfaceIdentity: target, kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let sharing = await attachConsumerForTesting(
            runtime, surfaceIdentity: target, kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let baseline = capture.intents.count
        updateCatalog(connection: connection, mirror: nil)
        #expect(runtime.surfaceIdentityForDisplayID(81) == nil)
        #expect(runtime.makeSnapshot().surfaces.captureSource(for: target) == 71)
        if reloadSucceeded {
            await runtime.handleCatalogTopologyChanged()
        } else {
            await runtime.handleRefreshOutcomeForConvergence(.init(settlementID: 1, result: .failed, catalog: catalog.snapshot))
        }
        let operations = Array(capture.intents.dropFirst(baseline))
        #expect(operations.map(\.kind) == [.drain, .drain, .capture, .capture])
        #expect(operations.compactMap(\.resolvedDisplayID) == [81, 81, 71, 71])
        #expect(runtime.consumerLease(leaseID: preview.id)?.resolvedDisplayID == 71)
        #expect(runtime.consumerLease(leaseID: sharing.id)?.resolvedDisplayID == 71)
        #expect(runtime.consumerLease(leaseID: sharing.id)?.state == .attached)

        // A second change must win over the source cached by the previous rebind.
        updateCatalog(connection: connection, mirror: 12)
        #expect(runtime.resolvedDisplayID(for: target, surfaces: nil) == nil)
        #expect(runtime.surfaceIdentityForDisplayID(81) == nil)
        #expect(!runtime.makeSnapshot().canSelectPrimary(.physical(connection)))
        let next = capture.intents.count
        await runtime.handleCatalogTopologyChanged()
        #expect(capture.intents.dropFirst(next).map(\.kind) == [.drain, .drain])
        #expect(capture.intents.dropFirst(next).compactMap(\.resolvedDisplayID) == [71, 71])
        #expect(runtime.consumerLease(leaseID: preview.id)?.state == .failed)
        #expect(runtime.consumerLease(leaseID: sharing.id)?.resolvedDisplayID == nil)
        #expect(runtime.consumerLease(leaseID: sharing.id)?.state == .failed)
    }

    @Test func matchingMirrorNumberCannotTransferOwnershipToReplacementConnection() {
        let runtime = makeRuntime()
        updatePanel(connection: connection, mirrored: true)
        let replacement = UUID()
        updateCatalog(connection: replacement, mirror: 81)
        let snapshot = runtime.makeSnapshot()
        #expect(!snapshot.canSelectPrimary(.physical(replacement)))
        #expect(!snapshot.canSelectPrimary(.physical(connection)))
        #expect(snapshot.surfaces.captureSource(for: .physicalConnection(replacement)) == nil)
        #expect(runtime.surfaceIdentityForDisplayID(81) == nil)
    }

    @Test func detachBeforeTopologySettlementDrainsOnlyTheOldSource() async {
        let runtime = makeRuntime()
        updatePanel(connection: connection, mirrored: true)
        let target = DisplaySurfaceIdentity.physicalConnection(connection)
        let sharing = await attachConsumerForTesting(
            runtime, surfaceIdentity: target, kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        updateCatalog(connection: connection, mirror: nil)
        let result = await runtime.detachLANWebViewConsumer(leaseID: sharing.id)
        #expect(result.releasedLease?.resolvedDisplayID == 81)
        #expect(capture.intents.last?.kind == .drain)
        #expect(capture.intents.last?.resolvedDisplayID == 81)
        #expect(runtime.currentConsumerLeaseSnapshot().isEmpty)
    }

    @Test func lateDetachOfFailedPreviewDoesNotStopTheReplacementConnection() async {
        let runtime = makeRuntime()
        let old = await attachConsumerForTesting(
            runtime, surfaceIdentity: .physicalConnection(connection), kind: .preview,
            owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        runtime.captureSessionDidTerminate(displayID: 71)
        let replacement = UUID()
        updatePanel(connection: replacement, mirrored: false)
        let current = await attachConsumerForTesting(
            runtime, surfaceIdentity: .physicalConnection(replacement), kind: .preview,
            owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let baseline = capture.intents.count
        _ = await runtime.detachPreviewConsumer(leaseID: old.id)
        #expect(capture.intents.count == baseline)
        #expect(runtime.consumerLease(leaseID: current.id) == current)
        #expect(current.state == .attached)
    }

    @Test func pendingShareCannotFinishOnASourceRedirectedToAnotherDesktop() async throws {
        let runtime = makeRuntime()
        updatePanel(connection: connection, mirrored: true)
        let target = DisplaySurfaceIdentity.physicalConnection(connection)
        capture.shouldGateApply = true
        defer { capture.applications[1].cancel() }
        let start = Task {
            await capture.applications[1].observing {
                await runtime.attachLANWebViewConsumer(
                    surfaceIdentity: target, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
                )
            }
        }
        try await capture.applications[1].waitForEntry()
        updateCatalog(connection: connection, mirror: 12)
        let settle = Task { await runtime.handleCatalogTopologyChanged() }
        try await waitUntilRuntime { runtime.isConsumerTransitionBusy(surfaceIdentity: target) }
        capture.shouldGateApply = false
        #expect(capture.applications[1].release())
        _ = await start.value
        await settle.value
        #expect(capture.intents.map(\.kind) == [.capture, .drain])
        #expect(capture.intents.compactMap(\.resolvedDisplayID) == [81, 81])
        #expect(runtime.currentConsumerLeaseSnapshot().first?.state == .failed)
        #expect(runtime.currentConsumerLeaseSnapshot().first?.resolvedDisplayID == nil)
    }

    @Test(arguments: [true, false])
    func previewAndSharingFollowConnectionWithoutRestartingOtherPanel(keep: Bool) async throws {
        let runtime = makeRuntime()
        let panel = try #require(runtime.surfaceIdentityForDisplayID(71))
        let preview = await attachConsumerForTesting(
            runtime, surfaceIdentity: panel, kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let sharing = await attachConsumerForTesting(
            runtime, surfaceIdentity: panel, kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let peer = await attachConsumerForTesting(
            runtime, surfaceIdentity: .physicalDisplay(displayID: 12), kind: .preview,
            owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let baseline = capture.intents.count
        commander.onApplyChange = { change, _ in
            #expect(runtime.isConsumerTransitionBusy(surfaceIdentity: panel))
            #expect(runtime.consumerLease(leaseID: preview.id)?.state == .restarting)
            #expect(runtime.consumerLease(leaseID: sharing.id)?.state == .restarting)
            self.updatePanel(connection: connection, mirrored: change != .disableEnhancement(connectionID: connection))
            return .init(status: .applied)
        }
        commander.onFinishChange = { _, accept in
            if !accept { self.updatePanel(connection: connection, mirrored: false) }
            return .init(status: accept ? .applied : .restored)
        }
        let change = DisplayRuntimeChange.enhance(connectionID: connection, width: 1600, height: 900)
        let trial = Task { try await runtime.applyDisplayChange(change, source: .studio) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let active = try #require(runtime.activeSafetyNet)
        #expect(runtime.surfaceIdentityForDisplayID(81) == panel)
        #expect(runtime.consumerLease(leaseID: preview.id)?.resolvedDisplayID == 81)
        #expect(runtime.consumerLease(leaseID: sharing.id)?.resolvedDisplayID == 81)
        #expect(!runtime.isConsumerTransitionBusy(surfaceIdentity: panel))
        runtime.decideTrial(id: active.id, keep: keep)
        #expect(try await trial.value.status == (keep ? .applied : .restored))
        if keep {
            let disable = try await runtime.applyDisplayChange(.disableEnhancement(connectionID: connection), source: .menuBar)
            #expect(disable.status == .applied)
        }
        #expect(runtime.consumerLease(leaseID: preview.id)?.resolvedDisplayID == 71)
        #expect(runtime.consumerLease(leaseID: sharing.id)?.resolvedDisplayID == 71)
        #expect(runtime.consumerLease(leaseID: peer.id) == peer)
        #expect(capture.intents.dropFirst(baseline).allSatisfy { $0.surfaceIdentity == panel })
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.affectedSurfaces.map(\.identity) == [panel])
        #expect(trace.pauseIntents.first?.pauseSharing == true)
        #expect(trace.pauseIntents.first?.pausePreview == true)
        #expect(trace.restoreResults.contains { $0.kind == .sharing && $0.resolvedDisplayID == 71 })
        #expect(trace.restoreResults.contains { $0.kind == .preview && $0.resolvedDisplayID == 71 })
    }

    @Test func recycledDisplayIDDoesNotInheritPreview() async throws {
        let runtime = makeRuntime()
        let panel = try #require(runtime.surfaceIdentityForDisplayID(71))
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: panel, kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        commander.onApplyChange = { _, _ in
            self.updatePanel(connection: UUID(), mirrored: false)
            runtime.invalidateConnection(connection)
            return .init(status: .cancelled, reason: "disconnected")
        }
        let result = try await runtime.applyDisplayChange(
            .enhance(connectionID: connection, width: 1600, height: 900), source: .studio
        )
        #expect(result.status == .recoveryFailed)
        #expect(result.unrestored == ["preview"])
        #expect(runtime.consumerLease(leaseID: lease.id)?.state == .failed)
        #expect(runtime.surfaceIdentityForDisplayID(71) != panel)
        #expect(capture.intents.last?.kind == .drain)
    }
}
