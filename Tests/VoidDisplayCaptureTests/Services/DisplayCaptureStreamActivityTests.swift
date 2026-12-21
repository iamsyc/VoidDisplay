@testable import VoidDisplayCapture
import Synchronization
import Testing
import VoidDisplayTestingSupport

struct DisplayCaptureStreamActivityTests {
    @Test func finalStopRejectsLateDemandWhileWaitingForCaptureToStop() async throws {
        let stopGate = TestEventGate("capture transition")
        defer { stopGate.cancel() }
        let activity = DisplayCaptureStreamActivity(displayID: 1, authorizeCapture: nil, start: {}, stop: { try await stopGate.pause() })
        try await activity.setActive(true)
        let stopTask = Task { try await stopGate.observing { try await activity.stop() } }
        try await stopGate.waitForEntry()

        await #expect(throws: CancellationError.self) { try await activity.setActive(true) }
        #expect(stopGate.release())
        try await stopTask.value
        #expect(await activity.activeForTesting() == false)
        await #expect(throws: CancellationError.self) { try await activity.setActive(true) }
    }

    @Test func unexpectedStopInvalidatesActiveStateAndPreventsReuse() async throws {
        struct StreamFailure: Error {}
        let transitions = Mutex<[String]>([])
        let activity = DisplayCaptureStreamActivity(
            displayID: 1, authorizeCapture: nil,
            start: { transitions.withLock { $0.append("start") } },
            stop: { transitions.withLock { $0.append("stop") } }
        )
        try await activity.setActive(true)
        #expect(await activity.activeForTesting())
        await activity.didStop(error: StreamFailure())
        #expect(await activity.activeForTesting() == false)
        await #expect(throws: StreamFailure.self) { try await activity.setActive(true) }
        try await activity.stop()
        #expect(transitions.withLock { $0 } == ["start"])
    }

    @Test func unexpectedStopDuringStartCannotBeOverwrittenByLateCompletion() async throws {
        struct StreamFailure: Error {}
        let gate = TestEventGate("capture transition")
        defer { gate.cancel() }
        let activity = DisplayCaptureStreamActivity(displayID: 1, authorizeCapture: nil, start: { try await gate.pause() }, stop: {})
        let start = Task { try await gate.observing { try await activity.setActive(true) } }
        try await gate.waitForEntry()
        await activity.didStop(error: StreamFailure())
        #expect(gate.release())
        await #expect(throws: StreamFailure.self) { try await start.value }
        try #require(await waitUntil { await !activity.isDrivingTransitions })
        #expect(await activity.activeForTesting() == false)
    }

    @Test func startsAndStopsOnlyAcrossDemandBoundaries() async throws {
        let transitions = Mutex<[String]>([])
        let activity = DisplayCaptureStreamActivity(
            displayID: 1, authorizeCapture: nil,
            start: { transitions.withLock { $0.append("start") } },
            stop: { transitions.withLock { $0.append("stop") } }
        )

        try await activity.setActive(false)
        try await activity.setActive(true)
        try await activity.setActive(true)
        try await activity.setActive(false)
        try await activity.setActive(false)

        #expect(transitions.withLock { $0 } == ["start", "stop"])
        #expect(await activity.activeForTesting() == false)
    }

    @Test func failedTransitionPreservesLastConfirmedState() async throws {
        struct TransitionFailure: Error {}

        let activity = DisplayCaptureStreamActivity(
            displayID: 1, authorizeCapture: nil,
            start: { throw TransitionFailure() },
            stop: {}
        )

        await #expect(throws: TransitionFailure.self) {
            try await activity.setActive(true)
        }
        #expect(await activity.activeForTesting() == false)
    }

    @Test func stopRequestedDuringStartWaitsForCompensatingStop() async throws {
        let startGate = TestEventGate("capture transition")
        defer { startGate.cancel() }
        let transitions = Mutex<[String]>([])
        let activity = DisplayCaptureStreamActivity(
            displayID: 1, authorizeCapture: nil,
            start: {
                transitions.withLock { $0.append("start") }
                try await startGate.pause()
            },
            stop: { transitions.withLock { $0.append("stop") } }
        )

        let startTask = Task { try await startGate.observing { try await activity.setActive(true) } }
        try await startGate.waitForEntry()
        let stopTask = Task { try await activity.setActive(false) }
        await #expect(throws: CancellationError.self) {
            try await startTask.value
        }
        #expect(startGate.release())
        try await stopTask.value

        #expect(transitions.withLock { $0 } == ["start", "stop"])
        #expect(await activity.activeForTesting() == false)
    }

    @Test func latestDemandSupersedesIntermediateWaiterDuringStart() async throws {
        let startGate = TestEventGate("capture transition")
        defer { startGate.cancel() }
        let transitions = Mutex<[String]>([])
        let activity = DisplayCaptureStreamActivity(
            displayID: 1, authorizeCapture: nil,
            start: {
                transitions.withLock { $0.append("start") }
                try await startGate.pause()
            },
            stop: { transitions.withLock { $0.append("stop") } }
        )

        let firstStart = Task { try await startGate.observing { try await activity.setActive(true) } }
        try await startGate.waitForEntry()
        let intermediateStop = Task { try await activity.setActive(false) }
        await #expect(throws: CancellationError.self) {
            try await firstStart.value
        }
        let finalStart = Task { try await activity.setActive(true) }
        await #expect(throws: CancellationError.self) {
            try await intermediateStop.value
        }
        #expect(startGate.release())
        try await finalStart.value

        #expect(transitions.withLock { $0 } == ["start"])
        #expect(await activity.activeForTesting())
    }

    @Test func stabilityRepeatedDemandChurnLeavesStreamInactive() async throws {
        let transitions = Mutex((starts: 0, stops: 0))
        let activity = DisplayCaptureStreamActivity(
            displayID: 1, authorizeCapture: nil,
            start: { transitions.withLock { $0.starts += 1 } },
            stop: { transitions.withLock { $0.stops += 1 } }
        )

        for _ in 0..<2 {
            try await activity.setActive(true)
            try await activity.setActive(false)
        }

        #expect(transitions.withLock { $0.starts } == 2)
        #expect(transitions.withLock { $0.stops } == 2)
        #expect(await activity.activeForTesting() == false)
    }
}
