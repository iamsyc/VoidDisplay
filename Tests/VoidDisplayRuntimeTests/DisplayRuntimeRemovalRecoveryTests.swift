import Foundation
import Testing
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimeRemovalRecoveryTests {
    @Test func rejectedPrimaryRollbackRecordsActualUnrestoredState() async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: id, displayID: 103))
        let commander = FakeVirtualDisplayCommander()
        commander.onSetPrimary = { target in
            .init(failure: .persistenceFailed, compensation: .degraded, actual: target, persistence: .failed)
        }
        let runtime = DisplayRuntime(virtualDisplayProvider: provider, virtualDisplayCommander: commander)
        let result = try await runtime.setPrimary(.independent(id), source: .studio)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(result.failure == .persistenceFailed)
        #expect(result.actual == .independent(id))
        #expect(trace.primaryResult == result)
        #expect(trace.status == .recoveryFailed)
        #expect(trace.failure?.phase == .settingPrimary)
        #expect(trace.failure?.recoverability == .degraded)
        #expect(trace.compensation.failedRestoreCount == 1)
        #expect(trace.compensation.failureReason == "primary_compensation_failed")
        #expect(trace.persistenceOutcome == .failed)
    }

    enum Interruption: CaseIterable, Sendable {
        case command, quiesce, lostAlternateOutput, readback
    }

    @Test(arguments: [true, false], Interruption.allCases)
    func failedLeaseRecoveryTakesPrecedenceOverRemovalFailureOrCancellation(
        deleting: Bool, interruption: Interruption
    ) async throws {
        let id = UUID()
        let catalog = FakeCatalogCommander(snapshot: desktopCatalog(catalogSnapshot(displayID: 103, isMain: true)))
        let commander = FakeVirtualDisplayCommander()
        if interruption == .command {
            commander.disableError = CocoaError(.fileWriteNoPermission)
            commander.deleteError = CocoaError(.fileWriteNoPermission)
        }
        let capture = FakeCaptureIntentCommander { intent in
            if intent.reason == .transactionQuiesce && interruption == .lostAlternateOutput {
                catalog.snapshot = catalogSnapshot(displayID: 103, isMain: true)
            }
            if (intent.reason == .transactionQuiesce && interruption == .quiesce)
                || (intent.reason == .epochChanged && intent.aggregateDemand != nil) {
                return .failed(revision: intent.revision, failureCode: DisplayRuntimeCaptureIntentFailureCode.applyFailed)
            }
            return .applied(revision: intent.revision)
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog,
            virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: id, displayID: 103)),
            catalogCommander: catalog, captureIntentCommander: capture,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: id), kind: .preview,
            owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        if deleting {
            let result = try await runtime.deleteVirtualDisplay(configID: id, source: .studio)
            #expect(result.status == .recoveryFailed)
            #expect(result.hasRecoveryFailures)
            #expect(result.targetWasRunning)
        } else {
            let result = try await runtime.setVirtualDisplayRunning(configID: id, enabled: false, source: .studio)
            #expect(result.status == .recoveryFailed)
            #expect(result.hasRecoveryFailures)
            #expect(result.isRunning == true)
            #expect(!result.virtualDisplayCommandSucceeded)
        }
        let snapshot = runtime.makeSnapshot()
        let trace = try #require(snapshot.transactions.recentTransactions.first)
        #expect(snapshot.transactions.recentTransactions.count == 1)
        #expect(trace.status == .recoveryFailed)
        #expect(trace.phases.last?.phase == .failed)
        #expect(trace.compensation.failedRestoreCount == 1)
        #expect(trace.restoreResults.first?.kind == .preview)
        #expect(trace.restoreResults.first?.status == .failed)
        #expect(trace.failure?.recoverability == .degraded)
        #expect(runtime.consumerLease(leaseID: lease.id)?.state == .failed)
        #expect(!runtime.isConsumerTransitionBusy(surfaceIdentity: .managedVirtualDisplay(configID: id)))
        #expect(snapshot.virtualDisplay.runningConfigIDs == [id])
        switch interruption {
        case .command:
            #expect(trace.failure?.underlyingCode == CocoaError.Code.fileWriteNoPermission.rawValue)
            #expect(trace.virtualDisplayCommandOutcome == .failed)
        case .quiesce, .lostAlternateOutput:
            #expect(commander.deleteCallCount + commander.disableCallCount == 0)
            #expect(trace.virtualDisplayCommandOutcome == .notAttempted)
            #expect(trace.failure?.phase == (interruption == .quiesce ? .quiescingSessions : .restoringSessions))
        case .readback:
            #expect(trace.failure?.reason == (deleting ? "delete_state_mismatch" : "runtime_state_mismatch"))
            #expect(commander.deleteCallCount + commander.disableCallCount == 1)
        }
    }
}
