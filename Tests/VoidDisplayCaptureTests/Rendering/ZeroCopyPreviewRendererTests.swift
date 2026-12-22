@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
import AppKit
import AVFoundation
import CoreGraphics
import SwiftUI
import Testing
import VoidDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct ZeroCopyPreviewRendererTests {
    @Test func closedLayerHostReleasesRenderer() async throws {
        var renderer: ZeroCopyPreviewRenderer? = ZeroCopyPreviewRenderer()
        let frames = try TestCapturePreviewSession(sourcePixelSize: CGSize(width: 640, height: 360))
        frames.attachPreviewSink(try #require(renderer))
        let rendered = await waitUntil { renderer?.hasReceivedFrame == true }
        #expect(rendered)
        var window: NSWindow? = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window?.isReleasedWhenClosed = false
        window?.contentView = NSHostingView(rootView: ZeroCopyPreviewLayerView(renderer: try #require(renderer)))
        window?.orderFront(nil)
        let hosted = await waitUntil {
            window?.contentView.map(Self.containsLayerHost) == true
        }
        #expect(hosted)
        weak let releasedRenderer = renderer
        weak let releasedWindow = window
        window?.close()
        window = nil
        renderer = nil
        let released = await waitUntil { releasedWindow == nil && releasedRenderer == nil }
        #expect(released)
    }

    @Test func backgroundSubmissionRendersOnMainActorAndResumesAfterFlush() async throws {
        let renderer = ZeroCopyPreviewRenderer()
        let session = try TestCapturePreviewSession(
            sourcePixelSize: CGSize(width: 640, height: 360)
        )
        var enqueueCount = 0
        renderer.willEnqueueFrameForTesting = {
            MainActor.assertIsolated()
            enqueueCount += 1
        }

        for expectedCount in 1...2 {
            let submittedCount = await Task.detached {
                session.attachPreviewSink(renderer)
                return renderer.metricsSnapshot().receivedFrameCount
            }.value
            #expect(submittedCount == UInt64(expectedCount))

            let rendered = await waitUntil {
                renderer.metricsSnapshot().renderedFrameCount == UInt64(expectedCount)
            }
            #expect(rendered)
            #expect(enqueueCount == expectedCount)
            #expect(renderer.framePixelSize == CGSize(width: 640, height: 360))
            renderer.flush()
            #expect(!renderer.hasReceivedFrame)
            #expect(renderer.framePixelSize == .zero)
            #expect(renderer.metricsSnapshot().latestRenderLatencyMilliseconds == nil)
            #expect(renderer.metricsSnapshot().pendingSlotOccupied == false)
        }
    }

    @Test func submitFrameRendersAndPublishesMetrics() async throws {
        let renderer = ZeroCopyPreviewRenderer()
        let session = try TestCapturePreviewSession(
            sourcePixelSize: CGSize(width: 640, height: 360)
        )

        session.attachPreviewSink(renderer)

        let rendered = await waitUntil {
            await MainActor.run {
                renderer.metricsSnapshot().renderedFrameCount == 1
            }
        }

        let metrics = renderer.metricsSnapshot()
        #expect(rendered)
        #expect(renderer.hasReceivedFrame)
        #expect(renderer.framePixelSize == CGSize(width: 640, height: 360))
        #expect(metrics.receivedFrameCount == 1)
        #expect(metrics.droppedFrameCount == 0)
        #expect(metrics.pendingSlotOccupied == false)
    }

    @Test func latestFrameSlotDropsSupersededFrames() async throws {
        let renderer = ZeroCopyPreviewRenderer()
        let session = try TestCapturePreviewSession(
            sourcePixelSize: CGSize(width: 800, height: 450)
        )

        session.attachPreviewSink(renderer)
        session.attachPreviewSink(renderer)

        let settled = await waitUntil {
            await MainActor.run {
                let metrics = renderer.metricsSnapshot()
                return metrics.receivedFrameCount == 2 && metrics.renderedFrameCount >= 1
            }
        }

        let metrics = renderer.metricsSnapshot()
        #expect(settled)
        #expect(metrics.droppedFrameCount >= 1)
    }

    @Test func flushDropsFrameDequeuedBeforeEnqueue() async throws {
        let renderer = ZeroCopyPreviewRenderer()
        renderer.willEnqueueFrameForTesting = {
            renderer.willEnqueueFrameForTesting = nil
            renderer.flush()
        }
        let session = try TestCapturePreviewSession(
            sourcePixelSize: CGSize(width: 1024, height: 576)
        )

        session.attachPreviewSink(renderer)

        let settled = await waitUntil {
            await MainActor.run {
                let metrics = renderer.metricsSnapshot()
                return metrics.receivedFrameCount == 1 && metrics.pendingSlotOccupied == false
            }
        }

        let metrics = renderer.metricsSnapshot()
        #expect(settled)
        #expect(metrics.renderedFrameCount == 0)
        #expect(renderer.hasReceivedFrame == false)
    }

    @Test func pendingFrameFromANewSessionSurvivesAnOlderDrain() async throws {
        let renderer = ZeroCopyPreviewRenderer()
        let old = try TestCapturePreviewSession(sourcePixelSize: CGSize(width: 960, height: 540))
        let current = try TestCapturePreviewSession(sourcePixelSize: CGSize(width: 640, height: 480))
        renderer.willEnqueueFrameForTesting = {
            renderer.willEnqueueFrameForTesting = nil
            renderer.flush()
            current.attachPreviewSink(renderer)
        }
        old.attachPreviewSink(renderer)
        let finished = await waitUntil { renderer.metricsSnapshot().renderedFrameCount == 1 }
        #expect(finished)
        #expect(renderer.hasReceivedFrame)
        #expect(renderer.framePixelSize == CGSize(width: 640, height: 480))
        #expect(!renderer.metricsSnapshot().pendingSlotOccupied)
    }

    @Test func hostViewDoesNotDuplicateHostedLayer() {
        let view = ZeroCopyHostView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let layer = AVSampleBufferDisplayLayer()

        view.hostDisplayLayer(layer)
        view.hostDisplayLayer(layer)

        #expect(view.layer != nil)
        #expect(view.layer?.sublayers?.count == 1)
        #expect(view.layer?.sublayers?.first === layer)
    }

    private static func containsLayerHost(_ view: NSView) -> Bool {
        view is ZeroCopyHostView || view.subviews.contains(where: containsLayerHost)
    }
}
