@testable import VoidDisplayApp
@testable import VoidDisplayCapture
import AppKit
import SwiftUI
import VoidDisplayTestingSupport
import Testing

@Suite
struct CaptureDisplayWindowContentStateTests {
    @MainActor
    @Test func waitingWindowAttachesPreviewWhenIdentityArrives() async throws {
        let previewID = CapturePreviewID(rawValue: UUID())
        let actions = CapturePreviewActions(
            sessions: { [] },
            previewSession: { _ in nil },
            previewState: { _ in .restarting },
            previewIDForDisplayID: { _ in nil },
            startPreview: { _, _ in throw CancellationError() },
            attachPreviewSink: { _, _ in },
            activatePreviewSession: { _ in },
            waitForPreviewResolution: { _ in .restarting },
            retryPreview: { _ in .restarting },
            closePreview: { _ in },
            setPreviewCapturesCursor: { _, _ in }
        )
        func content(_ id: CapturePreviewID?) -> CaptureDisplayWindowRoot {
            CaptureDisplayWindowRoot(
                previewID: id,
                previewActions: actions,
                sharingStatusProvider: .init(isDisplaySharing: { _ in false })
            )
        }
        let host = NSHostingView(rootView: content(nil))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.setContentSize(NSSize(width: 640, height: 400))
        window.orderFront(nil)
        try #require(await waitUntil { window.isVisible && host.window === window })
        #expect(!(window.delegate is CapturePreviewWindowCoordinator))

        host.rootView = content(previewID)
        try #require(await waitUntil { window.delegate is CapturePreviewWindowCoordinator })
        #expect(window.isVisible && host.window === window)
    }

    @Test func missingPreviewIDWaitsForPayload() {
        let state = CaptureDisplayWindowContentState(previewID: nil)

        #expect(state == .waitingForPreviewID)
    }

    @Test func availablePreviewIDResolvesPreviewContent() {
        let previewID = CapturePreviewID(rawValue: UUID())

        #expect(CaptureDisplayWindowContentState(previewID: previewID) == .preview(previewID))
    }
}
