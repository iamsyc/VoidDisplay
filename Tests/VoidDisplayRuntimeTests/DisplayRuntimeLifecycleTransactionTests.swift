@testable import VoidDisplayFoundation
@testable import VoidDisplayObservability
@testable import VoidDisplayRuntime
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct DisplayRuntimeLifecycleTransactionTests {
    @Test func finalizedTransactionRecordsTerminalEventBeforeReturning() async throws {
        let observability = FakeObservabilityRecorder()
        let runtime = DisplayRuntime(observabilityRecorder: observability)
        let rawTransactionID = try #require(
            UUID(uuidString: "E0010000-0000-0000-0000-000000000000")
        )
        let transactionID = DisplayRuntimeTransactionID(
            rawValue: rawTransactionID
        )
        runtime.setActiveTrace(
            runtime.makeInitialTrace(
                transactionID: transactionID,
                kind: .virtualDisplayEnable,
                source: .virtualDisplayRowToggle
            )
        )

        _ = await runtime.finalizeTransaction(
            transactionID: transactionID,
            kind: .virtualDisplayEnable,
            status: .completed,
            phase: .completed,
            failure: nil,
            virtualDisplayCommandSucceeded: true
        )

        let terminalEvent = observability.events.first { event in
            event.metadata["transactionID"] == transactionID.rawValue.uuidString
                && event.metadata["phase"] == "completed"
        }
        #expect(terminalEvent?.operation == "Virtual display transaction")
        #expect(terminalEvent?.message == "Virtual display transaction phase changed.")
        #expect(observability.refreshReasons.contains(.displayRuntimeTransactionChanged))
    }

    @Test(arguments: [false, true])
    func explicitRunningGoalDoesNotToggleOrPersistWhenAlreadySatisfied(running: Bool) async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: running
            ? runningVirtualDisplaySnapshot(configID: id, serial: 1204, displayID: 124, restoreOnLogin: false)
            : disabledVirtualDisplaySnapshot(configID: id, serial: 1204, restoreOnLogin: true)
        )
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(virtualDisplayProvider: provider, virtualDisplayCommander: commander)
        let result = try await runtime.setVirtualDisplayRunning(configID: id, enabled: running, source: .virtualDisplayRowToggle)
        let snapshot = runtime.makeSnapshot()
        #expect(result.status == .completed)
        #expect(result.isRunning == running)
        #expect(snapshot.virtualDisplay.configs.first?.restoreOnLogin == !running)
        #expect(snapshot.transactions.recentTransactions.first?.persistenceOutcome == .notAttempted)
        #expect(commander.plannedUpdates.isEmpty && commander.rebuildConfigIDs.isEmpty)
        #expect(commander.enableCallCount == 0)
        #expect(commander.disableCallCount == 0)
    }

    @Test func commandAcknowledgedWithoutLiveHostFailsReadback() async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: disabledVirtualDisplaySnapshot(configID: id, serial: 1205))
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            virtualDisplayProvider: provider, virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 1)
        )
        let result = try await runtime.setVirtualDisplayRunning(configID: id, enabled: true, source: .virtualDisplayRowToggle)
        #expect(result.status == .failed)
        #expect(result.isRunning == false)
        #expect(!result.virtualDisplayCommandSucceeded)
        #expect(runtime.makeSnapshot().transactions.recentTransactions.first?.failure?.reason == "runtime_state_mismatch")
    }

    @Test func enableTransactionSuccessRecordsEvidenceAndTraceKind() async throws {
        let configID = UUID(uuidString: "E0010000-0000-0000-0000-000000000001")!
        let catalog = catalogSnapshot(displayID: 107, isMain: false)
        let virtualDisplayProvider = FakeVirtualDisplayProvider(
            snapshot: disabledVirtualDisplaySnapshot(configID: configID, serial: 1071)
        )
        let recorder = RuntimeOperationRecorder()
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        commander.onEnable = { _ in
            virtualDisplayProvider.setSnapshot(runningVirtualDisplaySnapshot(configID: configID, serial: 1071, displayID: 107, restoreOnLogin: false))
        }
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalog),
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: FakeCatalogCommander(
                snapshot: catalog,
                recorder: recorder,
            ),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        let result = try await runtime.setVirtualDisplayRunning(
            configID: configID,
            enabled: true,
            source: .virtualDisplayRowToggle
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(result.isRunning == true)
        #expect(virtualDisplayProvider.makeVirtualDisplaySnapshot().configs.first?.restoreOnLogin == false)
        #expect(result.kind == .virtualDisplayEnable)
        #expect(result.status == .completed)
        #expect(trace.kind == .virtualDisplayEnable)
        #expect(trace.preSnapshotEvidence != nil)
        #expect(trace.postSnapshotEvidence != nil)
        #expect(trace.persistenceOutcome == .notAttempted)
        #expect(trace.virtualDisplayCommandOutcome == .succeeded)
        #expect(trace.topologyStabilityResult?.status == .stable)
        #expect(recorder.events == [
            "refresh:topologyChanged",
            "enable:\(configID.uuidString)",
            "refresh:topologyChanged",
            "refresh:topologyChanged"
        ])
    }
    @Test func enableTransactionMissingAfterRefreshDoesNotCallRuntimeCommand() async throws {
        let configID = UUID(uuidString: "E0010000-0000-0000-0000-000000000002")!
        let commander = FakeVirtualDisplayCommander()
        let provider = FakeVirtualDisplayProvider(snapshot: disabledVirtualDisplaySnapshot(configID: configID, serial: 1081))
        let runtime = DisplayRuntime(
            virtualDisplayProvider: provider,
            catalogCommander: FakeCatalogCommander(onRefresh: { provider.setSnapshot(.empty) }),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 1)
        )

        let result = try await runtime.setVirtualDisplayRunning(
            configID: configID, enabled: true, source: .virtualDisplayRowToggle
        )
        #expect(result.status == .failed)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(commander.enableCallCount == 0)
        #expect(trace.persistenceOutcome == .notAttempted)
        #expect(trace.virtualDisplayCommandOutcome == .notAttempted)
        #expect(trace.failure?.phase == .preparing)
        #expect(trace.failure?.reason == "config_not_found")
    }
    @Test func enableTransactionCommandFailureKeepsLoginPreferenceAndRetryableTrace() async throws {
        let configID = UUID(uuidString: "E0010000-0000-0000-0000-000000000003")!
        let virtualDisplayProvider = FakeVirtualDisplayProvider(
            snapshot: disabledVirtualDisplaySnapshot(configID: configID, serial: 1091)
        )
        let commander = FakeVirtualDisplayCommander()
        commander.enableError = NSError(domain: "EnableCommand", code: 2)
        let runtime = DisplayRuntime(
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: FakeCatalogCommander(),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 1)
        )

        await #expect(throws: (any Error).self) {
            try await runtime.setVirtualDisplayRunning(
                configID: configID,
                enabled: true,
                source: .virtualDisplayRowToggle
            )
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(virtualDisplayProvider.makeVirtualDisplaySnapshot().configs.first?.restoreOnLogin == false)
        #expect(trace.persistenceOutcome == .notAttempted)
        #expect(trace.virtualDisplayCommandOutcome == .failed)
        #expect(trace.failure?.recoverability == .retryable)
        #expect(trace.compensation.status == .notRequired)
    }
    @Test func enableTransactionFailedReadbackNeverExpandsToRunningPeers() async throws {
        let targetConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000004")!
        let peerConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000005")!
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            virtualDisplayProvider: FakeVirtualDisplayProvider(
                snapshot: mixedVirtualDisplaySnapshot(
                    disabled: (targetConfigID, 1101),
                    running: [(peerConfigID, 1102, 110)]
                )
            ),
            catalogCommander: FakeCatalogCommander(),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 1)
        )

        _ = try await runtime.setVirtualDisplayRunning(
            configID: targetConfigID,
            enabled: true,
            source: .virtualDisplayRowToggle
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(trace.status == .failed)
        #expect(trace.affectedSurfaces.map(\.configID) == [targetConfigID])
        #expect(trace.affectedSurfaces.first?.reason == .requestedConfig)
        #expect(trace.updatePlan == nil)
        #expect(trace.updatePlan == nil)
        #expect(runtime.makeSnapshot().virtualDisplay.liveHost(peerConfigID)?.displayID == 110)
    }
    @Test func enableTransactionFailedReadbackPreservesSharingWithoutCatalog() async throws {
        let targetConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000006")!
        let peerConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000007")!
        let recorder = RuntimeOperationRecorder()
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        let captureIntentCommander = FakeCaptureIntentCommander(recorder: recorder)
        let runtime = DisplayRuntime(
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: 111)),
            virtualDisplayProvider: FakeVirtualDisplayProvider(
                snapshot: mixedVirtualDisplaySnapshot(
                    disabled: (targetConfigID, 1111),
                    running: [(peerConfigID, 1112, 111)]
                )
            ),
            catalogCommander: FakeCatalogCommander(recorder: recorder),
            sharingCommander: FakeSharingCommander(recorder: recorder),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 1)
        )
        let lease = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: .managedVirtualDisplay(configID: peerConfigID),
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        recorder.events.removeAll()

        _ = try await runtime.setVirtualDisplayRunning(
            configID: targetConfigID,
            enabled: true,
            source: .virtualDisplayRowToggle
        )

        #expect(!recorder.events.contains("applyLAN:drain"))
        #expect(!recorder.events.contains("applyLAN:capture"))
        #expect(runtime.consumerLease(leaseID: lease.id) == lease)
        #expect(lease.state == .attached)
        #expect(commander.enableCallCount == 1)
    }
    @Test func enableTransactionLeavesPeerConsumerLeasesUntouched() async throws {
        let targetConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000008")!
        let peerConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000009")!
        let catalog = catalogSnapshot(displayIDs: [112, 113], mainDisplayID: nil)
        let virtualDisplayProvider = FakeVirtualDisplayProvider(
            snapshot: mixedVirtualDisplaySnapshot(
                disabled: (targetConfigID, 1121),
                running: [(peerConfigID, 1122, 113)]
            )
        )
        let recorder = RuntimeOperationRecorder()
        let captureIntentCommander = FakeCaptureIntentCommander(recorder: recorder)
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        commander.onEnable = { _ in
            virtualDisplayProvider.setSnapshot(
                virtualDisplaySnapshot(configs: [
                    (targetConfigID, 1121, 112),
                    (peerConfigID, 1122, 113)
                ])
            )
        }
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalog),
            captureProvider: FakeCaptureProvider(snapshot: previewCaptureSnapshot(displayID: 113, capturesCursor: true)),
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: 113)),
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: FakeCatalogCommander(
                snapshot: catalog,
                recorder: recorder,
            ),
            sharingCommander: FakeSharingCommander(recorder: recorder),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let peerSurface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: peerConfigID)
        let preview = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: peerSurface,
            kind: .preview,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand(capturesCursor: true)
        )
        let sharing = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: peerSurface,
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        recorder.events.removeAll()

        _ = try await runtime.setVirtualDisplayRunning(
            configID: targetConfigID,
            enabled: true,
            source: .virtualDisplayRowToggle
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(trace.status == .completed)
        #expect(trace.affectedSurfaces.map(\.configID) == [targetConfigID])
        #expect(!recorder.events.contains("applyLAN:drain"))
        #expect(!recorder.events.contains("applyLAN:capture"))
        #expect(runtime.consumerLease(leaseID: preview.id) == preview)
        #expect(runtime.consumerLease(leaseID: sharing.id) == sharing)
        #expect(trace.pauseIntents.isEmpty)
        #expect(trace.restoreResults.isEmpty)
        #expect(trace.updatePlan == nil)
    }
    @Test func disableTransactionQuiescesAndNeverRestoresDisabledTarget() async throws {
        let configID = UUID(uuidString: "E0010000-0000-0000-0000-000000000010")!
        let virtualDisplayProvider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: configID, displayID: 120))
        let recorder = RuntimeOperationRecorder()
        let captureIntentCommander = FakeCaptureIntentCommander(recorder: recorder)
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        let connection = UUID()
        let catalog = FakeCatalogCommander(
            snapshot: desktopCatalog(catalogSnapshot(displayID: 120, isMain: false), connection: connection),
            recorder: recorder
        )
        commander.onDisable = { _ in
            catalog.snapshot = desktopCatalog(connection: connection)
            virtualDisplayProvider.setSnapshot(disabledVirtualDisplaySnapshot(configID: configID, serial: 1201, restoreOnLogin: true))
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog,
            captureProvider: FakeCaptureProvider(snapshot: previewCaptureSnapshot(displayID: 120, capturesCursor: false)),
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: 120)),
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: catalog,
            sharingCommander: FakeSharingCommander(recorder: recorder),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let surface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let previewLease = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: surface,
            kind: .preview,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        let lanLease = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: surface,
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        recorder.events.removeAll()

        _ = try await runtime.setVirtualDisplayRunning(
            configID: configID,
            enabled: false,
            source: .virtualDisplayRowToggle
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(trace.status == .completed)
        #expect(trace.topologyStabilityResult?.status == .stable)
        #expect(recorder.events.contains("applyLAN:drain"))
        #expect(recorder.events.contains("applyPreview:drain"))
        #expect(virtualDisplayProvider.makeVirtualDisplaySnapshot().configs.first?.restoreOnLogin == true)
        #expect(trace.persistenceOutcome == .notAttempted)
        #expect(runtime.consumerLease(leaseID: previewLease.id) == nil)
        #expect(runtime.consumerLease(leaseID: lanLease.id) == nil)
        #expect(trace.restoreResults.contains {
            $0.kind == .sharing && $0.failureReason == "target_disabled"
        })
        #expect(trace.restoreResults.contains {
            $0.kind == .preview && $0.failureReason == "target_disabled"
        })
    }
    @Test func disableMainDisplayLeavesPeerConsumerLeasesUntouched() async throws {
        let targetConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000011")!
        let peerConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000012")!
        let catalog = catalogSnapshot(displayIDs: [121, 122], mainDisplayID: 121, virtualOutputs: true)
        let virtualDisplayProvider = FakeVirtualDisplayProvider(
            snapshot: virtualDisplaySnapshot(configs: [
                (targetConfigID, 1211, 121),
                (peerConfigID, 1212, 122)
            ], hasModeReadback: true)
        )
        let recorder = RuntimeOperationRecorder()
        let captureIntentCommander = FakeCaptureIntentCommander(recorder: recorder)
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        let refresh = FakeCatalogCommander(snapshot: catalog, recorder: recorder)
        commander.onDisable = { _ in
            refresh.snapshot = catalogSnapshot(displayID: 122, isMain: true)
            virtualDisplayProvider.setSnapshot(
                mixedVirtualDisplaySnapshot(
                    disabled: (targetConfigID, 1211),
                    running: [(peerConfigID, 1212, 122)]
                )
            )
        }
        let runtime = DisplayRuntime(
            catalogProvider: refresh,
            captureProvider: FakeCaptureProvider(snapshot: previewCaptureSnapshot(displayID: 122, capturesCursor: false)),
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: 122)),
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: refresh,
            sharingCommander: FakeSharingCommander(recorder: recorder),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let peerSurface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: peerConfigID)
        let preview = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: peerSurface,
            kind: .preview,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        let sharing = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: peerSurface,
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        recorder.events.removeAll()

        _ = try await runtime.setVirtualDisplayRunning(
            configID: targetConfigID,
            enabled: false,
            source: .virtualDisplayRowToggle
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(trace.status == .completed)
        #expect(trace.affectedSurfaces.map(\.configID) == [targetConfigID])
        #expect(!recorder.events.contains("applyLAN:drain"))
        #expect(!recorder.events.contains("applyLAN:capture"))
        #expect(runtime.consumerLease(leaseID: preview.id) == preview)
        #expect(runtime.consumerLease(leaseID: sharing.id) == sharing)
        #expect(trace.pauseIntents.isEmpty)
        #expect(trace.restoreResults.isEmpty)
        #expect(trace.updatePlan == nil)
    }
    @Test func rebuildingPrimaryOnlyPausesAndRecoversTargetConsumers() async throws {
        let targetConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000011")!
        let peerConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000012")!
        let catalog = catalogSnapshot(displayIDs: [121, 122], mainDisplayID: 121)
        let virtualDisplayProvider = FakeVirtualDisplayProvider(
            snapshot: virtualDisplaySnapshot(configs: [
                (targetConfigID, 1211, 121),
                (peerConfigID, 1212, 122)
            ])
        )
        let recorder = RuntimeOperationRecorder()
        let captureIntentCommander = FakeCaptureIntentCommander(recorder: recorder)
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalog),
            captureProvider: FakeCaptureProvider(snapshot: previewCaptureSnapshot(displayID: 121, capturesCursor: false)),
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: 121)),
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: FakeCatalogCommander(
                snapshot: catalog,
                recorder: recorder,
            ),
            sharingCommander: FakeSharingCommander(recorder: recorder),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let peerSurface = DisplaySurfaceIdentity.managedVirtualDisplay(configID: peerConfigID)
        let peerPreview = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: peerSurface,
            kind: .preview,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        let peerShare = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: peerSurface,
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        for kind in [DisplaySurfaceConsumerKind.preview, .lanWebView] {
            _ = await attachConsumerForTesting(
                runtime, surfaceIdentity: .managedVirtualDisplay(configID: targetConfigID),
                kind: kind, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
            )
        }
        recorder.events.removeAll()

        let result = try await runtime.rebuildVirtualDisplay(configID: targetConfigID, source: .virtualDisplayRowRetry)
        #expect(result.status == .completed)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(recorder.events.contains("applyLAN:drain"))
        #expect(recorder.events.contains("applyLAN:capture"))
        #expect(trace.restoreResults.contains { $0.kind == .sharing && $0.status == .restored })
        #expect(trace.updatePlan == .replaceHost)
        #expect(trace.affectedSurfaces.map(\.configID) == [targetConfigID])
        #expect(trace.restoreResults.count == 2)
        #expect(runtime.consumerLease(leaseID: peerPreview.id) == peerPreview)
        #expect(runtime.consumerLease(leaseID: peerShare.id) == peerShare)
        #expect(trace.restoreResults.contains {
            $0.kind == .preview
                && $0.previousDisplayID == 121
                && $0.resolvedDisplayID == 121
                && $0.status == .restored
        })
    }
    @Test func rebuildingPrimaryReportsOnlyTargetRestoreFailureWhenTopologyIsDegraded() async throws {
        let targetConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000013")!
        let peerConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000014")!
        let catalog = DisplayRuntimeCatalogSnapshot(
            hasScreenCapturePermission: false,
            lastPreflightPermission: false,
            lastRequestPermission: nil,
            isLoadingDisplays: false,
            hasLoadError: false,
            lastLoadError: nil,
            loadedDisplays: [],
            topologySignature: []
        )
        let captureIntentCommander = FakeCaptureIntentCommander()
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalog),
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: 123)),
            virtualDisplayProvider: FakeVirtualDisplayProvider(
                snapshot: virtualDisplaySnapshot(configs: [
                    (targetConfigID, 1231, 123),
                    (peerConfigID, 1232, 124)
                ])
            ),
            catalogCommander: FakeCatalogCommander(
                snapshot: catalog,
                refreshResults: [.reusedSnapshot, .failed]
            ),
            sharingCommander: FakeSharingCommander(),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 4)
        )
        let lease = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: .managedVirtualDisplay(configID: peerConfigID),
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )

        let targetLease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: targetConfigID),
            kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        try await runtime.rebuildVirtualDisplay(configID: targetConfigID, source: .virtualDisplayRowRetry)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(trace.topologyStabilityResult?.status == .unprovableDueToPermission)
        #expect(trace.restoreResults.contains {
            $0.kind == .sharing
                && $0.previousDisplayID == 123
                && $0.failureReason == "topology_unprovableDueToPermission"
        })
        #expect(trace.affectedSurfaces.map(\.configID) == [targetConfigID])
        #expect(runtime.consumerLease(leaseID: targetLease.id)?.state == .failed)
        #expect(runtime.consumerLease(leaseID: lease.id) == lease)
    }
    @Test func disableTransactionMissingConfigFailsWithoutCommand() async throws {
        let missingConfigID = UUID(uuidString: "E0010000-0000-0000-0000-000000000015")!
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: .empty),
            catalogCommander: FakeCatalogCommander(),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        let result = try await runtime.setVirtualDisplayRunning(
            configID: missingConfigID,
            enabled: false,
            source: .virtualDisplayRowToggle
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(result.status == .failed)
        #expect(commander.disableCallCount == 0)
        #expect(trace.failure?.reason == "config_not_found")
    }
}
