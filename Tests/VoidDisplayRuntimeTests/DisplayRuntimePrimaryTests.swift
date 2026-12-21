import Foundation
import Testing
import VoidDisplayTestingSupport
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimePrimaryTests {
    @Test func stalePhysicalConnectionCannotActOnReusedNumber() async throws {
        let old = UUID(), replacement = UUID()
        let catalog = FakeCatalogCommander(snapshot: panel(old))
        catalog.shouldGateSubmitRefresh = true
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            catalogProvider: catalog, catalogCommander: catalog, virtualDisplayCommander: commander
        )
        defer { catalog.refreshes[1].cancel() }
        let request = Task {
            try await catalog.refreshes[1].observing {
                try await runtime.setPrimary(.physical(old), source: .studio)
            }
        }
        try await catalog.refreshes[1].waitForEntry()
        catalog.snapshot = panel(replacement)
        catalog.shouldGateSubmitRefresh = false
        #expect(catalog.refreshes[1].release())
        let outcome = try await request.value
        #expect(outcome.failure == .unavailable)
        #expect(commander.primaryRequests.isEmpty)
        let next = try await runtime.setPrimary(.physical(replacement), source: .menuBar)
        #expect(next.actual == .physical(replacement))
        #expect(commander.primaryRequests == [.physical(replacement)])
        #expect(catalog.requestPermissionCallCount == 0)
    }

    @Test func primarySelectionRunsAfterPendingEnableAndRecordsRollbackReadback() async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: disabledVirtualDisplaySnapshot(configID: id, serial: 700))
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayID: 70, isMain: false))
        catalog.shouldGateSubmitRefresh = true
        let commander = FakeVirtualDisplayCommander()
        commander.onEnable = { key in
            provider.setSnapshot(runningVirtualDisplaySnapshot(configID: key, serial: 700, displayID: 70, restoreOnLogin: false))
        }
        let original = DisplayRuntimePrimaryTarget.physical(UUID())
        commander.onSetPrimary = { target in
            #expect(target == .independent(id))
            #expect(provider.makeVirtualDisplaySnapshot().runningConfigIDs == [id])
            return .init(failure: .persistenceFailed, compensation: .completed, actual: original, persistence: .failed)
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        defer { catalog.refreshes[1].cancel() }
        let enable = Task {
            try await catalog.refreshes[1].observing {
                try await runtime.setVirtualDisplayRunning(configID: id, enabled: true, source: .studio)
            }
        }
        try await catalog.refreshes[1].waitForEntry()
        let select = Task { try await runtime.setPrimary(.independent(id), source: .menuBar) }
        _ = try await activeTransactionIDs(runtime, count: 2)
        #expect(commander.primaryRequests.isEmpty)
        catalog.shouldGateSubmitRefresh = false
        #expect(catalog.refreshes[1].release())
        let enabled = try await enable.value
        #expect(enabled.isRunning == true)
        let result = try await select.value
        #expect(!result.succeeded)
        #expect(result.actual == original)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.kind == .setPrimary)
        #expect(trace.source == .menuBar)
        #expect(trace.status == .failed)
        #expect(trace.primaryTarget == .independent(id))
        #expect(trace.primaryResult == result)
        #expect(trace.compensation.status == .completed)
        #expect(trace.persistenceOutcome == .failed)
        #expect(trace.preSnapshotEvidence?.runningConfigIDs == [id])
        #expect(trace.postSnapshotEvidence?.runningConfigIDs == [id])
        #expect(trace.pauseIntents.isEmpty)
    }

    @Test func enhancedPanelResolvesItsActiveSourceWithoutExposingCompanionAsTarget() async throws {
        let connection = UUID(), companion = UUID()
        let catalog = FakeCatalogCommander(snapshot: .init(
            hasScreenCapturePermission: false, lastPreflightPermission: false, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil, loadedDisplays: [],
            topologySignature: [
                .init(displayID: 71, isMain: false, pixelWidth: 1920, pixelHeight: 1080, refreshRateMilliHertz: 60_000,
                      mirrorsDisplayID: 70, hardwareFormFactor: .externalMonitor, connectionID: connection, isActive: false),
                .init(displayID: 70, isMain: true, pixelWidth: 3200, pixelHeight: 1800, refreshRateMilliHertz: 60_000,
                      mirrorsDisplayID: nil, hardwareFormFactor: .virtualCanvas, isActive: true)
            ]
        ))
        let provider = FakeVirtualDisplayProvider(snapshot: .init(
            runningConfigIDs: [companion], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [.init(configID: companion, serialNumber: 700, displayID: 70, isLiveRuntime: true,
                                    isCompanion: true, companionTargetDisplayID: 71, companionConnectionID: connection)],
            configs: [], restoreFailureConfigIDs: []
        ))
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog, virtualDisplayCommander: commander
        )
        #expect(!runtime.makeSnapshot().isHeadlessEnvironment)
        let result = try await runtime.setPrimary(.physical(connection), source: .studio)
        #expect(result.actual == .physical(connection))
        #expect(commander.primaryRequests == [.physical(connection)])
        provider.setSnapshot(.empty)
        #expect(runtime.makeSnapshot().isHeadlessEnvironment)
        #expect(!runtime.makeSnapshot().canSelectPrimary(.physical(connection)))
    }

    @Test func companionCannotBeSelectedAsIndependentOutput() async throws {
        let id = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: .init(
            runningConfigIDs: [id], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [.init(configID: id, serialNumber: 700, displayID: 70, isLiveRuntime: true,
                                    isCompanion: true, companionTargetDisplayID: 71)],
            configs: [], restoreFailureConfigIDs: []
        ))
        let commander = FakeVirtualDisplayCommander()
        let runtime = DisplayRuntime(virtualDisplayProvider: provider, virtualDisplayCommander: commander)
        let result = try await runtime.setPrimary(.independent(id), source: .studio)
        #expect(result.failure == .unavailable)
        #expect(commander.primaryRequests.isEmpty)
    }

    @Test(arguments: [false, true])
    func startupResolvesPhysicalPreferenceOnceEvenWithoutSelectedConfigurations(rejected: Bool) async {
        let connection = UUID()
        let catalog = FakeCatalogCommander(snapshot: panel(connection))
        let provider = FakeVirtualDisplayProvider(snapshot: .init(
            runningConfigIDs: [], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [], configs: [], restoreFailureConfigIDs: [], preferredPrimary: .physical("test-panel")
        ))
        let commander = FakeVirtualDisplayCommander()
        commander.onRestorePrimary = { _ in
            rejected ? .init(failure: .systemRejected) : .init(actual: .physical(connection))
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog,
            virtualDisplayCommander: commander, startupRestoreCommander: commander
        )
        let initial = await runtime.restoreStartupVirtualDisplays()
        let repeated = await runtime.restoreStartupVirtualDisplays()
        #expect(initial.status == (rejected ? .completedWithFailures : .succeededNoOp))
        #expect(repeated.status == initial.status)
        #expect(commander.primaryRestores == [nil])
        #expect(commander.primaryRequests.isEmpty)
        #expect(commander.startupRestoreCallCount == 0)
        let trace = runtime.makeSnapshot().transactions.recentTransactions.first
        #expect(trace?.primaryResult?.actual == (rejected ? nil : .physical(connection)))
        #expect(trace?.status == (rejected ? .completedWithRecoveryFailures : .completed))
        #expect(trace?.compensation.failedRestoreCount == (rejected ? 1 : 0))
        #expect(trace?.phases.contains { $0.phase == .settingPrimary } == true)
    }

    @Test(arguments: [false, true])
    func startupRestoresPreferenceOnlyOnceAfterAllSelectedHosts(rejected: Bool) async {
        let first = UUID(), second = UUID()
        let outputs = virtualDisplaySnapshot(configs: [(first, 700, 70), (second, 710, 71)])
        let provider = FakeVirtualDisplayProvider(snapshot: .init(
            runningConfigIDs: [], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [], configs: outputs.configs, restoreFailureConfigIDs: [],
            preferredPrimary: .independent(first)
        ))
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [70, 71], mainDisplayID: 71))
        let commander = FakeVirtualDisplayCommander()
        commander.startupConfigLoadResult = .succeeded(configs: [
            startupRestoreConfig(id: first, serial: 700), startupRestoreConfig(id: second, serial: 710)
        ])
        commander.onStartupRestore = { request in
            let active = outputs.managedDisplays.filter { $0.configID == first || request.configID == second }
            provider.setSnapshot(.init(
                runningConfigIDs: active.map(\.configID), configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
                managedDisplays: active, configs: outputs.configs, restoreFailureConfigIDs: [],
                preferredPrimary: .independent(first)
            ))
        }
        commander.onRestorePrimary = { [unowned commander] _ in
            #expect(commander.startupRestoreRequests.map(\.configID) == [first, second])
            #expect(provider.makeVirtualDisplaySnapshot().runningConfigIDs.count == 2)
            return rejected ? .init(failure: .readbackMismatch, actual: .independent(second)) : .init(actual: .independent(first))
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog,
            virtualDisplayCommander: commander, startupRestoreCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let result = await runtime.restoreStartupVirtualDisplays()
        #expect(result.status == (rejected ? .completedWithFailures : .succeeded))
        #expect(result.configResults.allSatisfy { $0.status == .restored })
        #expect(commander.primaryRestores == [nil])
        let trace = runtime.makeSnapshot().transactions.recentTransactions.first
        #expect(trace?.primaryResult?.actual == .independent(rejected ? second : first))
        #expect(trace?.compensation.failureReason == (rejected ? "primary_restore_readbackMismatch" : nil))
    }

    @Test func preferredIndependentRebuildHonorsSubsequentSelectionAndDoesNotHideDrift() async throws {
        let id = UUID(), peer = UUID()
        let connected = virtualDisplaySnapshot(configs: [(id, 700, 70), (peer, 710, 71)])
        func selected(_ preference: UUID) -> DisplayRuntimeVirtualDisplaySnapshot {
            .init(runningConfigIDs: connected.runningConfigIDs, configStoreHasLoadFailure: false,
                  configStoreHasDiagnostics: false, managedDisplays: connected.managedDisplays,
                  configs: connected.configs, restoreFailureConfigIDs: [], preferredPrimary: .independent(preference))
        }
        let provider = FakeVirtualDisplayProvider(snapshot: selected(id))
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [70, 71], mainDisplayID: 71))
        let commander = FakeVirtualDisplayCommander()
        commander.onRestorePrimary = { _ in .init(failure: .systemRejected, actual: .independent(peer)) }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider, catalogCommander: catalog,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let result = try await runtime.rebuildVirtualDisplay(configID: id, source: .studio)
        #expect(result.virtualDisplayCommandSucceeded)
        #expect(result.status == .completedWithRecoveryFailures)
        #expect(commander.primaryRestores == [id])
        let snapshot = runtime.makeSnapshot()
        #expect(snapshot.latestFailure?.code == "primary_restore_systemRejected")
        #expect(snapshot.transactions.recentTransactions.first?.primaryResult?.actual == .independent(peer))
        #expect(snapshot.transactions.recentTransactions.first?.compensation.status == .degraded)
        #expect(snapshot.transactions.recentTransactions.first?.compensation.failedRestoreCount == 1)
        provider.setSnapshot(selected(peer))
        try await runtime.rebuildVirtualDisplay(configID: id, source: .menuBar)
        #expect(commander.primaryRestores == [id])
        #expect(runtime.makeSnapshot().virtualDisplay.preferredPrimary == .independent(peer))
    }

    @Test(arguments: ["undo", "failedApply", "keep"])
    func rejectedPrimaryRestorationDoesNotHideBehindSuccessfulHostRecovery(path: String) async throws {
        let id = UUID(), peer = UUID()
        let original = editConfigDTO(id: id, displayName: "Original", serial: 9001)
        let edited = editConfigDTO(id: id, displayName: "Changed", serial: 9001)
        func state(_ generation: UInt64) -> DisplayRuntimeVirtualDisplaySnapshot {
            virtualDisplaySnapshot(
                configs: [(id, 9001, 72), (peer, 9002, 73)], preferredPrimary: .independent(id),
                generations: [id: generation], hasModeReadback: true
            )
        }
        let commander = FakeVirtualDisplayCommander()
        let provider = FakeVirtualDisplayProvider(snapshot: state(1))
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [72, 73], mainDisplayID: 72))
        commander.activeConfigs[id] = original
        commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
            previousConfigForCompensation: original, previousRuntimeConfig: original,
            previousMode: state(1).liveHost(id)?.currentMode, savedConfig: edited
        )
        if path == "failedApply" { commander.scriptedRebuildErrors = [CocoaError(.fileReadUnknown), nil] }
        commander.onApplyPlan = { [unowned commander] _ in
            commander.activeConfigs[id] = edited
            provider.setSnapshot(state(2))
        }
        commander.onRestoreHost = { _ in provider.setSnapshot(state(3)) }
        commander.onRestorePrimary = { [unowned commander] _ in
            if path == "undo" && commander.restoredRuntimeConfigs.isEmpty { return .init(actual: .independent(id)) }
            catalog.snapshot = catalogSnapshot(displayIDs: [72, 73], mainDisplayID: 73)
            return .init(failure: .systemRejected, compensation: .completed, actual: .independent(peer))
        }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let handle = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edited, expectedConfigFingerprint: original.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        if path != "failedApply" {
            try await waitUntilRuntime { runtime.activeSafetyNet != nil }
            runtime.decideTrial(id: handle.transactionID.rawValue, keep: path == "keep")
        }
        let result = try await handle.waitForTerminalResult()
        let snapshot = runtime.makeSnapshot()
        let trace = try #require(snapshot.transactions.recentTransactions.first)
        #expect(trace.id == handle.transactionID)
        #expect(result.status == (path == "keep" ? .completedWithRecoveryFailures : .recoveryFailed))
        #expect(result.virtualDisplayCommandSucceeded == (path == "keep"))
        #expect(trace.status == result.status)
        #expect(commander.primaryRestores == (path == "undo" ? [id, id] : [id]))
        #expect(commander.restoredRuntimeConfigs == (path == "keep" ? [] : [original]))
        #expect(commander.activeConfigs[id] == (path == "keep" ? edited : original))
        #expect(trace.primaryResult?.failure == .systemRejected)
        #expect(trace.primaryResult?.actual == .independent(peer))
        #expect(trace.compensation.status == .degraded)
        #expect(trace.compensation.failedRestoreCount == 1)
        #expect(trace.compensation.failureReason == "primary_restore_systemRejected")
        #expect(trace.compensation.unrestoredHostIDs.isEmpty)
        if path != "keep" { #expect(trace.compensation.virtualDisplayCommandOutcome == .succeeded) }
        if path == "undo" { #expect(trace.failure?.reason == "primary_restore_systemRejected") }
        if path == "failedApply" { #expect(trace.failure?.underlyingCode == CocoaError.fileReadUnknown.rawValue) }
        #expect(snapshot.latestFailure?.code == "primary_restore_systemRejected")
        #expect(runtime.activeSafetyNet == nil)
    }

    @Test func rebuildCompensationReportsPrimaryFailureAfterHostIsBack() async throws {
        let id = UUID(), peer = UUID()
        let original = editConfigDTO(id: id, displayName: "Original", serial: 9001)
        let commander = FakeVirtualDisplayCommander()
        commander.activeConfigs[id] = original
        commander.onRebuild = { [unowned commander] target in commander.activeConfigs[target] = nil }
        commander.scriptedRebuildErrors = [CocoaError(.fileReadUnknown), nil]
        commander.onRestorePrimary = { _ in .init(failure: .readbackMismatch, actual: .independent(peer)) }
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(
            configs: [(id, 9001, 72), (peer, 9002, 73)], preferredPrimary: .independent(id), hasModeReadback: true
        ))
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [72, 73], mainDisplayID: 73))
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let result = try await runtime.rebuildVirtualDisplay(configID: id, source: .studio)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(result.status == .recoveryFailed)
        #expect(commander.restoredRuntimeConfigs == [original])
        #expect(commander.primaryRestores == [id])
        #expect(trace.failure?.underlyingCode == CocoaError.fileReadUnknown.rawValue)
        #expect(trace.primaryResult?.actual == .independent(peer))
        #expect(trace.compensation.status == .degraded)
        #expect(trace.compensation.failedRestoreCount == 1)
        #expect(trace.compensation.failureReason == "primary_restore_readbackMismatch")
        #expect(trace.compensation.virtualDisplayCommandOutcome == .succeeded)
        #expect(trace.compensation.unrestoredHostIDs.isEmpty)
    }

    @Test func enablingAPreferredHostReportsAnUnresolvedLiveTarget() async throws {
        let id = UUID(), peer = UUID()
        let provider = FakeVirtualDisplayProvider(snapshot: disabledVirtualDisplaySnapshot(configID: id, serial: 9001))
        let catalog = FakeCatalogCommander(snapshot: catalogSnapshot(displayIDs: [72, 73], mainDisplayID: 73))
        let commander = FakeVirtualDisplayCommander()
        commander.onEnable = { _ in
            provider.setSnapshot(virtualDisplaySnapshot(
                configs: [(id, 9001, 72), (peer, 9002, 73)], preferredPrimary: .independent(id)
            ))
        }
        commander.onRestorePrimary = { _ in nil }
        let runtime = DisplayRuntime(
            catalogProvider: catalog, virtualDisplayProvider: provider,
            catalogCommander: catalog, virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let result = try await runtime.setVirtualDisplayRunning(configID: id, enabled: true, source: .studio)
        #expect(result.isRunning == true)
        #expect(result.status == .completedWithRecoveryFailures)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.compensation.failureReason == "primary_restore_unavailable")
        #expect(trace.primaryResult?.failure == .unavailable)
    }

    private func panel(_ connection: UUID) -> DisplayRuntimeCatalogSnapshot {
        .init(
            hasScreenCapturePermission: false, lastPreflightPermission: false, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil, loadedDisplays: [],
            topologySignature: [
                .init(displayID: 71, isMain: true, pixelWidth: 1920, pixelHeight: 1080, refreshRateMilliHertz: 60_000,
                      mirrorsDisplayID: nil, hardwareFormFactor: .externalMonitor, stableFingerprint: "test-panel",
                      connectionID: connection, isActive: true)
            ]
        )
    }
}
