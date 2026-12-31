import Testing
import VoidDisplayTestingSupport
@testable import VoidDisplaySharing

extension ScreenEncoderFrameQueueTests {
    @Test func frameQueueStateExploration() throws {
        let paths = [1, 2].map { exploredPaths(capacity: $0) }
        #expect(paths == [9280, 61440])
        for capacity in 1...2 {
            try checkSessionBoundary(capacity: capacity)
        }
    }

    // Mirror didEncode: look up the frame, complete it, reserve the waiting
    // image, then deliver the callback. The callback can restart the encoder.
    private func checkSessionBoundary(capacity: Int) throws {
        var queue = FrameQueue(capacity: capacity)
        queue.start()
        let generation = queue.generation
        let initial = queue.enqueue(1, keyframe: false)
        var current = try #require(initial)
        if capacity == 2 { try #require(queue.enqueue(2, keyframe: false) != nil) }

        for frame in 3...4 {
            try #require(queue.enqueue(frame, keyframe: false) == nil)
            if frame == 3 {
                // Failed conversions must preserve the waiting image and latch
                // the keyframe request for exactly one submission.
                queue.inputFailed(keyframe: true)
                queue.inputFailed()
            }
            try #require(queue.submission(current.id) == current)
            try #require(queue.complete(current.id, as: .output) == current)
            let resumed = queue.takePending()
            current = try #require(resumed)
            try #require(current.frame == frame && current.keyframe == (frame == 3))
            queue.callbackRejected(generation: generation)
        }

        try #require(queue.enqueue(5, keyframe: true) == nil)
        queue.stop()
        let stopped = ScreenEncoderDiagnostics(
            inputFrames: capacity + 5, submittedFrames: capacity + 2, deferredFrames: 3,
            resumedFrames: 2, inputFailures: 2, outputFrames: 2, callbackRejections: 2,
            releasedFrames: capacity, releasedPendingFrames: 1, peakInFlightFrames: capacity
        )
        try #require(queue.diagnostics == stopped)

        queue.start()
        try #require(queue.diagnostics == ScreenEncoderDiagnostics())
        let restarted = queue.enqueue(6, keyframe: false)
        let fresh = try #require(restarted)
        try #require(fresh.id > current.id && !fresh.keyframe)
        let before = queue
        try #require(queue.submission(current.id) == nil)
        try #require(queue.complete(current.id, as: .hardwareDrop) == nil)
        queue.callbackRejected(generation: generation)
        try #require(queue == before)
    }

    // Four inputs can replace a waiting frame even when two slots are active.
    private func exploredPaths(capacity: Int) -> Int {
        var leaves = 0
        var memo: [FrameSchedule: Int] = [:]
        // The four-input matrix visits 520 and 1,477 distinct nonempty states.
        // Leaving room for the next insertion avoids rehashing complete queues.
        if !StateExploration.exhaustive { memo.reserveCapacity(capacity == 1 ? 520 : 1477) }
        for keyframe in 1...4 {
            var path: [QueueEvent] = []
            var schedule = FrameSchedule(capacity: capacity, keyframe: keyframe, queue: FrameQueue(capacity: capacity))
            schedule.queue.start()
            do {
                leaves += try schedule.explore(memo: &memo, path: &path)
            } catch {
                Issue.record("capacity=\(capacity) keyframe=\(keyframe) prefix=\(Array(path.reversed())) failure=\(error)")
                return 0
            }
        }
        return leaves
    }
}

private typealias FrameQueue = ScreenEncoderFrameQueue<Int>

private enum QueueEvent: CustomStringConvertible {
    case input(Int)
    case complete(Int, FrameQueue.Completion)

    var description: String {
        switch self {
        case .input(let frame): "input(\(frame))"
        case .complete(let frame, let outcome): "complete(\(frame), \(outcome))"
        }
    }
}

// Branch only at the serial executor boundary. A callback drains a pending
// frame immediately. Record events only while unwinding a failing branch.
private struct FrameSchedule: Hashable {
    enum Violation: Error { case accounting, callback, submission, keyframe, outcome }

