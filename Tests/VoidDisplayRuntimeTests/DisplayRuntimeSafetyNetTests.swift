import Foundation
import VoidDisplayTestingSupport
import Testing
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimeSafetyNetTests {
    private let connection = UUID()
    private let commander = FakeVirtualDisplayCommander()
    private var enhancement: DisplayRuntimeChange {
        .enhance(connectionID: connection, width: 1600, height: 900)
    }

    private func desktop() -> DisplayRuntime {
        let catalog = FakeCatalogCommander(snapshot: desktopCatalog(connection: connection))
        return DisplayRuntime(catalogProvider: catalog, catalogCommander: catalog, virtualDisplayCommander: commander)
    }

    @Test(arguments: [true, false])
    func terminalDiagnosticRefreshCannotRetainCompletedTrial(keep: Bool) async throws {
        weak var observed: DisplayRuntime?
        var snapshots: [DisplayRuntimeSnapshot] = []
        let recorder = FakeObservabilityRecorder(onRefreshReason: { reason in
            if reason == .displayRuntimeTransactionChanged, let observed {
                snapshots.append(observed.makeSnapshot())
            }
        })
        let catalog = FakeCatalogCommander(snapshot: desktopCatalog(connection: connection))
        let runtime = DisplayRuntime(
            catalogProvider: catalog, catalogCommander: catalog,
            virtualDisplayCommander: commander, observabilityRecorder: recorder
        )
        observed = runtime
        let request = Task { try await runtime.applyDisplayChange(enhancement, source: .studio) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let trial = try #require(runtime.activeSafetyNet)
        runtime.decideTrial(id: trial.id, keep: keep)
        let result = try await request.value
        #expect(result.status == (keep ? .applied : .restored))
        #expect(snapshots.contains {
            $0.activeSafetyNet?.id == trial.id && $0.activeSafetyNet?.phase == (keep ? .committing : .reverting)
        })
        let terminal = try #require(snapshots.last)
        #expect(terminal.activeSafetyNet == nil)
        #expect(terminal.transactions.activeTransactions.isEmpty)
        #expect(terminal.transactions.recentTransactions.first?.id.rawValue == trial.id)
        #expect(terminal.transactions.recentTransactions.first?.changeResult == result)
    }

    @Test func confirmKeepsOnceAndIgnoresStaleDecisions() async throws {
        let runtime = desktop()
        let clock = ManualTestClock()
        runtime.trialClock = .init(now: { clock.now }, sleepUntil: { try await clock.sleep(until: $0, tolerance: nil) })
        let request = Task { try await runtime.applyDisplayChange(enhancement, source: .studio) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let trial = try #require(runtime.activeSafetyNet)
        #expect(trial.target == .physical(connection))
        #expect(trial.kind == .externalEnhancement)
        #expect(trial.remainingSeconds == 15)
        #expect(trial.totalSeconds == 15)
        let timer = try #require(runtime.safetyNetTask)
        runtime.decideTrial(id: UUID(), keep: false)
        #expect(runtime.activeSafetyNet?.phase == .awaitingTrial)
        runtime.decideTrial(id: trial.id, keep: true)
        runtime.decideTrial(id: trial.id, keep: false)
        #expect(runtime.activeSafetyNet?.phase == .committing)
        let result = try await request.value
        await timer.value
        #expect(timer.isCancelled)
        #expect(runtime.activeSafetyNet == nil)
        #expect(result.status == .applied)
        #expect(commander.decisions.map(\.0) == [trial.id])
        #expect(commander.decisions.map(\.1) == [true])
        let traces = runtime.makeSnapshot().transactions.recentTransactions
        #expect(traces.count == 1)
        #expect(traces.first?.id.rawValue == trial.id)
        #expect(traces.first?.change == enhancement)
        #expect(traces.first?.changeResult == result)
        #expect(traces.first?.status == .completed)
    }

    @Test(arguments: [true, false])
    func deadlineWinsEvenWhenKeepArrivesBeforeTheTimerResumes(lateKeep: Bool) async throws {
        let runtime = desktop()
        let clock = ManualTestClock()
        runtime.trialClock = .init(now: { clock.now }, sleepUntil: { try await clock.sleep(until: $0, tolerance: nil) })
        var completed = false
        let request = Task {
            defer { completed = true }
            return try await runtime.applyDisplayChange(enhancement, source: .menuBar)
        }
        defer {
            if let trial = runtime.activeSafetyNet { runtime.decideTrial(id: trial.id, keep: false) }
            request.cancel()
        }
        try await waitUntilRuntime { completed || clock.pendingSleepCount == 1 }
        if completed { _ = try await request.value }
        let trial = try #require(runtime.activeSafetyNet)
        clock.advance(by: .seconds(13))
        try await waitUntilRuntime { completed || (runtime.activeSafetyNet?.remainingSeconds == 2 && clock.pendingSleepCount == 1) }
        try #require(!completed)
        clock.advance(by: .seconds(2))
        if lateKeep { runtime.decideTrial(id: trial.id, keep: true) }
        try #require(await waitUntil { completed }, "Trial did not finish at the manual deadline, pending sleeps: \(clock.pendingSleepCount)")
        let result = try await request.value
        #expect(result.status == .restored)
        #expect(commander.decisions.map(\.1) == [false])
        #expect(runtime.activeSafetyNet == nil)
        #expect(runtime.safetyNetTask == nil)
        #expect(clock.pendingSleepCount == 0)
        #expect(runtime.makeSnapshot().transactions.recentTransactions.map(\.status) == [.restored])
    }

    @Test func manualRevertSuspendedDuringReadbackBlocksNextRequestAndReportsFailure() async throws {
        let runtime = desktop()
        let readback = TestEventGate("restore readback")
        defer { readback.cancel() }
        commander.onFinishChange = { _, keep in
            #expect(!keep)
            #expect(!Task.isCancelled)
            do { try await readback.pause() } catch { Issue.record(error) }
            return .init(status: .recoveryFailed, reason: "mirror_restore_failed", unrestored: ["mirror", "origin"])
        }
        let request = Task {
            try await readback.observing {
                try await runtime.applyDisplayChange(enhancement, source: .studio)
            }
        }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let trial = try #require(runtime.activeSafetyNet)
        runtime.decideTrial(id: trial.id, keep: false)
        runtime.decideTrial(id: trial.id, keep: false)
        try await readback.waitForEntry()
        let remember = DisplayRuntimeChange.remember(connectionID: connection, enabled: true)
        let queued = Task { try await runtime.applyDisplayChange(remember, source: .menuBar) }
        try await waitUntilRuntime { runtime.activeTransactionTracesByID.count == 2 }
        #expect(runtime.activeSafetyNet?.phase == .reverting)
        #expect(commander.changeRequests == [enhancement])
        #expect(commander.decisions.map(\.1) == [false])
        #expect(readback.release())
        let result = try await request.value
        #expect(result.status == .recoveryFailed)
        #expect(try await queued.value.status == .applied)
        #expect(runtime.activeSafetyNet == nil)
        #expect(commander.changeRequests == [enhancement, remember])
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first { $0.id.rawValue == trial.id })
        #expect(trace.status == .recoveryFailed)
        #expect(trace.failure?.reason == "mirror_restore_failed")
        #expect(trace.compensation.failedRestoreCount == 2)
        #expect(trace.changeResult?.unrestored == ["mirror", "origin"])
    }

    @Test func disconnectionVetoesOnlyMatchingInFlightTrial() async throws {
        let runtime = desktop()
        let request = Task { try await runtime.applyDisplayChange(enhancement, source: .studio) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        runtime.invalidateConnection(UUID())
        #expect(runtime.activeSafetyNet?.phase == .awaitingTrial)
        runtime.invalidateConnection(connection)
        #expect(try await request.value.status == .restored)
        #expect(commander.decisions.map(\.1) == [false])
        let obsolete = try await runtime.applyDisplayChange(.reconnect(connectionID: UUID()), source: .studio)
        #expect(obsolete.status == .cancelled)
        #expect(commander.changeRequests == [enhancement])
    }

    @Test func terminationVetoesTrialCancelsQueuedWritesAndReleasesEditGate() async throws {
        let runtime = desktop()
        let request = Task { try await runtime.applyDisplayChange(enhancement, source: .studio) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let queued = Task { try await runtime.applyDisplayChange(.reconnect(connectionID: connection), source: .menuBar) }
        let create = Task {
            try await runtime.createVirtualDisplay(
                request: createRequest(displayName: "Queued", serialNumber: 43), source: .createVirtualDisplaySheet
            )
        }
        let edited = editConfigDTO(id: UUID(), displayName: "Queued", serial: 44)
        let handle = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edited, expectedConfigFingerprint: edited.fingerprint, source: .studio),
            source: .studio
        )
        try await waitUntilRuntime { runtime.activeTransactionTracesByID.count == 4 }
        await runtime.prepareForTermination()
        #expect(try await request.value.status == .restored)
        await #expect(throws: CancellationError.self) { try await queued.value }
        await #expect(throws: CancellationError.self) { try await create.value }
        await #expect(throws: CancellationError.self) { try await handle.waitForSaveGate() }
        await #expect(throws: CancellationError.self) { try await handle.waitForTerminalResult() }
        await #expect(throws: CancellationError.self) {
            try await runtime.setPrimary(.physical(connection), source: .studio)
        }
        #expect(runtime.activeSafetyNet == nil)
        #expect(runtime.activeTransactionTracesByID.isEmpty)
        #expect(commander.changeRequests == [enhancement])
        #expect(commander.decisions.map(\.1) == [false])
        #expect(commander.saveConfigForRebuildCallCount == 0)
        #expect(commander.createRequests.isEmpty)
        #expect(commander.primaryRequests.isEmpty)
    }

    @Test func modeSwitchRequiresMatchingGenerationAndReadsBackBothApplyAndRevert() async throws {
        let id = UUID()
        let old = DisplayRuntimeVirtualDisplayMode(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)
        let proposed = DisplayRuntimeVirtualDisplayMode(width: 1600, height: 900, refreshRate: 60, enableHiDPI: false)
        func live(_ current: DisplayRuntimeVirtualDisplayMode) -> DisplayRuntimeVirtualDisplaySnapshot {
            .init(
                runningConfigIDs: [id], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
                managedDisplays: [.init(configID: id, serialNumber: 34, displayID: 72, isLiveRuntime: true,
                                         generation: 3, activeModes: [old, proposed], currentMode: current)],
                configs: [], restoreFailureConfigIDs: []
            )
        }
        let virtual = FakeVirtualDisplayProvider(snapshot: live(old))
        let runtime = DisplayRuntime(virtualDisplayProvider: virtual, virtualDisplayCommander: commander)
        let stale = try await runtime.applyDisplayChange(.mode(configID: id, generation: 2, mode: proposed), source: .studio)
        #expect(stale.status == .cancelled)
        #expect(commander.changeRequests.isEmpty)
        let change = DisplayRuntimeChange.mode(configID: id, generation: 3, mode: proposed)
        let ignored = try await runtime.applyDisplayChange(change, source: .studio)
        #expect(ignored.status == .failed)
        #expect(ignored.reason == "mode_readback_mismatch")
        commander.onApplyChange = { _, _ in
            virtual.setSnapshot(live(proposed))
            return .init(status: .applied)
        }
        let request = Task { try await runtime.applyDisplayChange(change, source: .menuBar) }
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        let state = try #require(runtime.activeSafetyNet)
        #expect(state.target == .independent(id))
        #expect(state.kind == .switchMode)
        runtime.decideTrial(id: state.id, keep: false)
        let result = try await request.value
        #expect(result.status == .recoveryFailed)
        #expect(result.reason == "restore_readback_mismatch")
        #expect(result.unrestored == ["mode"])
        #expect(commander.decisions.map(\.1) == [false, false])
    }

    @Test(arguments: [true, false])
    func headlessEditTrialHandlesBothSavedAndActiveConfiguration(keep: Bool) async throws {
        let id = UUID()
        let old = editConfigDTO(id: id, displayName: "Saved", serial: 9001)
        let active = editConfigDTO(id: id, displayName: "Active", serial: 9001)
        let edited = editConfigDTO(id: id, displayName: "Edited", serial: 9001)
        commander.saveConfigForRebuildResult = editRebuildSaveCommandResult(
            previousConfigForCompensation: old, previousRuntimeConfig: active, savedConfig: edited
        )
        let runtime = DisplayRuntime(
            virtualDisplayProvider: FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: id, displayID: 72)),
            catalogCommander: FakeCatalogCommander(), virtualDisplayCommander: commander,
            topologyWaitPolicy: fastTopologyWaitPolicy(maximumSampleCount: 1)
        )
        let handle = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: edited, expectedConfigFingerprint: old.fingerprint, source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        _ = try await handle.waitForSaveGate()
        try await waitUntilRuntime { runtime.activeSafetyNet != nil }
        #expect(runtime.activeSafetyNet?.id == handle.transactionID.rawValue)
        #expect(runtime.activeSafetyNet?.kind == .virtualDisplayEditRebuild)
        runtime.decideTrial(id: handle.transactionID.rawValue, keep: keep)
        let result = try await handle.waitForTerminalResult()
        #expect(commander.confirmedEditIDs == (keep ? [handle.transactionID] : []))
        if keep {
            #expect(result.virtualDisplayCommandSucceeded)
            #expect(commander.restoredConfigsAfterFailedEdit.isEmpty)
            #expect(commander.restoredRuntimeConfigs.isEmpty)
        } else {
            #expect(result.status == .restored)
            #expect(commander.restoredConfigsAfterFailedEdit == [old])
            #expect(commander.restoredBaselines == [edited.fingerprint])
            #expect(commander.restoredRuntimeConfigs == [active])
        }
        #expect(runtime.activeSafetyNet == nil)
    }

    @Test func headlessLockoutCountsOnlyRunningUserDisplays() {
        let user = UUID()
        let companion = UUID()
        let catalog = FakeCatalogProvider()
        let virtual = FakeVirtualDisplayProvider(snapshot: .empty)
        let runtime = DisplayRuntime(catalogProvider: catalog, virtualDisplayProvider: virtual)
        #expect(!runtime.makeSnapshot().requiresRemovalConfirmation(configID: user))
        virtual.setSnapshot(.init(
            runningConfigIDs: [user, companion], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [
                .init(configID: user, serialNumber: 1, displayID: 80, isLiveRuntime: true),
                .init(configID: companion, serialNumber: 900_000, displayID: 81, isLiveRuntime: true, isCompanion: true)
            ], configs: [], restoreFailureConfigIDs: []
        ))
        catalog.setSnapshot(catalogSnapshot(displayIDs: [80, 81], mainDisplayID: 80))
        #expect(runtime.makeSnapshot().requiresRemovalConfirmation(configID: user))
        #expect(!runtime.makeSnapshot().requiresRemovalConfirmation(configID: companion))
        catalog.setSnapshot(catalogSnapshot(displayIDs: [80, 81, 82], mainDisplayID: 82))
        // An unclassified display in the capture catalog is not evidence of a connected panel.
        #expect(runtime.makeSnapshot().requiresRemovalConfirmation(configID: user))
        catalog.setSnapshot(.init(
            hasScreenCapturePermission: false, lastPreflightPermission: false, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil, loadedDisplays: [],
            topologySignature: [
                .init(displayID: 82, isMain: true, pixelWidth: 1920, pixelHeight: 1080,
                      refreshRateMilliHertz: 60_000, mirrorsDisplayID: nil, hardwareFormFactor: .externalMonitor,
                      connectionID: UUID(), isActive: true)
            ]
        ))
        #expect(!runtime.makeSnapshot().requiresRemovalConfirmation(configID: user))
        catalog.setSnapshot(.empty)
        virtual.setSnapshot(virtualDisplaySnapshot(configs: [(user, 1, 80), (UUID(), 2, 83)], hasModeReadback: true))
        #expect(runtime.makeSnapshot().requiresRemovalConfirmation(configID: user))
        catalog.setSnapshot(catalogSnapshot(displayIDs: [80, 83], mainDisplayID: 80, virtualOutputs: true))
        #expect(!runtime.makeSnapshot().requiresRemovalConfirmation(configID: user))
    }
}
