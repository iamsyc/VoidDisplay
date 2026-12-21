import Foundation
import Testing
import VoidDisplayTestingSupport
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimeRemovalTests {
    private let a = UUID()
    private let b = UUID()
    private let virtual = FakeVirtualDisplayProvider(snapshot: .empty)
    private let catalog = FakeCatalogCommander()
    private let commander = FakeVirtualDisplayCommander()
    private let connectionA = UUID()
    private let connectionB = UUID()

    enum Alternate: CaseIterable, Sendable {
        case online, offline, inactive, mirror, missingModeReadback, unknownConnection, unidentifiedOutput
    }

    private func topology(_ alternate: Alternate, permission: Bool) -> DisplayRuntimeCatalogSnapshot {
        var outputs = [DisplayRuntimeCatalogTopologyEntry(
            displayID: 72, isMain: true, pixelWidth: 1920, pixelHeight: 1080,
            refreshRateMilliHertz: 60_000, mirrorsDisplayID: nil, hardwareFormFactor: .virtualCanvas,
            connectionID: connectionB
        )]
        if alternate != .offline {
            outputs.append(.init(
                displayID: 71, isMain: false, pixelWidth: 1920, pixelHeight: 1080,
                refreshRateMilliHertz: 60_000, mirrorsDisplayID: alternate == .mirror ? 72 : nil,
                hardwareFormFactor: alternate == .unidentifiedOutput ? nil : .virtualCanvas,
                connectionID: alternate == .unknownConnection ? nil : connectionA, isActive: alternate != .inactive
            ))
        }
        // A stale capture list can still contain the offline display.
        return .init(
            hasScreenCapturePermission: permission, lastPreflightPermission: permission, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil,
            loadedDisplays: permission ? [.init(displayID: 71), .init(displayID: 72)] : [],
            topologySignature: outputs
        )
    }

    private func removeB(_ runtime: DisplayRuntime, delete: Bool) async throws -> DisplayRuntimeTransactionStatus {
        if delete {
            return try await runtime.deleteVirtualDisplay(configID: b, source: .menuBar).status
        }
        return try await runtime.setVirtualDisplayRunning(configID: b, enabled: false, source: .studio).status
    }

    @Test(arguments: [true, false], Alternate.allCases.filter { $0 != .online })
    func onlyAnIndependentOnlineHostCanProtectRemoval(delete: Bool, alternate: Alternate) async throws {
        let runtime = headless()
        virtual.setSnapshot(virtualDisplaySnapshot(
            configs: [(a, 9000, 71), (b, 9001, 72)], hasModeReadback: alternate != .missingModeReadback
        ))
        for permission in [false, true] {
            catalog.snapshot = topology(alternate, permission: permission)
            let snapshot = runtime.makeSnapshot()
            #expect(snapshot.isHeadlessEnvironment)
            #expect(snapshot.requiresRemovalConfirmation(configID: b))
            let result = try await removeB(runtime, delete: delete)
            #expect(result == .awaitingConfirmation)
            let pending = try #require(runtime.pendingRemovalConfirmation)
            #expect(pending.configID == b)
            #expect(pending.kind == (delete ? .virtualDisplayDelete : .virtualDisplayDisable))
            #expect(runtime.activeTransactionTracesByID.values.first?.pauseIntents.isEmpty == true)
            #expect(try await runtime.resolveRemovalConfirmation(id: pending.id, allow: false) == .cancelled)
            #expect(commander.deleteRequests.isEmpty && commander.disableConfigIDs.isEmpty)
            #expect(virtual.makeVirtualDisplaySnapshot().runningConfigIDs.contains(b))
        }
        #expect(catalog.requestPermissionCallCount == 0)
    }

    @Test(arguments: [true, false], [true, false])
    func onlinePeerProtectsRemovalWithoutCaptureAccess(delete: Bool, permission: Bool) async throws {
        let runtime = headless()
        virtual.setSnapshot(virtualDisplaySnapshot(configs: [(a, 9000, 71), (b, 9001, 72)], hasModeReadback: true))
        catalog.snapshot = topology(.online, permission: permission)
        let surviving = DisplayRuntimeCatalogSnapshot(
            hasScreenCapturePermission: permission, lastPreflightPermission: permission, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil,
            loadedDisplays: permission ? [.init(displayID: 71)] : [],
            topologySignature: catalog.snapshot.topologySignature.filter { $0.displayID == 71 }
        )
        commander.onDelete = { [virtual, catalog, a] _ in
            virtual.setSnapshot(virtualDisplaySnapshot(configs: [(a, 9000, 71)], hasModeReadback: true))
            catalog.snapshot = surviving
        }
        commander.onDisable = { [virtual, catalog, a, b] _ in
            virtual.setSnapshot(mixedVirtualDisplaySnapshot(disabled: (b, 9001), running: [(a, 9000, 71)]))
            catalog.snapshot = surviving
        }
        #expect(!runtime.makeSnapshot().requiresRemovalConfirmation(configID: b))
        #expect(try await removeB(runtime, delete: delete) == .completed)
        #expect(runtime.pendingRemovalConfirmation == nil)
        #expect(commander.deleteRequests.map(\.configID) == (delete ? [b] : []))
        #expect(commander.disableConfigIDs == (delete ? [] : [b]))
        #expect(virtual.makeVirtualDisplaySnapshot().runningConfigIDs == [a])
        #expect(catalog.requestPermissionCallCount == 0)
    }

    @Test(arguments: [true, false], [Alternate.inactive, .offline, .mirror])
    func losingIndependentOutputDuringPauseCancelsRemovalAndRestoresLease(
        delete: Bool, alternate: Alternate
    ) async throws {
        virtual.setSnapshot(virtualDisplaySnapshot(configs: [(a, 9000, 71), (b, 9001, 72)], hasModeReadback: true))
        catalog.snapshot = topology(.online, permission: true)
        let changed = topology(alternate, permission: true)
        let capture = FakeCaptureIntentCommander { [catalog] intent in
            if intent.reason == .transactionQuiesce { catalog.snapshot = changed }
            return .applied(revision: intent.revision)
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: virtual,
            catalogCommander: catalog, captureIntentCommander: capture, virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: b), kind: .preview,
            owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        #expect(!runtime.makeSnapshot().requiresRemovalConfirmation(configID: b))
        #expect(try await removeB(runtime, delete: delete) == .cancelled)
        #expect(runtime.makeSnapshot().requiresRemovalConfirmation(configID: b))
        #expect(commander.deleteRequests.isEmpty && commander.disableConfigIDs.isEmpty)
        #expect(runtime.consumerLease(leaseID: lease.id)?.state == .attached)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.restoreResults.first?.status == .restored)
        #expect(trace.virtualDisplayCommandOutcome == .notAttempted)
        #expect(try await removeB(runtime, delete: delete) == .awaitingConfirmation)
        #expect(runtime.pendingRemovalConfirmation?.configID == b)
        #expect(catalog.requestPermissionCallCount == 0)
    }

    private func liveB(generation: UInt64) -> DisplayRuntimeVirtualDisplaySnapshot {
        let base = virtualDisplaySnapshot(configID: b, displayID: 72)
        return .init(
            runningConfigIDs: [b], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [.init(configID: b, serialNumber: 9001, displayID: 72, isLiveRuntime: true,
                                     generation: generation)],
            configs: base.configs, restoreFailureConfigIDs: []
        )
    }

    private func headless() -> DisplayRuntime {
        virtual.setSnapshot(liveB(generation: 9))
        catalog.snapshot = catalogSnapshot(displayID: 72, isMain: true)
        return DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: virtual,
            catalogCommander: catalog, virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
    }

    @Test(arguments: [true, false])
    func simultaneousActionsRecheckLastOutputAtDequeue(delete: Bool) async throws {
        let runtime = headless()
        virtual.setSnapshot(virtualDisplaySnapshot(configs: [(a, 9000, 71), (b, 9001, 72)], hasModeReadback: true))
        catalog.snapshot = catalogSnapshot(displayIDs: [71, 72], mainDisplayID: 71, virtualOutputs: true)
        commander.onDisable = { [virtual, catalog, a, b] target in
            #expect(target == a)
            virtual.setSnapshot(mixedVirtualDisplaySnapshot(disabled: (a, 9000), running: [(b, 9001, 72)]))
            catalog.snapshot = catalogSnapshot(displayID: 72, isMain: true)
        }
        catalog.shouldGateSubmitRefresh = true
        defer { catalog.refreshes[1].cancel() }
        let first = Task {
            try await catalog.refreshes[1].observing {
                try await runtime.setVirtualDisplayRunning(configID: a, enabled: false, source: .studio)
            }
        }
        try await catalog.refreshes[1].waitForEntry()
        let second = Task {
            if delete {
                return try await runtime.deleteVirtualDisplay(configID: b, source: .menuBar).status
            }
            return try await runtime.setVirtualDisplayRunning(configID: b, enabled: false, source: .menuBar).status
        }
        try await waitUntilRuntime { runtime.activeTransactionTracesByID.count == 2 }
        catalog.shouldGateSubmitRefresh = false
        #expect(catalog.refreshes[1].release())
        #expect(try await first.value.isRunning == false)
        #expect(try await second.value == .awaitingConfirmation)
        let pending = try #require(runtime.pendingRemovalConfirmation)
        #expect(pending.configID == b)
        #expect(pending.kind == (delete ? .virtualDisplayDelete : .virtualDisplayDisable))
        #expect(pending.source == .menuBar)
        #expect(pending.generation == 1)
        #expect(pending.displayID == 72)
        #expect(commander.disableConfigIDs == [a])
        #expect(commander.deleteRequests.isEmpty)
        #expect(runtime.activeTransactionTracesByID.values.first?.pauseIntents.isEmpty == true)
        #expect(try await runtime.resolveRemovalConfirmation(id: pending.id, allow: false) == .cancelled)
        #expect(try await runtime.resolveRemovalConfirmation(id: pending.id, allow: true) == nil)
        #expect(commander.disableConfigIDs == [a])
        #expect(commander.deleteRequests.isEmpty)
        #expect(virtual.makeVirtualDisplaySnapshot().runningConfigIDs == [b])
        #expect(runtime.activeTransactionTracesByID.isEmpty)
        #expect(runtime.makeSnapshot().transactions.recentTransactions.first?.status == .cancelled)
        #expect(catalog.requestPermissionCallCount == 0)
    }

    @Test(arguments: [true, false])
    func approvalRechecksGenerationAndIsConsumedOnlyOnce(delete: Bool) async throws {
        let runtime = headless()
        if delete {
            #expect(try await runtime.deleteVirtualDisplay(configID: b, source: .studio).status == .awaitingConfirmation)
        } else {
            #expect(try await runtime.setVirtualDisplayRunning(
                configID: b, enabled: false, source: .studio
            ).status == .awaitingConfirmation)
        }
        let pending = try #require(runtime.pendingRemovalConfirmation)
        #expect(try await runtime.resolveRemovalConfirmation(id: UUID(), allow: true) == nil)
        #expect(runtime.pendingRemovalConfirmation == pending)
        // The queue is available while the prompt is open. Approval must refresh again at dequeue.
        let primary = try await runtime.setPrimary(.independent(b), source: .menuBar)
        #expect(primary.succeeded)
        let nextRefresh = catalog.submitCalls.count + 1
        catalog.shouldGateSubmitRefresh = true
        defer { catalog.refreshes[nextRefresh].cancel() }
        let approval = Task {
            try await catalog.refreshes[nextRefresh].observing {
                try await runtime.resolveRemovalConfirmation(id: pending.id, allow: true)
            }
        }
        try await catalog.refreshes[nextRefresh].waitForEntry()
        #expect(runtime.pendingRemovalConfirmation == nil)
        #expect(try await runtime.resolveRemovalConfirmation(id: pending.id, allow: true) == nil)
        virtual.setSnapshot(liveB(generation: 10))
        catalog.shouldGateSubmitRefresh = false
        #expect(catalog.refreshes[nextRefresh].release())
        #expect(try await approval.value == .cancelled)
        #expect(commander.disableConfigIDs.isEmpty)
        #expect(commander.deleteRequests.isEmpty)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.id.rawValue == pending.id)
        #expect(trace.status == .cancelled)
        #expect(trace.phases.filter { $0.phase == .preparing }.count == 2)
        #expect(trace.phases.last?.phase == .cancelled)
    }

    @Test(arguments: [true, false])
    func approvalAppliesToExactlyOneLiveHostAndFinalizesOriginalTransaction(delete: Bool) async throws {
        let runtime = headless()
        commander.onDelete = { [virtual, catalog] _ in
            virtual.setSnapshot(.empty)
            catalog.snapshot = .empty
        }
        commander.onDisable = { [virtual, catalog] id in
            virtual.setSnapshot(disabledVirtualDisplaySnapshot(configID: id, serial: 9001, restoreOnLogin: true))
            catalog.snapshot = .empty
        }
        if delete {
            _ = try await runtime.deleteVirtualDisplay(configID: b, source: .studio)
        } else {
            _ = try await runtime.setVirtualDisplayRunning(configID: b, enabled: false, source: .studio)
        }
        let pending = try #require(runtime.pendingRemovalConfirmation)
        let status = try await runtime.resolveRemovalConfirmation(id: pending.id, allow: true)
        #expect(status == .completed || status == .completedWithRecoveryFailures)
        #expect(try await runtime.resolveRemovalConfirmation(id: pending.id, allow: true) == nil)
        #expect(commander.disableConfigIDs == (delete ? [] : [b]))
        #expect(commander.deleteRequests.map(\.configID) == (delete ? [b] : []))
        #expect(runtime.makeSnapshot().virtualDisplay.runningConfigIDs.isEmpty)
        #expect(runtime.makeSnapshot().transactions.recentTransactions.map(\.id.rawValue) == [pending.id])
        #expect(runtime.activeTransactionTracesByID.isEmpty)
    }

    @Test func terminationDismissesPendingConfirmationWithoutDestroyingHost() async throws {
        let runtime = headless()
        _ = try await runtime.deleteVirtualDisplay(configID: b, source: .studio)
        let pending = try #require(runtime.pendingRemovalConfirmation)
        await runtime.prepareForTermination()
        #expect(runtime.pendingRemovalConfirmation == nil)
        #expect(runtime.activeTransactionTracesByID.isEmpty)
        #expect(runtime.makeSnapshot().transactions.recentTransactions.map(\.status) == [.cancelled])
        #expect(try await runtime.resolveRemovalConfirmation(id: pending.id, allow: true) == nil)
        #expect(commander.deleteRequests.isEmpty)
        #expect(runtime.makeSnapshot().virtualDisplay.runningConfigIDs == [b])
    }
}