    static let outcomes: [FrameQueue.Completion] = [.output, .hardwareDrop, .outputFailure, .compressionFailure]

    let capacity: Int
    // Once consumed, no future decision depends on the original request position.
    var keyframe: Int?
    var queue: FrameQueue
    var inputs = 0
    // At most two in-flight frames. Keep both slots inline when branching.
    var first: FrameQueue.Submission?
    var second: FrameQueue.Submission?
    var count: Int { second != nil ? 2 : (first != nil ? 1 : 0) }
    var waiting = false
    var requested = false

    func explore(memo: inout [Self: Int], path: inout [QueueEvent]) throws -> Int {
        let count = self.count
        let stats = queue.diagnostics
        let completed = stats.outputFrames + stats.compressionFailures + stats.hardwareDrops + stats.outputFailures
        guard stats.inputFrames == inputs, stats.inFlightFrames == count,
              stats.pendingFrames == (waiting ? 1 : 0),
              stats.submittedFrames == completed + count,
              inputs == stats.submittedFrames + stats.capacityDrops + stats.pendingFrames,
              stats.deferredFrames == stats.resumedFrames + stats.capacityDrops + stats.pendingFrames
        else { throw Violation.accounting }

        if inputs == 4 && count == 0 { return 1 }
        // The key includes the complete queue and the independent model.
        // Only nonempty queues can branch on a completion. The exhaustive
        // run visits all paths without caching suffixes.
        let reuse = count > 0 && !StateExploration.exhaustive
        if reuse, let leaves = memo[self] { return leaves }
        var leaves = 0
        if inputs < 4 {
            do {
                var next = self
                next.inputs += 1
                let request = next.inputs == keyframe
                if request { next.keyframe = nil }
                next.requested = requested || request
                let submitted = next.queue.enqueue(next.inputs, keyframe: request)
                next.waiting = count == capacity
                if next.waiting {
                    guard submitted == nil else { throw Violation.submission }
                } else {
                    try next.accept(submitted)
                }
                leaves += try next.explore(memo: &memo, path: &path)
            } catch {
                path.append(.input(inputs + 1))
                throw error
            }
        }
        for index in 0..<count {
            guard let frame = index == 0 ? first : second else { throw Violation.submission }
            for outcome in Self.outcomes {
                do {
                    var next = self
                    guard let returned = next.queue.complete(frame.id, as: outcome),
                          returned.frame == frame.frame, returned.keyframe == frame.keyframe,
                          next.queue.submission(frame.id) == nil else { throw Violation.callback }
                    let after = next.queue.diagnostics
                    let counted: Bool
                    switch outcome {
                    case .output: counted = after.outputFrames == stats.outputFrames + 1
                    case .hardwareDrop: counted = after.hardwareDrops == stats.hardwareDrops + 1
                    case .outputFailure: counted = after.outputFailures == stats.outputFailures + 1
                    case .compressionFailure: counted = after.compressionFailures == stats.compressionFailures + 1
                    }
                    guard counted else { throw Violation.outcome }
                    if index == 0 { next.first = second }
                    next.second = nil
                    if outcome != .output && frame.keyframe { next.requested = true }
                    let resumed = next.queue.takePending()
                    if waiting {
                        try next.accept(resumed)
                        next.waiting = false
                    } else if resumed != nil {
                        throw Violation.submission
                    }
                    leaves += try next.explore(memo: &memo, path: &path)
                } catch {
                    path.append(.complete(frame.frame, outcome))
                    throw error
                }
            }
        }
        if reuse { memo[self] = leaves }
        return leaves
    }

    // The only eligible image is the latest input. A failed keyframe request
    // belongs to the next submission, including a replacement pending image.
    mutating func accept(_ submission: FrameQueue.Submission?) throws {
        guard let submission, submission.frame == inputs else { throw Violation.submission }
        guard submission.keyframe == requested else { throw Violation.keyframe }
        if first == nil {
            first = submission
        } else {
            guard second == nil else { throw Violation.submission }
            second = submission
        }
        requested = false
    }
}
