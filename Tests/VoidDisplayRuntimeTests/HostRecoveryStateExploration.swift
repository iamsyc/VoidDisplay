import VoidDisplayTestingSupport
import Foundation
import Testing
@testable import VoidDisplayRuntime

@MainActor
struct HostRecoveryStateExploration {
    private enum Host: CaseIterable {
        case intact, descriptorChanged, modeLost, restoreThrows, wrongDescriptor, missingReadback

        var recovered: Bool {
            switch self {
            case .intact, .descriptorChanged, .modeLost: true
            case .restoreThrows, .wrongDescriptor, .missingReadback: false
            }
        }
    }

    private enum Primary: CaseIterable { case none, restored, rejected, unresolved }
    private enum Consumers: CaseIterable {
        case none, preview, sharing, both, failed, invalidated

        var kinds: [DisplaySurfaceConsumerKind] {
            switch self {
            case .none: []
            case .preview: [.preview]
            case .sharing: [.lanWebView]
            case .both, .failed, .invalidated: [.preview, .lanWebView]
            }
        }
    }

    func run() async {
        var schedules = 0
        for host in Host.allCases {
            // An unrecovered host must not attempt primary selection, even if requested.
            for primary in host.recovered ? Primary.allCases : [.restored] {
                let choices = consumerScenarios(host, primary)
                for consumers in choices {
                    do {
                        try await interrupt(host, primary, consumers)
                    } catch {
                        Issue.record("host=\(host) primary=\(primary) consumers=\(consumers) error=\(error)")
                        return
                    }
                    schedules += 1
                }
            }
        }
        #expect(schedules == (StateExploration.exhaustive ? 90 : 16))
    }

    // Exercise every reachable host/primary combination. Include simultaneous
    // failures so a later compensation cannot hide an earlier one.
    private func consumerScenarios(_ host: Host, _ primary: Primary) -> [Consumers] {
        if StateExploration.exhaustive { return Consumers.allCases }
        return switch (host, primary) {
        case (.intact, .restored): [.invalidated]
        case (.intact, .rejected): [.preview]
        case (.modeLost, .restored): [.sharing]
        case (.descriptorChanged, .unresolved): [.failed]
        case (.restoreThrows, _): [.none, .failed]
        case (.wrongDescriptor, _): [.both]
        default: [.none]
        }
    }

