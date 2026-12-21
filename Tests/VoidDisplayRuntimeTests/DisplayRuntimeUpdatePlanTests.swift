@testable import VoidDisplayRuntime
import Foundation
import Testing
import VoidDisplayTestingSupport

@MainActor
struct DisplayRuntimeUpdatePlanTests {
    private let target = UUID()
    private let peer = UUID()
    private let other = UUID()
    private let commander = FakeVirtualDisplayCommander()

    @Test(arguments: [true, false])
    func queuedChangesRecheckPlanAndGenerationBeforeTouchingTarget(replaced: Bool) async throws {
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [201, 202], mainDisplayID: 202))
        catalog.shouldGateSubmitRefresh = true
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configs: [
            (target, 100, 201), (peer, 101, 202)
        ]))
        let nextGeneration = virtualDisplaySnapshot(
            configs: [(target, 100, 201), (peer, 101, 202)], generations: [target: 2]
        )
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, captureIntentCommander: FakeCaptureIntentCommander(),
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let peerLease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: peer),
            kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        commander.updatePlan = .updateModes
        commander.onSetPrimary = { [weak commander] selection in
            catalog.snapshot = catalogSnapshot(displayIDs: [201, 202], mainDisplayID: 201)
            if replaced {
                provider.setSnapshot(nextGeneration)
            } else {
                commander?.updatePlan = .replaceHost
            }
            return .init(actual: selection)
        }
        defer { catalog.refreshes[1].cancel() }
        let primary = Task {
            try await catalog.refreshes[1].observing {
                try await runtime.setPrimary(.independent(target), source: .studio)
            }
        }
        try await catalog.refreshes[1].waitForEntry()
        let edit = editConfigDTO(id: target, displayName: "New primary", serial: 100)
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edit, expectedConfigFingerprint: edit.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        let rebuild = Task { try await runtime.rebuildVirtualDisplay(configID: target, source: .virtualDisplayRowRetry) }
        try await waitUntilRuntime { runtime.activeTransactionTracesByID.count == 3 }
        #expect(commander.plannedUpdates.count == 1)
        #expect(commander.appliedPlans.isEmpty)
        catalog.shouldGateSubmitRefresh = false
        #expect(catalog.refreshes[1].release())
        let primaryResult = try await primary.value
        #expect(primaryResult.succeeded)
        await #expect(throws: DisplayRuntimeUpdatePlanChanged.self) { try await operation.waitForSaveGate() }
        let editResult = try await operation.waitForTerminalResult()
        let rebuildResult = try await rebuild.value
        #expect(editResult.status == .failed)
        #expect(rebuildResult.status == (replaced ? .failed : .completed))
        #expect(commander.rebuildConfigIDs == (replaced ? [] : [target]))
        #expect(commander.plannedUpdates.count == 2)
        #expect(commander.saveConfigForRebuildRequests.isEmpty)
        #expect(commander.appliedPlans.isEmpty)
        #expect(runtime.consumerLease(leaseID: peerLease.id) == peerLease)
        let rejected = runtime.makeSnapshot().transactions.recentTransactions.filter { $0.status == .failed }
        #expect(rejected.count == (replaced ? 2 : 1))
        for trace in rejected {
            #expect(trace.updatePlan == (trace.kind == .virtualDisplayRebuild ? .replaceHost : .updateModes))
            #expect(trace.failure?.reason == "update_plan_changed")
            #expect(trace.persistenceOutcome == .notAttempted)
            #expect(trace.virtualDisplayCommandOutcome == .notAttempted)
            #expect(!trace.phases.contains { $0.phase == .quiescingSessions })
        }
    }

    @Test(arguments: [true, false])
    func registeredFractionalRateKeepsExactIntentAndVerifiesRoundedReadback(keep: Bool) async throws {
        let previous = DisplayRuntimeVirtualDisplayMode(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)
        let desired = DisplayRuntimeVirtualDisplayMode(width: 1600, height: 900, refreshRate: 59.94, enableHiDPI: true)
        let observed = DisplayRuntimeVirtualDisplayMode(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)
        func snapshot(_ mode: DisplayRuntimeVirtualDisplayMode) -> DisplayRuntimeVirtualDisplaySnapshot {
            .init(
                runningConfigIDs: [target], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
                managedDisplays: [.init(
                    configID: target, serialNumber: 31, displayID: 104, isLiveRuntime: true, generation: 2,
                    activeModes: [previous, desired], currentMode: mode
                )], configs: [], restoreFailureConfigIDs: []
            )
        }
        let provider = FakeVirtualDisplayProvider(snapshot: snapshot(previous))
        let runtime = DisplayRuntime(virtualDisplayProvider: provider, virtualDisplayCommander: commander)
        let wrong = try await runtime.applyDisplayChange(
            .mode(configID: target, generation: 2, mode: observed), source: .studio
        )
        #expect(wrong.status == .cancelled)
        let before = snapshot(previous)
        let after = snapshot(observed)
        commander.onApplyChange = { _, _ in
            provider.setSnapshot(after)
            return .init(status: .applied)
        }
        commander.onFinishChange = { _, accepted in
            if !accepted { provider.setSnapshot(before) }
            return .init(status: accepted ? .applied : .restored)
        }
        let change = DisplayRuntimeChange.mode(configID: target, generation: 2, mode: desired)
        let request = Task { try await runtime.applyDisplayChange(change, source: .studio) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let trial = try #require(runtime.activeSafetyNet)
        runtime.decideTrial(id: trial.id, keep: keep)
        let result = try await request.value
        #expect(result.status == (keep ? .applied : .restored))
        #expect(commander.changeRequests == [change])
        #expect(provider.makeVirtualDisplaySnapshot() == (keep ? after : before))
    }

    @Test(arguments: [
        DisplayRuntimeVirtualDisplayUpdatePlan.unchanged, .updateModes, .replaceHost
    ])
    func singleTargetPlanPreservesPeerAndOnlyPausesForReplacement(
        plan: DisplayRuntimeVirtualDisplayUpdatePlan
    ) async throws {
        let catalog = desktopCatalog(catalogSnapshot(displayIDs: [201, 202], mainDisplayID: 201))
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configs: [
            (target, 1201, 201), (peer, 1202, 202)
        ]))
        commander.updatePlan = plan
        let runtime = DisplayRuntime(
            catalogProvider: FakeCatalogProvider(snapshot: catalog),
            virtualDisplayProvider: provider, catalogCommander: FakeCatalogCommander(snapshot: catalog),
            captureIntentCommander: FakeCaptureIntentCommander(), virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let targetLease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: target),
            kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let peerLease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: peer),
            kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let originalPeer = provider.makeVirtualDisplaySnapshot().liveHost(peer)
        let edited = editConfigDTO(id: target, displayName: "Primary", serial: 1201)
        let request = DisplayRuntimeVirtualDisplayEditRebuildRequest(
            editedConfig: edited, expectedConfigFingerprint: edited.fingerprint, source: .editSaveAndRebuild
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(request: request, source: request.source)
        _ = try await operation.waitForSaveGate()
        let terminal = try await operation.waitForTerminalResult()
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(terminal.status == .completed)
        #expect(trace.updatePlan == plan)
        #expect(trace.affectedSurfaces.map(\.configID) == [target])
        #expect(trace.affectedSurfaces.first?.reason == .requestedConfig)
        #expect(commander.plannedUpdates == Array(repeating: request, count: plan == .unchanged ? 2 : 3))
        #expect(commander.saveConfigForRebuildRequests == [request])
        #expect(commander.appliedPlans == (plan == .unchanged ? [] : [plan]))
        #expect(commander.rebuildCallCount == (plan == .replaceHost ? 1 : 0))
        #expect(provider.makeVirtualDisplaySnapshot().liveHost(peer) == originalPeer)
        #expect(runtime.consumerLease(leaseID: peerLease.id) == peerLease)
        if plan == .replaceHost {
            #expect(trace.restoreResults.count == 1)
            #expect(trace.restoreResults.first?.kind == .preview)
            #expect(trace.restoreResults.first?.status == .restored)
            #expect(runtime.consumerLease(leaseID: targetLease.id)?.surfaceEpoch != targetLease.surfaceEpoch)
        } else {
            #expect(trace.pauseIntents.isEmpty)
            #expect(trace.restoreResults.isEmpty)
            #expect(!trace.phases.contains { $0.phase == .quiescingSessions })
            #expect(runtime.consumerLease(leaseID: targetLease.id) == targetLease)
        }
    }

    @Test(arguments: [true, false])
    func refusedPlanAndUnchangedReadbackDoNotRebuild(stale: Bool) async throws {
        commander.updatePlan = stale ? .replaceHost : .updateModes
        if stale { commander.error = DisplayRuntimeUpdatePlanChanged() }
        else { commander.error = CocoaError(.fileReadUnknown) }
        let old = editConfigDTO(id: target, displayName: "Before", serial: 911)
        let edited = editConfigDTO(id: target, displayName: "After", serial: 911)
        commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
            previousConfigForCompensation: old, previousRuntimeConfig: old, savedConfig: edited
        )
        let runtime = DisplayRuntime(
            virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: target, displayID: 91)),
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edited, expectedConfigFingerprint: old.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        let result = try await operation.waitForTerminalResult()
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(result.status == .failed)
        #expect(trace.failure?.reason == (stale ? "update_plan_changed" : "virtual_display_command_failed"))
        #expect(trace.compensation.persistenceOutcome == .rolledBack)
        #expect(trace.compensation.virtualDisplayCommandOutcome == .notAttempted)
        #expect(commander.restoredConfigsAfterFailedEdit == [old])
        #expect(commander.appliedPlans == [commander.updatePlan])
        #expect(commander.restoredRuntimeConfigs.isEmpty)
        #expect(runtime.activeSafetyNet == nil)
    }

    @Test func deletingPrimaryNeverRestartsRunningPeer() async throws {
        let initial = catalogSnapshot(displayIDs: [201, 202], mainDisplayID: 201, virtualOutputs: true)
        let catalog = FakeCatalogProvider(snapshot: initial)
        let refresh = FakeCatalogCommander(snapshot: initial)
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configs: [
            (target, 1201, 201), (peer, 1202, 202)
        ], hasModeReadback: true))
        let remaining = virtualDisplaySnapshot(configs: [(peer, 1202, 202)])
        commander.onDelete = { _ in
            provider.setSnapshot(remaining)
            refresh.snapshot = catalogSnapshot(displayID: 202, isMain: true)
            catalog.setSnapshot(refresh.snapshot)
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: refresh,
            captureIntentCommander: FakeCaptureIntentCommander(), virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: peer),
            kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let result = try await runtime.deleteVirtualDisplay(configID: target, source: .studio)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(result.status == .completed)
        #expect(trace.affectedSurfaces.map(\.configID) == [target])
        #expect(trace.pauseIntents.isEmpty && trace.restoreResults.isEmpty)
        #expect(runtime.consumerLease(leaseID: lease.id) == lease)
        #expect(runtime.makeSnapshot().virtualDisplay == remaining)
        #expect(commander.appliedPlans.isEmpty)
    }

    @Test func targetChangedAfterSaveIsNotReplacedByEarlierEdit() async throws {
        let previous = editConfigDTO(id: target, displayName: "Before", serial: 121)
        let edited = editConfigDTO(id: target, displayName: "After", serial: 121)
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configs: [(target, 121, 81)]))
        let replacement = virtualDisplaySnapshot(configs: [(target, 121, 82)])
        commander.onSaveConfigForRebuild = { _ in provider.setSnapshot(replacement) }
        commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
            previousConfigForCompensation: previous, previousRuntimeConfig: previous, savedConfig: edited
        )
        let runtime = DisplayRuntime(
            virtualDisplayProvider: provider, virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edited, expectedConfigFingerprint: previous.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        let terminal = try await operation.waitForTerminalResult()
        #expect(terminal.status == .failed)
        #expect(commander.appliedPlans.isEmpty)
        #expect(commander.restoredConfigsAfterFailedEdit == [previous])
        #expect(commander.restoredRuntimeConfigs.isEmpty)
        #expect(runtime.makeSnapshot().virtualDisplay == replacement)
    }

    @Test(arguments: [false, true])
    func replacementDuringQuiesceRejectsEditAndExplicitRebuild(edit: Bool) async throws {
        let initial = virtualDisplaySnapshot(configs: [(target, 100, 310), (peer, 101, 311)])
        let newHost = virtualDisplaySnapshot(
            configs: [(target, 100, 310), (peer, 101, 311)], generations: [target: 2]
        )
        let provider = FakeVirtualDisplayProvider(snapshot: initial)
        let capture = FakeCaptureIntentCommander { intent in
            if intent.reason == .transactionQuiesce { provider.setSnapshot(newHost) }
            return .applied(revision: intent.revision)
        }
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [310, 311], mainDisplayID: 310))
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog,
            captureIntentCommander: capture, virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let lease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: target),
            kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let previous = editConfigDTO(id: target, displayName: "Before", serial: 100)
        commander.activeConfigs[target] = previous
        if edit {
            let edited = editConfigDTO(id: target, displayName: "After", serial: 100)
            commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
                previousConfigForCompensation: previous, previousRuntimeConfig: previous, savedConfig: edited
            )
            let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
                request: .init(editedConfig: edited, expectedConfigFingerprint: previous.fingerprint, source: .editSaveAndRebuild),
                source: .editSaveAndRebuild
            )
            let result = try await operation.waitForTerminalResult()
            #expect(result.status == .failed)
        } else {
            await #expect(throws: DisplayRuntimeUpdatePlanChanged.self) {
                try await runtime.rebuildVirtualDisplay(configID: target, source: .virtualDisplayRowRetry)
            }
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.failure?.reason == "update_plan_changed")
        #expect(commander.restoredConfigsAfterFailedEdit == (edit ? [previous] : []))
        #expect(commander.rebuildConfigIDs.isEmpty)
        #expect(commander.appliedPlans.isEmpty)
        #expect(commander.restoredRuntimeConfigs.isEmpty)
        #expect(runtime.makeSnapshot().virtualDisplay == newHost)
        #expect(runtime.consumerLease(leaseID: lease.id)?.state == .attached)
        #expect(runtime.activeSafetyNet == nil)
    }

    @Test(arguments: [true, false])
    func failedPrimaryRebuildPreservesPeersAndReportsOnlyFailedRecovery(failRecovery: Bool) async throws {
        let initial = [
            target: editConfigDTO(id: target, displayName: "Primary", serial: 100),
            peer: editConfigDTO(id: peer, displayName: "Active", serial: 101),
            other: editConfigDTO(id: other, displayName: "Preview", serial: 102)
        ]
        commander.activeConfigs = initial
        commander.onRebuild = { [weak commander] id in commander?.activeConfigs[id] = nil }
        commander.scriptedRebuildErrors = [
            CocoaError(.fileReadUnknown), failRecovery ? CocoaError(.fileReadCorruptFile) : nil
        ]
        let preferred = target
        commander.onRestorePrimary = { _ in .init(actual: .independent(preferred)) }
        let hosts = virtualDisplaySnapshot(
            configs: [(target, 100, 310), (peer, 101, 311), (other, 102, 312)],
            preferredPrimary: .independent(preferred)
        )
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [310, 311, 312], mainDisplayID: 310))
        let capture = FakeCaptureIntentCommander()
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: hosts),
            catalogCommander: catalog, captureIntentCommander: capture,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let preview = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: other),
            kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let share = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: peer),
            kind: .lanWebView, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let before = capture.intents
        if failRecovery {
            let result = try await runtime.rebuildVirtualDisplay(configID: target, source: .virtualDisplayRowRetry)
            #expect(result.status == .recoveryFailed)
        } else {
            await #expect(throws: CocoaError.self) {
                try await runtime.rebuildVirtualDisplay(configID: target, source: .virtualDisplayRowRetry)
            }
        }
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.status == (failRecovery ? .recoveryFailed : .failed))
        #expect(trace.failure?.underlyingCode == CocoaError.fileReadUnknown.rawValue)
        #expect(trace.failure?.reason == "virtual_display_command_failed")
        #expect(commander.primaryRestores == (failRecovery ? [] : [preferred]))
        #expect(trace.primaryResult?.actual == (failRecovery ? nil : .independent(preferred)))
        #expect(trace.affectedSurfaces.map(\.configID) == [target])
        #expect(trace.updatePlan == .replaceHost)
        #expect(trace.compensation.status == (failRecovery ? .degraded : .completed))
        #expect(trace.compensation.failedRestoreCount == (failRecovery ? 1 : 0))
        #expect(trace.compensation.unrestoredHostIDs == (failRecovery ? [target] : []))
        #expect(commander.rebuildConfigIDs == [target, target])
        #expect(commander.restoredRuntimeConfigs.map(\.id) == [target])
        #expect(commander.activeConfigs[peer] == initial[peer])
        #expect(commander.activeConfigs[other] == initial[other])
        #expect(commander.activeConfigs[target] == (failRecovery ? nil : initial[target]))
        #expect(runtime.makeSnapshot().virtualDisplay.liveHost(peer) == hosts.liveHost(peer))
        #expect(runtime.makeSnapshot().virtualDisplay.liveHost(other) == hosts.liveHost(other))
        #expect(capture.intents == before)
        #expect(runtime.consumerLease(leaseID: share.id) == share)
        #expect(runtime.consumerLease(leaseID: preview.id) == preview)
        #expect(runtime.activeSafetyNet == nil)
    }

    @Test func editRevertDoesNotOverwriteNewHostDuringStorageRollback() async throws {
        let previous = editConfigDTO(id: target, displayName: "Before", serial: 100)
        let edited = editConfigDTO(id: target, displayName: "Trial", serial: 100)
        let initial = virtualDisplaySnapshot(configs: [(target, 100, 310)])
        let newHost = virtualDisplaySnapshot(configs: [(target, 100, 310)], generations: [target: 2])
        let provider = FakeVirtualDisplayProvider(snapshot: initial)
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayID: 310, isMain: true))
        commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
            previousConfigForCompensation: previous, previousRuntimeConfig: previous, savedConfig: edited
        )
        commander.onRestoreConfigAfterFailedEdit = { _ in provider.setSnapshot(newHost) }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edited, expectedConfigFingerprint: previous.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let trial = try #require(runtime.activeSafetyNet)
        runtime.decideTrial(id: trial.id, keep: false)
        let result = try await operation.waitForTerminalResult()
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(result.status == .recoveryFailed)
        #expect(trace.compensation.unrestoredHostIDs == [target])
        #expect(commander.restoredConfigsAfterFailedEdit == [previous])
        #expect(commander.restoredRuntimeConfigs.isEmpty)
        #expect(runtime.makeSnapshot().virtualDisplay == newHost)
    }

    @Test(arguments: [true, false])
    func editTrialRevertsOnlyTargetAndRestoresPreferredPrimaryIfReplaced(preferredTarget: Bool) async throws {
        let previous = editConfigDTO(id: target, displayName: "Active", serial: 100)
        let pending = editConfigDTO(id: target, displayName: "Unapplied", serial: 100)
        let initial = [target: previous, peer: editConfigDTO(id: peer, displayName: "Peer", serial: 101)]
        let replacement = editConfigDTO(id: target, displayName: "Trial", serial: 100)
        let preferred = preferredTarget ? target : peer
        let configs: [(UUID, UInt32, DisplayRuntimeDisplayID)] = [(target, 100, 310), (peer, 101, 311)]
        let original = virtualDisplaySnapshot(configs: configs, preferredPrimary: .independent(preferred))
        let trialHost = virtualDisplaySnapshot(
            configs: configs, preferredPrimary: .independent(preferred), generations: [target: 2]
        )
        let restored = virtualDisplaySnapshot(
            configs: configs, preferredPrimary: .independent(preferred), generations: [target: 3]
        )
        let provider = FakeVirtualDisplayProvider(snapshot: original)
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [310, 311], mainDisplayID: preferredTarget ? 310 : 311))
        commander.activeConfigs = initial
        commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
            previousConfigForCompensation: pending, previousRuntimeConfig: previous, savedConfig: replacement
        )
        commander.onApplyPlan = { [weak commander] _ in
            commander?.activeConfigs[replacement.id] = replacement
            provider.setSnapshot(trialHost)
            catalog.snapshot = catalogSnapshot(displayIDs: [310, 311], mainDisplayID: 311)
        }
        commander.onRestoreHost = { _ in
            provider.setSnapshot(restored)
            catalog.snapshot = catalogSnapshot(displayIDs: [310, 311], mainDisplayID: 311)
        }
        commander.onRestorePrimary = { id in
            #expect(id == preferred)
            catalog.snapshot = catalogSnapshot(displayIDs: [310, 311], mainDisplayID: 310)
            return .init(actual: .independent(preferred))
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, captureIntentCommander: FakeCaptureIntentCommander(),
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let peerLease = await attachConsumerForTesting(
            runtime, surfaceIdentity: .managedVirtualDisplay(configID: peer),
            kind: .preview, owner: .init(source: .runtimeTest), demand: runtimeConsumerDemand()
        )
        let handle = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: replacement, expectedConfigFingerprint: pending.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let trial = try #require(runtime.activeSafetyNet)
        #expect(trial.target == .independent(target))
        #expect(trial.kind == .virtualDisplayEditRebuild)
        #expect(commander.activeConfigs[target] == replacement)
        #expect(commander.primaryRestores == (preferredTarget ? [target] : []))
        #expect(catalog.snapshot.topologySignature.first(where: \.isMain)?.displayID == (preferredTarget ? 310 : 311))
        #expect(runtime.consumerLease(leaseID: peerLease.id) == peerLease)
        runtime.decideTrial(id: trial.id, keep: false)
        let result = try await handle.waitForTerminalResult()
        #expect(result.status == .restored)
        #expect(commander.restoredRuntimeConfigs == [previous])
        #expect(commander.restoredConfigsAfterFailedEdit == [pending])
        #expect(commander.activeConfigs == initial)
        #expect(commander.primaryRestores == (preferredTarget ? [target, target] : []))
        #expect(catalog.snapshot.topologySignature.first(where: \.isMain)?.displayID == (preferredTarget ? 310 : 311))
        #expect(runtime.makeSnapshot().transactions.recentTransactions.first?.primaryResult?.actual ==
            (preferredTarget ? .independent(target) : nil))
        #expect(runtime.makeSnapshot().virtualDisplay == restored)
        #expect(runtime.consumerLease(leaseID: peerLease.id) == peerLease)
        #expect(runtime.activeSafetyNet == nil)
    }
}
