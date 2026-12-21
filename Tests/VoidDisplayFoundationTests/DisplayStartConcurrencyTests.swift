@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
import CoreGraphics
import Dispatch
import Testing

@Suite(.serialized)
struct DisplayStartInvalidationContextTests {
    @Test func raceSuccessDoesNotRetainWaiters() async throws {
        let context = DisplayStartInvalidationContext()

        let outcome = try await context.race { 42 }

        guard case .started(let value) = outcome else {
            Issue.record("Expected race to return started outcome.")
            return
        }

        #expect(value == 42)
        #expect(context.waiterCountForTesting == 0)
        #expect(context.isInvalidated() == false)
    }

    @Test func raceReturnsInvalidatedWhenInvalidationWins() async throws {
        let context = DisplayStartInvalidationContext()

        let gate = TestEventGate("start")
        defer { gate.cancel() }
        let task = Task {
            try await gate.observing {
                try await context.race {
                    try await gate.pause()
                    return 7
                }
            }
        }

        try await gate.waitForEntry()
        context.invalidate()
        let outcome = try await task.value

        if case .invalidated = outcome {
        } else {
            Issue.record("Expected invalidated outcome.")
        }
        #expect(context.waiterCountForTesting == 0)
    }

    @MainActor @Test func waitForInvalidationCancellationRemovesWaiter() async throws {
        let context = DisplayStartInvalidationContext()
        var completed = false
        let task = Task {
            await context.waitForInvalidation()
            completed = true
        }
        defer {
            task.cancel()
            context.invalidate()
        }
        try #require(await waitUntil { completed || context.waiterCountForTesting == 1 })
        try #require(!completed)

        task.cancel()
        try #require(await waitUntil { completed }, "Cancellation did not wake the invalidation waiter")
        await task.value

        #expect(context.waiterCountForTesting == 0)
    }

    @Test func repeatedRaceCallsLeaveNoWaitersBehind() async throws {
        let context = DisplayStartInvalidationContext()

        for expected in 0..<10 {
            let outcome = try await context.race { expected }
            guard case .started(let value) = outcome else {
                Issue.record("Expected race iteration \(expected) to succeed.")
                return
            }
            #expect(value == expected)
            #expect(context.waiterCountForTesting == 0)
        }
    }
}

@Suite(.serialized)
@MainActor
struct DisplayStreamStartCoordinatorTests {
    @Test func failedStartClearsOperationAndAllowsRetry() async throws {
        let coordinator = DisplayStreamStartCoordinator<Int>()
        let displayID: CGDirectDisplayID = 903

        await #expect(throws: CancellationError.self) {
            try await coordinator.start(displayID: displayID) { _ -> DisplayStartOutcome<Int> in
                throw CancellationError()
            }
        }
        #expect(coordinator.isStarting(displayID: displayID) == false)

        let outcome = try await coordinator.start(displayID: displayID) { _ in .started(3) }
        guard case .started(let value) = outcome else {
            Issue.record("Expected retry to start after failed operation.")
            return
        }
        #expect(value == 3)
    }

    @Test func invalidateReturnsInvalidatedBeforeBlockedOperationCompletes() async throws {
        let coordinator = DisplayStreamStartCoordinator<Int>()
        let gate = TestEventGate("start operation")
        defer { gate.cancel() }
        let displayID: CGDirectDisplayID = 901
        var returned = false
        var callbackCompleted = false
        let task = Task { @MainActor in
            defer { returned = true }
            return try await gate.observing {
                try await coordinator.start(displayID: displayID) { _ in
                    try await gate.pauseIgnoringCancellation()
                    callbackCompleted = true
                    return .started(1)
                }
            }
        }
        defer { task.cancel(); coordinator.invalidateAll() }

        try await gate.waitForEntry()

        coordinator.invalidate(displayID: displayID)
        try #require(await waitUntil { returned }, "Invalidation did not wake the blocked start")
        let outcome = try await task.value

        if case .invalidated = outcome {
        } else {
            Issue.record("Expected invalidated outcome.")
        }

        #expect(!callbackCompleted)
        try #require(gate.release())
        try #require(await waitUntil { callbackCompleted })
        #expect(coordinator.isStarting(displayID: displayID) == false)
    }

    @Test func invalidatedOldOperationCannotCompleteNewOperationRecord() async throws {
        let coordinator = DisplayStreamStartCoordinator<Int>()
        let firstGate = TestEventGate("start operation")
        let secondGate = TestEventGate("replacement")
        defer { firstGate.cancel(); secondGate.cancel() }
        var oldCallbackCompleted = false
        let displayID: CGDirectDisplayID = 902

        var returnedStarts = 0
        let firstTask = Task { @MainActor in
            defer { returnedStarts += 1 }
            return try await firstGate.observing {
                try await coordinator.start(displayID: displayID) { _ in
                    try await firstGate.pauseIgnoringCancellation()
                    oldCallbackCompleted = true
                    return .started(1)
                }
            }
        }
        defer { firstTask.cancel(); coordinator.invalidateAll() }
        try await firstGate.waitForEntry()

        coordinator.invalidate(displayID: displayID)
        try #require(await waitUntil { returnedStarts == 1 })
        let firstOutcome = try await firstTask.value
        if case .invalidated = firstOutcome {
        } else {
            Issue.record("Expected first outcome to be invalidated.")
        }

        let secondTask = Task { @MainActor in
            defer { returnedStarts += 1 }
            return try await secondGate.observing {
                try await coordinator.start(displayID: displayID) { _ in
                    try await secondGate.pauseIgnoringCancellation()
                    return .started(2)
                }
            }
        }
        defer { secondTask.cancel() }
        try await secondGate.waitForEntry()

        #expect(firstGate.release())
        try #require(await waitUntil { oldCallbackCompleted })

        #expect(coordinator.isStarting(displayID: displayID))
        #expect(coordinator.waiterCountForTesting(displayID: displayID) == 1)

        try #require(secondGate.release())
        try #require(await waitUntil { returnedStarts == 2 })
        let secondOutcome = try await secondTask.value

        guard case .started(let value) = secondOutcome else {
            Issue.record("Expected second operation to succeed.")
            return
        }

        #expect(value == 2)
        #expect(coordinator.isStarting(displayID: displayID) == false)
    }
}
