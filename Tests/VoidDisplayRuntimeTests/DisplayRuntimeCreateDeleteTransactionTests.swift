@testable import VoidDisplayFoundation
@testable import VoidDisplayObservability
@testable import VoidDisplayRuntime
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct DisplayRuntimeCreateDeleteTransactionTests {
    @Test func createOnlyCompletesWithoutTopologyWait() async throws {
        let commander = FakeVirtualDisplayCommander()
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: .empty)
        commander.createResult = createCommandResult(createdConfigID: id, serialNumber: 3, runtimeCreationOutcome: .notAttempted)
        commander.onCreate = { request in
            provider.setSnapshot(disabledVirtualDisplaySnapshot(configID: id, serial: 3, restoreOnLogin: request.restoreOnLogin))
        }
        let runtime = DisplayRuntime(virtualDisplayProvider: provider, virtualDisplayCommander: commander)
        let request = DisplayRuntimeVirtualDisplayCreateRequest(
            displayName: "Offline", serialNumber: 3, physicalWidthMillimeters: 600, physicalHeightMillimeters: 340,
            maximumPixelWidth: 1920, maximumPixelHeight: 1080,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            enableImmediately: false, restoreOnLogin: true, source: .createVirtualDisplaySheet
        )
        let result = try await runtime.createVirtualDisplay(request: request, source: .createVirtualDisplaySheet)
        #expect(commander.createRequests == [request])
        #expect(result.status == .completed)
        #expect(result.persistenceOutcome == .saved)
        #expect(result.runtimeCreationOutcome == .notAttempted)
        #expect(result.topologyStabilityResult == nil)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.createdConfigEvidence?.restoreOnLogin == true)
        #expect(!trace.phases.contains { $0.phase == .waitingForTopology })
    }

    @Test(arguments: [false, true], [false, true])
    func createSeparatesCurrentRunAndLoginRestore(enable: Bool, restore: Bool) async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: .empty)
        let commander = FakeVirtualDisplayCommander()
        commander.createResult = createCommandResult(
            createdConfigID: id, serialNumber: 9430, runtimeCreationOutcome: enable ? .succeeded : .notAttempted,
            restoreOnLogin: restore
        )
        commander.onCreate = { request in
            provider.setSnapshot(request.enableImmediately
                ? runningVirtualDisplaySnapshot(configID: id, serial: 9430, displayID: 73, restoreOnLogin: request.restoreOnLogin)
                : disabledVirtualDisplaySnapshot(configID: id, serial: 9430, restoreOnLogin: request.restoreOnLogin)
            )
        }
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayID: 73, isMain: false))
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let request = DisplayRuntimeVirtualDisplayCreateRequest(
            displayName: "Portable", serialNumber: 9430, physicalWidthMillimeters: 310, physicalHeightMillimeters: 174,
            maximumPixelWidth: 1920, maximumPixelHeight: 1080,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            enableImmediately: enable, restoreOnLogin: restore, source: .createVirtualDisplaySheet
        )
        let result = try await runtime.createVirtualDisplay(request: request, source: .createVirtualDisplaySheet)
        let snapshot = runtime.makeSnapshot()
        #expect(result.status == .completed)
        #expect(snapshot.virtualDisplay.runningConfigIDs.contains(id) == enable)
        #expect(snapshot.virtualDisplay.configs.first?.restoreOnLogin == restore)
        #expect(snapshot.transactions.recentTransactions.first?.createdConfigEvidence?.restoreOnLogin == restore)
        #expect((result.topologyStabilityResult != nil) == enable)
    }

    @Test func deleteCannotClaimSuccessWhileConfigRemains() async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: disabledVirtualDisplaySnapshot(configID: id, serial: 9431))
        let runtime = DisplayRuntime(virtualDisplayProvider: provider, virtualDisplayCommander: FakeVirtualDisplayCommander())
        let result = try await runtime.deleteVirtualDisplay(configID: id, source: .deleteVirtualDisplayConfirmation)
        #expect(result.status == .failed)
        #expect(runtime.makeSnapshot().transactions.recentTransactions.first?.failure?.reason == "delete_state_mismatch")
    }

    @Test func createTransactionRecordsCommandFactsAndRedactsDisplayName() async throws {
        let createdConfigID = UUID()
        let virtualDisplayProvider = FakeVirtualDisplayProvider(snapshot: .empty)
        let initialCatalog = catalogSnapshot(displayIDs: [], mainDisplayID: nil)
        let catalogProvider = FakeCatalogProvider(snapshot: initialCatalog)
        let catalogCommander = FakeCatalogCommander(snapshot: initialCatalog)
        let commander = FakeVirtualDisplayCommander()
        commander.createResult = createCommandResult(
            createdConfigID: createdConfigID,
            serialNumber: 9401
        )
        commander.onCreate = { _ in
            let createdCatalog = catalogSnapshot(displayIDs: [77], mainDisplayID: 77)
            virtualDisplayProvider.setSnapshot(virtualDisplaySnapshot(configID: createdConfigID, displayID: 77))
            catalogProvider.setSnapshot(createdCatalog)
            catalogCommander.snapshot = createdCatalog
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalogProvider,
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: catalogCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        let result = try await runtime.createVirtualDisplay(
            request: createRequest(displayName: "Secret Display", serialNumber: 9401),
            source: .createVirtualDisplaySheet
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        let encodedTrace = String(
            data: try JSONEncoder().encode(trace),
            encoding: .utf8
        ) ?? ""

        #expect(result.status == .completed)
        #expect(result.createdConfigID == createdConfigID)
        #expect(result.runtimeCreationOutcome == .succeeded)
        #expect(trace.kind == .virtualDisplayCreate)
        #expect(trace.source == .createVirtualDisplaySheet)
        #expect(trace.createdConfigID == createdConfigID)
        #expect(trace.createdConfigEvidence?.serialNumber == 9401)
        #expect(trace.persistenceOutcome == .saved)
        #expect(trace.runtimeCreationOutcome == .succeeded)
        #expect(encodedTrace.contains("Secret Display") == false)
    }
    @Test func createRuntimeCreationFailureWithRollbackFailureRecordsRecoveryFailure() async throws {
        let createdConfigID = UUID()
        let failedResult = createCommandResult(
            createdConfigID: createdConfigID,
            serialNumber: 9402,
            persistenceOutcome: .rollbackFailed,
            runtimeCreationOutcome: .failed,
            rollbackOutcome: .rollbackFailed
        )
        let commander = FakeVirtualDisplayCommander()
        commander.createError = DisplayRuntimeVirtualDisplayCreateCommandError(
            reason: "persistenceRecoveryFailed",
            result: failedResult
        )
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalogSnapshot(displayIDs: [], mainDisplayID: nil)),
            virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: .empty),
            catalogCommander: FakeCatalogCommander(),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        await #expect(throws: DisplayRuntimeVirtualDisplayCreateCommandError.self) {
            _ = try await runtime.createVirtualDisplay(
                request: createRequest(displayName: "Rollback Failure", serialNumber: 9402),
                source: .createVirtualDisplaySheet
            )
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.status == .failed)
        #expect(trace.failure?.reason == "persistenceRecoveryFailed")
        #expect(trace.persistenceOutcome == .rollbackFailed)
        #expect(trace.runtimeCreationOutcome == .failed)
        #expect(trace.rollbackOutcome == .rollbackFailed)
    }
    @Test func createTopologyUnprovableAfterCommandSuccessCompletesWithRecoveryFailures() async throws {
        let createdConfigID = UUID()
        let catalogProvider = FakeCatalogProvider(
            snapshot: .init(
                hasScreenCapturePermission: false,
                lastPreflightPermission: false,
                lastRequestPermission: nil,
                isLoadingDisplays: false,
                hasLoadError: false,
                lastLoadError: nil,
                loadedDisplays: [],
                topologySignature: []
            )
        )
        let virtualDisplayProvider = FakeVirtualDisplayProvider(snapshot: .empty)
        let deniedCatalog = catalogProvider.makeCatalogSnapshot()
        let commander = FakeVirtualDisplayCommander()
        commander.createResult = createCommandResult(
            createdConfigID: createdConfigID,
            serialNumber: 9403
        )
        commander.onCreate = { _ in
            virtualDisplayProvider.setSnapshot(virtualDisplaySnapshot(configID: createdConfigID, displayID: 78))
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalogProvider,
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: FakeCatalogCommander(snapshot: deniedCatalog),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        let result = try await runtime.createVirtualDisplay(
            request: createRequest(displayName: "Permission Hidden", serialNumber: 9403),
            source: .createVirtualDisplaySheet
        )

        #expect(result.status == .completedWithRecoveryFailures)
        #expect(result.runtimeCreationOutcome == .succeeded)
        #expect(result.topologyStabilityResult?.status == .unprovableDueToPermission)
    }
    @Test func deleteTransactionQuiescesBeforeCommandAndSkipsDeletedTargetRestore() async throws {
        let configID = UUID()
        let displayID: DisplayRuntimeDisplayID = 88
        let recorder = RuntimeOperationRecorder()
        let virtualDisplayProvider = FakeVirtualDisplayProvider(
            snapshot: virtualDisplaySnapshot(configID: configID, displayID: displayID)
        )
        let catalogProvider = FakeCatalogProvider(
            snapshot: desktopCatalog(catalogSnapshot(displayIDs: [displayID], mainDisplayID: displayID))
        )
        let catalogCommander = FakeCatalogCommander(
            snapshot: catalogProvider.makeCatalogSnapshot(),
            recorder: recorder,
        )
        let commander = FakeVirtualDisplayCommander(recorder: recorder)
        commander.onDelete = { _ in
            let deletedCatalog = catalogSnapshot(displayIDs: [], mainDisplayID: nil)
            virtualDisplayProvider.setSnapshot(.empty)
            catalogProvider.setSnapshot(deletedCatalog)
            catalogCommander.snapshot = deletedCatalog
        }
        let captureIntentCommander = FakeCaptureIntentCommander(recorder: recorder)
        let runtime = DisplayRuntime(
            catalogProvider: catalogProvider,
            captureProvider: FakeCaptureProvider(snapshot: previewCaptureSnapshot(displayID: displayID, capturesCursor: true)),
            sharingProvider: FakeSharingProvider(snapshot: activeSharingSnapshot(displayID: displayID)),
            virtualDisplayProvider: virtualDisplayProvider,
            catalogCommander: catalogCommander,
            sharingCommander: FakeSharingCommander(recorder: recorder),
            captureIntentCommander: captureIntentCommander,
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let surfaceIdentity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        _ = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: surfaceIdentity,
            kind: .preview,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand(capturesCursor: true)
        )
        _ = await attachConsumerForTesting(
            runtime,
            surfaceIdentity: surfaceIdentity,
            kind: .lanWebView,
            owner: .init(source: .runtimeTest),
            demand: runtimeConsumerDemand()
        )
        recorder.events.removeAll()

        let result = try await runtime.deleteVirtualDisplay(
            configID: configID,
            source: .deleteVirtualDisplayConfirmation
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(result.status == .completed)
        #expect(result.targetWasRunning)
        #expect(result.runtimeTrackingClearOutcome == .cleared)
        #expect(trace.kind == .virtualDisplayDelete)
        #expect(trace.source == .deleteVirtualDisplayConfirmation)
        #expect(trace.targetConfigID == configID)
        #expect(trace.restoreResults.allSatisfy { $0.failureReason == "target_deleted" })
        let deleteIndex = try #require(recorder.events.firstIndex(of: "delete:\(configID.uuidString)"))
        let lanDrainIndex = try #require(recorder.events.firstIndex(of: "applyLAN:drain"))
        let previewDrainIndex = try #require(recorder.events.firstIndex(of: "applyPreview:drain"))
        #expect(lanDrainIndex < deleteIndex)
        #expect(previewDrainIndex < deleteIndex)
    }
    @Test func deleteMissingConfigRecordsFailedTraceWithoutCommand() async throws {
        let missingID = UUID()
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: .empty),
            catalogCommander: FakeCatalogCommander(),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        let result = try await runtime.deleteVirtualDisplay(
            configID: missingID,
            source: .deleteVirtualDisplayConfirmation
        )
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)

        #expect(result.status == .failed)
        #expect(trace.failure?.reason == "config_not_found")
        #expect(trace.targetConfigID == missingID)
        #expect(trace.virtualDisplayCommandOutcome == .notAttempted)
        #expect(commander.deleteCallCount == 0)
    }
    @Test func deleteCommandFailureDoesNotMapMissingConfigToSuccess() async throws {
        let configID = UUID()
        let failedResult = deleteCommandResult(
            configID: configID,
            persistenceOutcome: .notAttempted,
            virtualDisplayCommandOutcome: .failed,
            runtimeTrackingClearOutcome: .notAttempted
        )
        let commander = FakeVirtualDisplayCommander()
        commander.deleteError = DisplayRuntimeVirtualDisplayDeleteCommandError(
            reason: "config_not_found",
            result: failedResult
        )
        let runtime = DisplayRuntime(
            virtualDisplayProvider: FakeVirtualDisplayProvider(
                snapshot: disabledVirtualDisplaySnapshot(configID: configID, serial: 9404)
            ),
            catalogCommander: FakeCatalogCommander(),
            virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )

        await #expect(throws: DisplayRuntimeVirtualDisplayDeleteCommandError.self) {
            _ = try await runtime.deleteVirtualDisplay(
                configID: configID,
                source: .deleteVirtualDisplayConfirmation
            )
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.status == .failed)
        #expect(trace.failure?.reason == "config_not_found")
        #expect(trace.persistenceOutcome == .notAttempted)
        #expect(trace.runtimeTrackingClearOutcome == .notAttempted)
    }
}
