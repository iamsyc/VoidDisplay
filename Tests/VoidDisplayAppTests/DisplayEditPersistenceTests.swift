import CoreGraphics
import Foundation
import Testing
import VoidDisplayCapabilities
@testable import VoidDisplayApp
@testable import VoidDisplayFoundation
@testable import VoidDisplayRuntime
import VoidDisplayTestingSupport
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
struct DisplayEditPersistenceTests {
    @Test(arguments: [true, false])
    func reopeningDuringHeadlessTrialRestoresOnlyTheConfirmedMode(keep: Bool) async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/display-state-tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.json")
        let store = VirtualDisplayStore(storeURL: file, mode: .testIsolatedWritable)
        let service = open(store)
        let created = try await service.createDisplayCommand(
            name: "Trial", serialNum: 77, physicalSize: .init(width: 600, height: 340),
            maxPixels: (2880, 1620), modes: [.init(width: 1440, height: 810, refreshRate: 60, enableHiDPI: true)],
            restoreOnLogin: true
        )
        let id = try #require(created.createdConfigID)
        let old = try #require(service.configForEditRebuild(id))
        var edited = old
        edited.modes[0].refreshRate = 30
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: service)
        let runtime = DisplayRuntime(
            virtualDisplayProvider: adapter, virtualDisplayCommander: adapter,
            topologyWaitPolicy: .init(maximumSampleCount: 3, sampleIntervalNanoseconds: 0)
        )
        let handle = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: .init(adapterConfig: edited), expectedConfigFingerprint: old.editRebuildFingerprint,
                           source: .editSaveAndRebuild),
            source: .editSaveAndRebuild
        )
        let gate = try await handle.waitForSaveGate()
        #expect(gate.persistenceOutcome == .saved)
        try #require(await waitUntil { runtime.activeSafetyNet?.phase == .awaitingTrial })
        #expect(service.snapshot.managedDisplays.first?.currentMode?.refreshRate == 30)
        let pending = try store.load()
        #expect(pending.pendingEdit?.transactionID == handle.transactionID.rawValue)
        #expect(pending.pendingEdit?.previous == old)
        #expect(pending.configs == [edited])

        // Reopen the exact on-disk bytes in an independent process lifetime, without running exit hooks.
        let interruptedFile = root.appendingPathComponent("interrupted.json")
        try FileManager.default.copyItem(at: file, to: interruptedFile)
        let interrupted = VirtualDisplayStore(storeURL: interruptedFile, mode: .testIsolatedWritable)
        try await verifyStartup(store: interrupted, expected: old)

        runtime.decideTrial(id: handle.transactionID.rawValue, keep: keep)
        let result = try await handle.waitForTerminalResult()
        #expect(result.virtualDisplayCommandSucceeded == keep)
        if !keep { #expect(result.status == .restored) }
        #expect(try store.load().pendingEdit == nil)
        try await verifyStartup(store: store, expected: keep ? edited : old)
    }

    @Test(arguments: [true, false])
    func confirmationWriteFailureRevertsTheHostAndReportsPersistenceSeparately(rollbackFails: Bool) async throws {
        let original = VirtualDisplayConfig(
            displayName: "Remote", serialNum: 77, physicalWidth: 600, physicalHeight: 340,
            modes: [.init(width: 1440, height: 810, refreshRate: 60, enableHiDPI: true)]
        )
        var edited = original
        edited.modes[0].refreshRate = 30
        let facade = MockVirtualDisplayFacade()
        let id = original.id
        facade.currentDisplayConfigs = [original]
        facade.currentRunningConfigIds = [id]
        facade.activeConfigs[id] = original
        facade.currentModes[id] = original.modes[0]
        facade.runtimeDisplayIDByConfigId[id] = 101
        facade.generations[id] = 1
        facade.confirmEditError = CocoaError(.fileWriteNoPermission)
        if rollbackFails { facade.updateConfigErrorByCall[2] = CocoaError(.fileWriteNoPermission) }
        let adapter = DisplayRuntimeVirtualDisplayAdapter(commandFacade: facade)
        let runtime = DisplayRuntime(
            virtualDisplayProvider: adapter, virtualDisplayCommander: adapter,
            topologyWaitPolicy: .init(maximumSampleCount: 3, sampleIntervalNanoseconds: 0)
        )
        let operation = try await runtime.saveVirtualDisplayConfigAndRebuild(
            request: .init(editedConfig: .init(adapterConfig: edited), expectedConfigFingerprint: original.editRebuildFingerprint,
                           source: .editSaveAndRebuild), source: .editSaveAndRebuild
        )
        _ = try await operation.waitForSaveGate()
        try #require(await waitUntil { runtime.activeSafetyNet?.phase == .awaitingTrial })
        #expect(facade.currentModes[id] == edited.modes.first)
        runtime.decideTrial(id: operation.transactionID.rawValue, keep: true)
        let result = try await operation.waitForTerminalResult()
        #expect(result.status == (rollbackFails ? .recoveryFailed : .failed))
        #expect(!result.virtualDisplayCommandSucceeded)
        #expect(facade.currentDisplayConfigs == [rollbackFails ? edited : original])
        #expect(facade.currentModes[id] == original.modes.first)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.failure?.reason == (rollbackFails ? "persistence_compensation_failed" : "edit_commit_failed"))
        #expect(trace.compensation.persistenceOutcome == (rollbackFails ? .rollbackFailed : .rolledBack))
        #expect(trace.compensation.virtualDisplayCommandOutcome == .succeeded)
        #expect(runtime.activeSafetyNet == nil)
    }

    private func verifyStartup(store: VirtualDisplayStore, expected: VirtualDisplayConfig) async throws {
        let next = open(store)
        let configs = next.loadPersistedVirtualDisplayConfigsForStartupRestoreCommand().configs
        #expect(configs == [expected])
        #expect(try store.load() == .init(configs: [expected]))
        let result = await next.restoreVirtualDisplayForStartupCommand(
            .init(transactionID: UUID(), runID: UUID(), configID: expected.id)
        )
        #expect(result.restoreOutcome == .succeeded)
        let host = try #require(next.snapshot.managedDisplays.first)
        #expect(host.activeConfig == expected)
        #expect(host.currentMode == expected.modes.first)
    }

    private func open(_ store: VirtualDisplayStore) -> VirtualDisplayOrchestrator {
        let output = IsolatedOutput()
        let service = VirtualDisplayOrchestrator(
            configRepository: .init(store: store), displayReconfigurationMonitor: output,
            topologyInspector: output, topologyRepairer: output, mirrorConfigurator: output,
            managedDisplayOnlineChecker: { _ in false }, topologyStabilityTimeout: 0,
            topologyStabilityPollInterval: 0, runtimeDriver: output
        )
        service.loadPersistedConfigs()
        return service
    }
}

