import VoidDisplayTestingSupport
import Foundation
import Testing
@testable import VoidDisplayVirtualDisplay

extension VirtualDisplayRuntimeTrackerTests {
    private enum Stop: CaseIterable { case release, discard, rollback, terminate, reset }
    private enum LateExit: CaseIterable { case beforeCreate, duringCreate, afterCreate, afterStop }
    private enum Startup: CaseIterable { case ready, failed, cancelled, terminated }

    @Test func displayLifecycleStateExploration() async throws {
        var schedules = 0
        // Rotate the four startup outcomes across the exit positions. Each
        // pair of stop, exit and startup values occurs in the 20 short schedules.
        for (row, stop) in Stop.allCases.enumerated() {
            for (column, exit) in LateExit.allCases.enumerated() {
                let outcomes = Startup.allCases
                let sampled = outcomes[(row + column) % outcomes.count]
                for startup in StateExploration.exhaustive ? outcomes : [sampled] {
                    do {
                        try await runLifecycle(stop, exit, startup)
                    } catch {
                        Issue.record("stop=\(stop) oldExit=\(exit) replacement=\(startup) error=\(error)")
                        return
                    }
                    schedules += 1
                }
            }
        }
        #expect(schedules == (StateExploration.exhaustive ? 80 : 20))
    }

    private func runLifecycle(_ stop: Stop, _ exit: LateExit, _ startup: Startup) async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 41)
        let peer = makeConfig(serial: 42)
        let id = config.id
        let other = try await tracker.createRuntimeDisplay(from: peer)
        let first = try await tracker.createRuntimeDisplay(from: config)
        let oldExit = try #require(driver.latestTerminationHandler)
        let reused = try await tracker.createRuntimeDisplay(from: config)
        try #require(reused == first && driver.createCallCount == 2)

        switch stop {
        case .release, .discard:
            try await tracker.releaseRuntimeDisplay(configId: id, keepGeneration: stop == .release)
        case .rollback: tracker.rollbackEnableRuntimeState(configId: id)
        case .terminate: oldExit()
        case .reset: tracker.resetAll()
        }
        let retained = stop == .release || stop == .rollback
        try #require(tracker.runtimeGeneration(for: id) == (retained ? first.generation : nil))
        try #require(tracker.activeConfig(for: id) == nil && tracker.runtimeDisplayID(for: id) == nil)
        if exit == .beforeCreate { oldExit() }

        // Interleave the old and new callbacks at the driver's actual suspension boundary.
        var pending: UInt64?
        driver.beforeReturning = { [weak driver, weak tracker] in
            let tracker = try #require(tracker)
            pending = tracker.runtimeGeneration(for: id)
            if exit == .duringCreate { oldExit() }
            try #require(tracker.activeSerialNumbers.contains(config.serialNum))
            try #require(!tracker.isVirtualDisplayRunning(configId: id))
            switch startup {
            case .ready: break
            case .failed: throw VirtualDisplayOperationError.creationFailed
            case .cancelled: tracker.rollbackEnableRuntimeState(configId: id)
            case .terminated: driver?.latestTerminationHandler?()
            }
        }
        do {
            _ = try await tracker.createRuntimeDisplay(from: config)
            try #require(startup == .ready)
        } catch is CancellationError {
            try #require(startup == .cancelled)
        } catch VirtualDisplayOperationError.creationFailed {
            try #require(startup == .failed || startup == .terminated)
        }
        driver.beforeReturning = nil
        let generation = try #require(pending)
        try #require(generation > first.generation)
        let replacementExit = try #require(driver.latestTerminationHandler)
        if exit == .afterCreate { oldExit() }
        let ready = startup == .ready
        let expectedGeneration = ready || startup == .cancelled ? generation : nil
        try #require(tracker.runtimeGeneration(for: id) == expectedGeneration)
        try #require(tracker.activeConfig(for: id) == (ready ? config : nil))
        try #require(tracker.hasActiveRuntimeDisplay(configId: id) == ready)
        try #require(tracker.activeSerialNumbers.contains(config.serialNum) == ready)
        try #require(tracker.isVirtualDisplayRunning(configId: id) == ready)
        try #require(tracker.runtimeDisplayID(for: id) == (ready ? driver.lastHandle?.displayID : nil))

        replacementExit()
        if exit == .afterStop { oldExit() }
        try #require(tracker.runtimeGeneration(for: id) == nil && tracker.activeConfig(for: id) == nil)
        let final = try await tracker.createRuntimeDisplay(from: config)
        replacementExit()
        try #require(final.generation > generation && tracker.runtimeDisplayID(for: id) == final.displayID)
        let keepsPeer = stop != .reset
        try #require(tracker.runningConfigIDs() == (keepsPeer ? [id, peer.id] : [id]))
        try #require(tracker.activeSerialNumbers == (keepsPeer ? [config.serialNum, peer.serialNum] : [config.serialNum]))
        try #require(tracker.runtimeGeneration(for: peer.id) == (keepsPeer ? other.generation : nil))
        try #require(tracker.runtimeDisplayID(for: peer.id) == (keepsPeer ? other.displayID : nil))
    }
}
