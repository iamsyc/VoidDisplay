import Foundation
import Synchronization

/// A one-shot rendezvous. Give each operation (and each occurrence) its own gate.
/// Both sides have deadlines, even if a failing assertion skips the release.
package final class TestEventGate: Sendable {
    package enum Failure: Error, Equatable {
        case missingEntry(String)
        case duplicateEntry(String)
        case timeout(String, lastState: String, elapsed: Duration)
    }

    private typealias Waiter = CheckedContinuation<Void, any Error>
    private struct State {
        var entries = 0
        var observers: [Waiter] = []
        var producer: Waiter?
        var failure: (any Error)?
        var released = false
    }

    private let state = Mutex(State())
    private let name: String
    private let clock: any Clock<Duration>
    private let timeout: Duration

    package init(_ name: String, clock: any Clock<Duration> = ContinuousClock(), timeout: Duration = .seconds(3)) {
        self.name = name
        self.clock = clock
        self.timeout = timeout
    }

    package var entryCount: Int { state.withLock { $0.entries } }
    package var waiterCount: Int { state.withLock { $0.observers.count + ($0.producer == nil ? 0 : 1) } }

    /// Wrap the operation that should reach pause(), so an early exit wins over its deadline.
    package func observing<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        do {
            let result = try await operation()
            fail(Failure.missingEntry(name), beforeEntryOnly: true)
            return result
        } catch {
            // Once entry is proven the caller can be superseded while its underlying
            // callback is still in flight. The test owns that callback's release.
            fail(error, beforeEntryOnly: true)
            throw error
        }
    }

    package func pause() async throws { try await suspend(producer: true) }
    /// Model a system callback which cannot be withdrawn after submission.
    package func pauseIgnoringCancellation() async throws {
        try await Task.detached { try await self.pause() }.value
    }

    package func waitForEntry() async throws { try await suspend(producer: false) }

    @discardableResult
    package func release() -> Bool {
        let waiter = state.withLock { state -> Waiter? in
            guard let waiter = state.producer else { return nil }
            state.released = true
            state.producer = nil
            return waiter
        }
        waiter?.resume()
        return waiter != nil
    }

    package func cancel() { fail(CancellationError()) }

    private func fail(_ error: any Error, beforeEntryOnly: Bool = false) {
        let pending = state.withLock { state -> [Waiter] in
            guard state.failure == nil, !state.released, !beforeEntryOnly || state.entries == 0 else { return [] }
            state.failure = error
            if let producer = state.producer { state.observers.append(producer) }
            defer {
                state.producer = nil
                state.observers.removeAll()
            }
            return state.observers
        }
        for waiter in pending { waiter.resume(throwing: error) }
    }

    private func suspend(producer: Bool) async throws {
        let timer = clock.deadlineTask(after: timeout) { [self] elapsed in
            let last = producer ? "awaiting release" : "awaiting entry"
            // An entry observer may resume after its timer. Its old deadline
            // cannot cancel a producer that has already entered.
            fail(Failure.timeout(name, lastState: last, elapsed: elapsed), beforeEntryOnly: !producer)
        }
        let result: Result<Void, any Error>
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (waiter: Waiter) in
                    state.withLock { state in
                        if let failure = state.failure {
                            waiter.resume(throwing: failure)
                        } else if producer {
                            state.entries += 1
                            guard state.entries == 1 else {
                                waiter.resume(throwing: Failure.duplicateEntry(name))
                                return
                            }
                            state.producer = waiter
                            for observer in state.observers { observer.resume() }
                            state.observers.removeAll()
                        } else if state.entries > 0 {
                            waiter.resume()
                        } else {
                            state.observers.append(waiter)
                        }
                    }
                }
            } onCancel: { self.fail(CancellationError(), beforeEntryOnly: !producer) }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        timer.cancel()
        _ = await timer.result
        try result.get()
    }
}

private extension Clock where Duration == Swift.Duration {
    func deadlineTask(after timeout: Duration, onTimeout: @escaping @Sendable (Duration) -> Void) -> Task<Void, Error> {
        let start = now
        let deadline = start.advanced(by: timeout)
        return Task {
            try await sleep(until: deadline, tolerance: nil)
            onTimeout(start.duration(to: now))
        }
    }
}
