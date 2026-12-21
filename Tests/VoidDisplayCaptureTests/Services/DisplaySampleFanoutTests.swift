@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
import CoreGraphics
import CoreMedia
import Dispatch
import Testing
import VoidDisplayTestingSupport
import Synchronization

private struct TestSendableSampleBuffer: @unchecked Sendable {
    nonisolated(unsafe) let value: CMSampleBuffer
}

private final class SampleBufferCaptureSink: @unchecked Sendable, DisplayPreviewSink {
    private let latestBuffer = Mutex<TestSendableSampleBuffer?>(nil)

    nonisolated func submitFrame(_ sampleBuffer: CMSampleBuffer) {
        latestBuffer.withLock { $0 = TestSendableSampleBuffer(value: sampleBuffer) }
    }

    nonisolated func snapshot() -> CMSampleBuffer? {
        latestBuffer.withLock { $0?.value }
    }
}

private final class BlockingPreviewSink: @unchecked Sendable, DisplayPreviewSink {
    private let entrySemaphore = DispatchSemaphore(value: 0)
    private let releaseSemaphore = DispatchSemaphore(value: 0)
    private let hasEntered = Mutex(false)
    private let completedSubmissions = Mutex(0)

    nonisolated func submitFrame(_ _: CMSampleBuffer) {
        let shouldSignal = hasEntered.withLock { entered -> Bool in
            guard !entered else { return false }
            entered = true
            return true
        }
        if shouldSignal {
            entrySemaphore.signal()
            if releaseSemaphore.wait(timeout: .now() + .seconds(3)) != .success {
                Issue.record("First frame was never released")
            }
        }
        completedSubmissions.withLock { $0 += 1 }
    }

    nonisolated func waitForEntry(until deadline: DispatchTime) -> Bool {
        entrySemaphore.wait(timeout: deadline) == .success
    }

    nonisolated func release() {
        releaseSemaphore.signal()
    }

    nonisolated func completedFrameCount() -> Int {
        completedSubmissions.withLock { $0 }
    }
}

@MainActor
@Suite(.serialized)
struct DisplaySampleFanoutTests {
    @Test func slowSinkDoesNotBlockPublishingNewFrame() async throws {
        let first = TestSendableSampleBuffer(value: try await makeSampleBuffer())
        let second = TestSendableSampleBuffer(value: try await makeSampleBuffer())
        let fanout = DisplaySampleFanout()
        let sink = BlockingPreviewSink()
        fanout.attachPreviewSink(sink)

        // The deliberately blocked sink must not depend on cooperative tasks to release it.
        let result: (entered: Bool, published: Bool) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let publisher = DispatchQueue(label: "VoidDisplayTests.FanoutPublisher")
                let deadline = DispatchTime.now() + .nanoseconds(Int(AsyncTestTimeouts.defaultAsyncAssertion))
                publisher.async { fanout.publishPreviewFrame(first.value) }
                let entered = sink.waitForEntry(until: deadline)
                let published = DispatchSemaphore(value: 0)
                publisher.async {
                    fanout.publishPreviewFrame(second.value)
                    published.signal()
                }
                let publishedWithoutBlocking = published.wait(timeout: deadline) == .success && sink.completedFrameCount() == 0
                sink.release()
                continuation.resume(returning: (entered, publishedWithoutBlocking))
            }
        }
        #expect(result.entered)
        #expect(result.published)

        let finishedBothFrames = await waitUntil { sink.completedFrameCount() == 2 }
        #expect(finishedBothFrames)
    }

    private func makeSampleBuffer() async throws -> CMSampleBuffer {
        let session = try TestCapturePreviewSession(
            sourcePixelSize: CGSize(width: 64, height: 64)
        )
        let sink = SampleBufferCaptureSink()
        session.attachPreviewSink(sink)
        let captured = await waitUntil { sink.snapshot() != nil }
        #expect(captured)
        return try #require(sink.snapshot())
    }
}