@MainActor
private final class IsolatedOutput: VirtualDisplayRuntimeDriving, DisplayReconfigurationMonitoring,
    DisplayTopologyInspecting, DisplayTopologyRepairing, DisplayMirrorConfiguring {
    private weak var host: TestVirtualDisplayHandle?

    func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor, onTermination: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling {
        let handle = TestVirtualDisplayHandle(descriptor: descriptor, serialNum: descriptor.serialNumber, displayID: 101)
        host = handle
        return handle
    }

    func readMode(displayID: CGDirectDisplayID, serialNumber: UInt32) -> VirtualDisplayConfig.ModeConfig? {
        guard let host, displayID == host.displayID, serialNumber == host.serialNum,
              let mode = host.descriptor.modes.first else { return nil }
        return .init(width: mode.width, height: mode.height, refreshRate: mode.refreshRate, enableHiDPI: mode.isHiDPI)
    }

    func start(handler: @escaping @MainActor () -> Void) -> Bool { true }
    func stop() {}
    func snapshot(
        trackedManagedSerials: Set<UInt32>, managedVendorID: UInt32, managedProductID: UInt32
    ) -> DisplayTopologySnapshot? { nil }
    nonisolated func repair(
        snapshot: DisplayTopologySnapshot, managedDisplayIDs: [CGDirectDisplayID], anchorDisplayID: CGDirectDisplayID
    ) -> Bool { false }
    nonisolated func applyLayout(_ entries: [DisplayLayoutEntry]) -> Bool { false }
    func restorePhysicalMode(_ original: PhysicalDisplaySnapshot) -> Bool { false }
}
