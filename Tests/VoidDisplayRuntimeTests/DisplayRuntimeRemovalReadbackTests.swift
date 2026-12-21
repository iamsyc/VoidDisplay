import Foundation
import Testing
import VoidDisplayTestingSupport
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimeRemovalReadbackTests {
    enum Observation: CaseIterable, Sendable {
        case stillOnline, inactiveMirror, offline, reusedPhysical, reusedVirtual
    }

    private let id = UUID()
    private let peer = UUID()
    private let displayID: DisplayRuntimeDisplayID = 107
    private let panelConnection = UUID()
    private let originalConnection = UUID()
    private let replacementConnection = UUID()

    private func catalog(_ state: Observation, permission: Bool) -> DisplayRuntimeCatalogSnapshot {
        let remains = state == .stillOnline || state == .inactiveMirror
        let entry = DisplayRuntimeCatalogTopologyEntry(
            displayID: displayID, isMain: false, pixelWidth: 1920, pixelHeight: 1080,
            refreshRateMilliHertz: 60_000, mirrorsDisplayID: state == .inactiveMirror ? 6000 : nil,
            hardwareFormFactor: state == .reusedPhysical ? .externalMonitor : .virtualCanvas,
            connectionID: remains ? originalConnection : replacementConnection, isActive: state != .inactiveMirror
        )
        return desktopCatalog(.init(
            hasScreenCapturePermission: permission, lastPreflightPermission: permission, lastRequestPermission: nil,
            isLoadingDisplays: false, hasLoadError: false, lastLoadError: nil,
            loadedDisplays: permission && state != .offline && entry.isActive ? [.init(displayID: displayID)] : [],
            topologySignature: state == .offline ? [] : [entry]
        ), connection: panelConnection)
    }

    @Test(arguments: [true, false], Observation.allCases)
    func disableAndDeleteWaitForTheOriginalOutputToLeave(permission: Bool, observation: Observation) async throws {
        for deleting in [false, true] {
            let reader = FakeCatalogCommander(snapshot: catalog(.stillOnline, permission: permission))
            let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: id, displayID: displayID))
            let commander = FakeVirtualDisplayCommander()
            let after = catalog(observation, permission: permission)
            let survivors: [(UUID, UInt32, DisplayRuntimeDisplayID)] = observation == .reusedVirtual
                ? [(peer, UInt32(9002), displayID)] : []
            commander.onDelete = { _ in
                provider.setSnapshot(virtualDisplaySnapshot(configs: survivors))
                reader.snapshot = after
            }
            commander.onDisable = { _ in
                provider.setSnapshot(mixedVirtualDisplaySnapshot(disabled: (id, 9001), running: survivors))
                reader.snapshot = after
            }
            let runtime = DisplayRuntime(
                catalogProvider: reader, virtualDisplayProvider: provider, catalogCommander: reader,
                virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
            )
            let offline = observation != .stillOnline && observation != .inactiveMirror
            let expected: DisplayRuntimeTransactionStatus = offline ? .completed : .failed
            if deleting {
                let result = try await runtime.deleteVirtualDisplay(configID: id, source: .studio)
                #expect(result.status == expected)
                #expect(result.persistenceOutcome == .saved)
                #expect(result.runtimeTrackingClearOutcome == .cleared)
            } else {
                let result = try await runtime.setVirtualDisplayRunning(configID: id, enabled: false, source: .menuBar)
                #expect(result.status == expected)
                #expect(result.virtualDisplayCommandSucceeded == offline)
                #expect(result.isRunning == false)
            }
            let snapshot = runtime.makeSnapshot()
            let trace = try #require(snapshot.transactions.recentTransactions.first)
            #expect(trace.virtualDisplayCommandOutcome == .succeeded)
            #expect(trace.topologyStabilityResult?.status == (offline ? .stable : .timedOut))
            #expect(trace.topologyStabilityResult?.sampleCount == (offline ? 2 : 3))
            #expect(trace.failure?.reason == (offline ? nil : "display_offline_unconfirmed"))
            #expect(snapshot.virtualDisplay.runningConfigIDs == survivors.map { $0.0 })
            #expect(reader.requestPermissionCallCount == 0)
        }
    }

    @Test func removalWaitsForDelayedDisconnectionWithCapturePermission() async throws {
        try await checkDelayedDisconnection(permission: true)
    }

    @Test func removalWaitsForDelayedDisconnectionWithoutCapturePermission() async throws {
        try await checkDelayedDisconnection(permission: false)
    }

    private func checkDelayedDisconnection(permission: Bool) async throws {
        let reader = FakeCatalogCommander(snapshot: catalog(.stillOnline, permission: permission))
        let provider = FakeVirtualDisplayProvider(snapshot: virtualDisplaySnapshot(configID: id, displayID: displayID))
        let commander = FakeVirtualDisplayCommander()
        commander.onDisable = { _ in
            provider.setSnapshot(disabledVirtualDisplaySnapshot(configID: id, serial: 9001))
            reader.shouldGateSubmitRefresh = true
        }
        let runtime = DisplayRuntime(
            catalogProvider: reader, virtualDisplayProvider: provider, catalogCommander: reader,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        defer { reader.refreshes[2].cancel(); reader.refreshes[3].cancel() }
        let task = Task {
            try await reader.refreshes[2].observing {
                try await runtime.setVirtualDisplayRunning(configID: id, enabled: false, source: .studio)
            }
        }
        try await reader.refreshes[2].waitForEntry()
        #expect(reader.refreshes[2].release())
        try await reader.refreshes[3].waitForEntry()
        #expect(runtime.makeSnapshot().transactions.recentTransactions.isEmpty)
        reader.snapshot = catalog(.offline, permission: permission)
        reader.shouldGateSubmitRefresh = false
        #expect(reader.refreshes[3].release())
        #expect(try await task.value.status == .completed)
        let trace = try #require(runtime.makeSnapshot().transactions.recentTransactions.first)
        #expect(trace.topologyStabilityResult?.sampleCount == 3)
        #expect(trace.topologyStabilityResult?.status == .stable)
    }

    @Test func deletingAnAlreadyOfflineConfigDoesNotWaitForAnUnrelatedOutput() async throws {
        let reader = FakeCatalogCommander(snapshot: catalog(.reusedPhysical, permission: false))
        let provider = FakeVirtualDisplayProvider(snapshot: disabledVirtualDisplaySnapshot(configID: id, serial: 9001))
        let commander = FakeVirtualDisplayCommander()
        commander.onDelete = { _ in provider.setSnapshot(.empty) }
        let runtime = DisplayRuntime(
            catalogProvider: reader, virtualDisplayProvider: provider, catalogCommander: reader,
            virtualDisplayCommander: commander, topologyWaitPolicy: fastTopologyWaitPolicy()
        )
        let result = try await runtime.deleteVirtualDisplay(configID: id, source: .studio)
        #expect(result.status == .completed)
        #expect(!result.targetWasRunning)
        #expect(result.topologyStabilityResult == nil)
        #expect(reader.submitCalls.count == 1)
        #expect(reader.requestPermissionCallCount == 0)
    }
}
