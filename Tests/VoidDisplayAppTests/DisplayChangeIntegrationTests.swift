import Foundation
import Testing
@testable import VoidDisplayApp
@testable import VoidDisplayRuntime
@testable import VoidDisplayTestingSupport
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct DisplayChangeIntegrationTests {
    let target = RemoteDisplaySample.r14A
    let previous = VirtualDisplayConfig.ModeConfig(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)

    private func makeFacade() -> MockVirtualDisplayFacade {
        let facade = RemoteDisplaySample.makeFacade()
        facade.activeConfigs[target.id]?.modes.append(previous)
        facade.currentModes[target.id] = previous
        return facade
    }

    private var change: DisplayRuntimeChange {
        .mode(configID: target.id, generation: 1, mode: .init(adapterMode: target.config.modes[0]))
    }

    @Test func rollbackRestoresActualModeAndDoesNotAlterSavedOrPeerModes() async {
        let facade = makeFacade()
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let id = UUID()
        #expect(await adapter.applyDisplayChange(change, transactionID: id).status == .applied)
        #expect(facade.currentModes[target.id] == target.config.modes[0])
        #expect(await adapter.finishDisplayChange(transactionID: UUID(), keep: false).status == .cancelled)
        #expect(facade.currentModes[target.id] == target.config.modes[0])
        #expect(await adapter.finishDisplayChange(transactionID: id, keep: false).status == .restored)
        #expect(facade.currentModes[target.id] == previous)
        #expect(facade.currentModes[RemoteDisplaySample.r14B.id] == RemoteDisplaySample.r14B.config.modes[0])
        #expect(facade.currentDisplayConfigs == RemoteDisplaySample.allCases.map(\.config))
    }

    @Test func oldTrialAndModeRequestCannotWriteToReplacementWithReusedDisplayNumber() async {
        let facade = makeFacade()
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let id = UUID()
        #expect(await adapter.applyDisplayChange(change, transactionID: id).status == .applied)
        facade.generations[target.id] = 2
        let result = await adapter.finishDisplayChange(transactionID: id, keep: true)
        #expect(result.status == .recoveryFailed)
        #expect(result.unrestored == ["mode"])
        #expect(facade.currentModes[target.id] == target.config.modes[0])
        #expect(await adapter.applyDisplayChange(change, transactionID: UUID()).status == .failed)
    }

    @Test func quittingDuringTrialRestoresBeforeHostShutdownAndExportsCorrelatedEvidence() async throws {
        let facade = makeFacade()
        let environment = AppBootstrap.makeEnvironment(
            preview: true, capturePreviewService: MockCapturePreviewService(), sharingService: MockSharingService(),
            virtualDisplayFacade: facade, physicalDisplayProvider: HeadlessDisplayCatalog()
        )
        await environment.waitForStartupTasks()
        let runtime = environment.displayRuntime
        let operation = Task { try await runtime.applyDisplayChange(change, source: .studio) }
        try #require(await waitUntil { runtime.activeSafetyNet != nil })
        let trial = try #require(runtime.activeSafetyNet)
        #expect(trial.totalSeconds == 15)
        await environment.prepareForTermination()
        #expect(try await operation.value.status == .restored)
        #expect(runtime.activeSafetyNet == nil)
        #expect(facade.currentRunningConfigIds.isEmpty)
        let data = try JSONEncoder().encode(runtime.makeSnapshot())
        let output = try JSONDecoder().decode(DisplayRuntimeSnapshot.self, from: data)
        let trace = try #require(output.transactions.recentTransactions.first { $0.id.rawValue == trial.id })
        #expect(trace.source == .studio)
        #expect(trace.change == change)
        #expect(trace.changeResult?.status == .restored)
        #expect(trace.compensation.status == .completed)
        let restored = trace.postSnapshotEvidence?.managedVirtualDisplays.first { $0.configID == target.id }
        #expect(restored?.currentMode == .init(adapterMode: previous))
    }
}
