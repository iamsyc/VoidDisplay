import CoreGraphics
import Foundation
import VoidDisplayFoundation

package enum AsyncTestTimeouts {
    package static let defaultAsyncAssertion: UInt64 = 3_000_000_000
}

/// Poll externally observable state only. The interval never decides success.
package func waitUntil(
    timeoutNanoseconds: UInt64 = AsyncTestTimeouts.defaultAsyncAssertion,
    pollNanoseconds: UInt64 = 5_000_000,
    file: StaticString = #fileID,
    line: UInt = #line,
    isolation: isolated (any Actor)? = #isolation,
    condition: () async -> Bool
) async -> Bool {
    let start = ContinuousClock.now
    let deadline = start + .nanoseconds(timeoutNanoseconds)
    var didYield = false
    while !Task.isCancelled {
        if await condition() { return true }
        let now = ContinuousClock.now
        if now >= deadline {
            print("\(file):\(line) waited \(now - start), condition still false")
            return false
        }
        // A sibling on the same actor can make progress without waiting
        // for a timer. Yield once, then use the bounded polling interval.
        if !didYield {
            didYield = true
            await Task.yield()
            continue
        }
        do { try await Task.sleep(until: min(deadline, now + .nanoseconds(pollNanoseconds)), clock: .continuous) }
        catch { return false }
    }
    return false
}

private struct ConcurrentStartFailure: Error {
    let displayID: CGDirectDisplayID
    let phase: String
    let waiters: Int
    let returned: Int
}

/// Hold acquisition until both callers joined the same start, then bound the
/// wait for both replies independently of the acquisition gate's deadline.
@MainActor
package func runConcurrentStarts<Value: Sendable>(
    displayID: CGDirectDisplayID,
    coordinator: DisplayStreamStartCoordinator<Value>,
    gate: TestEventGate,
    checkPending: () -> Void = {},
    start: @escaping @MainActor () async throws -> DisplayStartOutcome<Value>
) async throws -> (DisplayStartOutcome<Value>, DisplayStartOutcome<Value>) {
    var firstReturned = false
    var secondReturned = false
    let first = Task {
        defer { firstReturned = true }
        return try await gate.observing { try await start() }
    }
    defer {
        first.cancel()
        gate.cancel()
        if !firstReturned || !secondReturned { coordinator.invalidate(displayID: displayID) }
    }
    try await gate.waitForEntry()
    let second = Task {
        defer { secondReturned = true }
        return try await start()
    }
    defer { second.cancel() }

    @MainActor func fail(_ phase: String) async throws -> Never {
        if firstReturned { _ = try await first.value }
        if secondReturned { _ = try await second.value }
        throw ConcurrentStartFailure(
            displayID: displayID, phase: phase, waiters: coordinator.waiterCountForTesting(displayID: displayID),
            returned: (firstReturned ? 1 : 0) + (secondReturned ? 1 : 0)
        )
    }

    let joined = await waitUntil {
        firstReturned || secondReturned || coordinator.waiterCountForTesting(displayID: displayID) == 2
    }
    guard joined, !firstReturned, !secondReturned else { try await fail("joining the same start") }
    checkPending()
    guard gate.release() else { try await fail("releasing acquisition") }
    guard await waitUntil(condition: { firstReturned && secondReturned }) else { try await fail("returning both starts") }
    return try await (first.value, second.value)
}
