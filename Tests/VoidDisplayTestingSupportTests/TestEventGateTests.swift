import Testing
import VoidDisplayTestingSupport

struct TestEventGateTests {
    @Test(arguments: [true, false])
    func eitherSideMayArriveFirst(producerFirst: Bool) async throws {
        let gate = TestEventGate("create[1]")
        let first = Task { try await (producerFirst ? gate.pause() : gate.waitForEntry()) }
        try #require(await waitUntil { gate.waiterCount == 1 })
        let second = Task { try await (producerFirst ? gate.waitForEntry() : gate.pause()) }
        try await (producerFirst ? second : first).value
        #expect(gate.entryCount == 1)
        #expect(gate.release())
        #expect(!gate.release())
        try await (producerFirst ? first : second).value
        #expect(gate.waiterCount == 0)
        await #expect(throws: TestEventGate.Failure.duplicateEntry("create[1]")) { try await gate.pause() }
        #expect(gate.entryCount == 2)
    }

    @MainActor @Test(arguments: [true, false])
    func deadlineWakesBothSidesAndRejectsLateEntry(producer: Bool) async throws {
        let clock = ManualTestClock()
        let gate = TestEventGate("catalog[2]", clock: clock)
        var returned = false
        let task = Task {
            defer { returned = true }
            try await (producer ? gate.pause() : gate.waitForEntry())
        }
        defer { gate.cancel(); task.cancel() }
        try #require(await waitUntil { clock.pendingSleepCount == 1 && gate.waiterCount == 1 })
        clock.advance(by: .seconds(3))
        try #require(await waitUntil { returned }, "Gate did not wake at its manual deadline")
        let reason = TestEventGate.Failure.timeout(
            "catalog[2]", lastState: producer ? "awaiting release" : "awaiting entry", elapsed: .seconds(3)
        )
        await #expect(throws: reason) { try await task.value }
        await #expect(throws: reason) { try await gate.pause() }
        #expect(!gate.release())
        #expect(gate.waiterCount == 0)
        #expect(clock.pendingSleepCount == 0)
    }

    @MainActor @Test(arguments: [true, false])
    func terminalStateBeforeEntryPreservesFirstCause(throwsError: Bool) async throws {
        struct DriverFailure: Error {}
        let clock = ManualTestClock()
        let gate = TestEventGate("driver", clock: clock)
        var returned = 0
        let task = Task {
            defer { returned += 1 }
            try await gate.observing {
                if throwsError { throw DriverFailure() }
            }
        }
        let observer = Task {
            defer { returned += 1 }
            try await gate.waitForEntry()
        }
        defer { gate.cancel(); task.cancel(); observer.cancel() }
        try #require(await waitUntil { returned == 2 }, "The observer must finish without advancing manual time")
        if throwsError {
            await #expect(throws: DriverFailure.self) { try await observer.value }
            await #expect(throws: DriverFailure.self) { try await task.value }
        } else {
            await #expect(throws: TestEventGate.Failure.missingEntry("driver")) { try await observer.value }
            try await task.value
        }
        #expect(gate.waiterCount == 0)
        #expect(clock.pendingSleepCount == 0)
    }

    @MainActor @Test func delayedTimerReportsElapsedTimeAndPreservesTheFirstFailure() async throws {
        let clock = ManualTestClock()
        let gate = TestEventGate("mode change", clock: clock)
        var returned = false
        let waiting = Task {
            defer { returned = true }
            try await gate.waitForEntry()
        }
        defer { gate.cancel(); waiting.cancel() }
        try #require(await waitUntil { clock.pendingSleepCount == 1 && gate.waiterCount == 1 })
        clock.advance(by: .seconds(4))
        try #require(await waitUntil { returned }, "The delayed timer did not wake the observer")
        let reason = TestEventGate.Failure.timeout("mode change", lastState: "awaiting entry", elapsed: .seconds(4))
        await #expect(throws: reason) { try await waiting.value }
        gate.cancel()
        await #expect(throws: reason) { try await gate.pause() }
        #expect(clock.pendingSleepCount == 0)
        #expect(gate.waiterCount == 0)
    }

    @Test func cancellationWhilePollingStopsWithoutFurtherSamples() async throws {
        let entered = TestEventGate("sample")
        defer { entered.cancel() }
        let task = Task {
            await waitUntil {
                try? await entered.pause()
                return false
            }
        }
        try await entered.waitForEntry()
        task.cancel()
        #expect(!(await task.value))
        #expect(entered.waiterCount == 0)
        #expect(entered.entryCount == 1)
    }

    @Test func cancellationRacingReleaseCompletesExactlyOnce() async throws {
        let gate = TestEventGate("demand")
        let task = Task { try await gate.pause() }
        try await gate.waitForEntry()
        async let released = gate.release()
        task.cancel()
        if await released { try await task.value }
        else { await #expect(throws: CancellationError.self) { try await task.value } }
        #expect(gate.waiterCount == 0)
        #expect(!gate.release())
    }

    @Test func cancellingEntryWaitRejectsLateProducer() async throws {
        let gate = TestEventGate("demand")
        let waiter = Task { try await gate.waitForEntry() }
        try #require(await waitUntil { gate.waiterCount == 1 })
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        await #expect(throws: CancellationError.self) { try await gate.pause() }
        #expect(gate.waiterCount == 0)
    }
}