    private func interrupt(_ host: Host, _ primary: Primary, _ consumers: Consumers) async throws {
        let id = UUID()
        let surface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: id)
        let previous = editConfigDTO(id: id, displayName: "Live", serial: 91)
        let edited = editConfigDTO(id: id, displayName: "Pending", serial: 91)
        let preference: DisplayRuntimePreferredPrimary? = primary == .none ? nil : .independent(id)
        let live = virtualDisplaySnapshot(configs: [(id, 91, 23)], preferredPrimary: preference, hasModeReadback: true)
        let noMode = virtualDisplaySnapshot(configs: [(id, 91, 23)], preferredPrimary: preference)
        let provider = FakeVirtualDisplayProvider(snapshot: live)
        let commander = FakeVirtualDisplayCommander()
        commander.activeConfigs[id] = previous
        commander.scriptedRebuildErrors = [
            CocoaError(.fileReadUnknown), host == .restoreThrows ? CocoaError(.fileWriteUnknown) : nil
        ]
        commander.onRebuild = { [weak commander] target in
            switch host {
            case .intact: break
            case .modeLost: provider.setSnapshot(noMode)
            default: commander?.activeConfigs[target] = edited
            }
        }
        commander.onRestoreHost = { [weak commander] target in
            provider.setSnapshot(host == .missingReadback ? noMode : live)
            if host == .wrongDescriptor { commander?.activeConfigs[target] = edited }
        }
        commander.onRestorePrimary = { _ in
            switch primary {
            case .none, .unresolved: nil
            case .restored: .init(actual: .independent(id))
            case .rejected: .init(failure: .systemRejected)
            }
        }
        let capture = FakeCaptureIntentCommander { intent in
            if intent.reason == .epochChanged && intent.aggregateDemand != nil {
                if consumers == .failed { return .failed(revision: intent.revision, failureCode: "interrupted") }
                if consumers == .invalidated { return .init(revision: intent.revision, outcome: .ignored) }
            }
            return .applied(revision: intent.revision)
        }
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayID: 23, isMain: false))
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, captureIntentCommander: capture,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        var leases: [DisplayRuntimeConsumerLease] = []
        for kind in consumers.kinds {
            let lease = await attachConsumerForTesting(
                runtime, surfaceIdentity: surface, kind: kind,
                owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
            )
            leases.append(lease)
        }

        // Successful compensation preserves the original error. A failed recovery
        // returns a degraded transaction with an independent count for each loss.
        let primaryFailed = primary == .rejected || primary == .unresolved
        let leasesFailed = consumers == .failed || consumers == .invalidated
        let failures = (host.recovered && !primaryFailed ? 0 : 1) + (leasesFailed ? leases.count : 0)
        let reason: String? = switch (host.recovered, primary) {
        case (false, _): "host_recovery_failed"
        case (true, .unresolved): "primary_restore_unavailable"
        case (true, .rejected): "primary_restore_systemRejected"
        default: nil
        }
        let expected = DisplayRuntimeCompensationResult(
            status: failures == 0 ? .completed : .degraded,
            restoredSharingCount: !leasesFailed && consumers.kinds.contains(.lanWebView) ? 1 : 0,
            restoredPreviewCount: !leasesFailed && consumers.kinds.contains(.preview) ? 1 : 0,
            failedRestoreCount: failures, unrestoredHostIDs: host.recovered ? [] : [id],
            virtualDisplayCommandOutcome: host.recovered ? .succeeded : .failed,
            failureReason: reason
        )
        // When there are no consumers, isolate the host rollback in the daily
        // matrix. The full matrix always drives the enclosing transaction.
        if consumers == .none && !StateExploration.exhaustive {
            do {
                _ = try await commander.rebuildVirtualDisplay(configID: id)
                Issue.record("Expected the interrupted rebuild to fail")
            } catch let error as CocoaError {
                try #require(error.code == .fileReadUnknown)
            }
            let result = await runtime.recoverHost(
                previous, mode: live.managedDisplays[0].currentMode,
                commander: commander, transactionID: .init()
            )
            try #require(result == expected)
        } else {
            do {
                let result = try await runtime.rebuildVirtualDisplay(configID: id, source: .diagnostics)
                try #require(failures > 0 && result.status == .recoveryFailed)
            } catch let error as CocoaError {
                try #require(failures == 0 && error.code == .fileReadUnknown)
            }

            let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
            try #require(trace.status == (failures == 0 ? .failed : .recoveryFailed))
            try #require(trace.failure?.underlyingCode == CocoaError.fileReadUnknown.rawValue)
            try #require(trace.failure?.recoverability == (failures == 0 ? .retryable : .degraded))
            try #require(trace.compensation == expected)
            try #require(trace.restoreResults.count == leases.count)
            let status: DisplayRuntimeSessionRestoreStatus = consumers == .invalidated ? .invalidated : (leasesFailed ? .failed : .restored)
            for lease in leases {
                let kind: DisplayRuntimeSessionRestoreKind = lease.kind == .preview ? .preview : .sharing
                try #require(trace.restoreResults.contains { $0.kind == kind && $0.status == status })
                let updated = try #require(runtime.consumerLease(leaseID: lease.id))
                try #require(updated.state == (leasesFailed ? .failed : .attached))
                try #require(updated.surfaceEpoch == lease.surfaceEpoch.advanced())
            }
        }
        try #require(commander.restoredRuntimeConfigs == (host == .intact ? [] : [previous]))
        try #require(commander.restoredModes == (host == .intact ? [] : [live.managedDisplays[0].currentMode]))
        try #require(commander.primaryRestores == (host.recovered && primary != .none ? [id] : []))
        try #require(!runtime.isConsumerTransitionBusy(surfaceIdentity: surface))
    }
}
