import AppKit
import ScreenCaptureKit
import Synchronization

struct PlaybackProbe {
    let source: FrameMarker.Source
    private(set) var first: UInt32?
    private(set) var last: UInt32?
    private(set) var stale = 0

    init(source: FrameMarker.Source) { self.source = source }

    mutating func accept(_ marker: FrameMarker) throws -> Bool {
        guard marker.source.run == source.run, marker.source.target == source.target else {
            throw AcceptanceFailure(.failed, "wrong_screen_or_run")
        }
        guard marker.source.phase <= source.phase else {
            throw AcceptanceFailure(.failed, "unexpected_marker_phase")
        }
        guard marker.source.phase == source.phase else {
            stale += 1
            return false
        }
        if let last, marker.sequence < last { throw AcceptanceFailure(.failed, "frame_regression") }
        if first == nil { first = marker.sequence }
        last = marker.sequence
        return first != last
    }

    func missingFrame(explicitDenial: Bool) -> AcceptanceFailure {
        if explicitDenial { return AcceptanceFailure(.blocked, "screen_capture_denied") }
        return AcceptanceFailure(.unknown, "frame_timeout_phase_\(source.phase)_last_\(last ?? 0)_stale_\(stale)")
    }

    @MainActor static func requireProgress(
        _ panel: MarkerPanel, app: CandidateProcess, read: () async throws -> FrameMarker?
    ) async throws -> [UInt32] {
        var evidence = Self(source: panel.view.source)
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try app.checkRunning()
            try panel.validate()
            if let marker = try await read(), try evidence.accept(marker), let first = evidence.first {
                return [first, marker.sequence]
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw evidence.missingFrame(explicitDenial: !CGPreflightScreenCaptureAccess())
    }
}

/// Use an isolated window filter for the preview, even when the user brings another window to the front.
@MainActor
enum ScreenProbe {
    nonisolated private static func failure(_ error: (any Error)?) -> AcceptanceFailure {
        if let error = error as? SCStreamError, error.code == .userDeclined {
            return AcceptanceFailure(.blocked, "screen_capture_denied")
        }
        return AcceptanceFailure(.unknown, "capture_read_failed")
    }

    private static func shot(window: CGRect?, owner: pid_t?, display: UInt32?) async throws -> CGImage? {
        guard CGPreflightScreenCaptureAccess() else { throw AcceptanceFailure(.blocked, "screen_capture_denied") }
        let result = Mutex<Result<CGImage?, AcceptanceFailure>?>(nil)
        startCapture(window: window, owner: owner, display: display) { sample in
            result.withLock { $0 = sample }
        }
        let capture = try await observe("capture_callback", timeout: .seconds(5)) { result.withLock { $0 } }
        return try capture.get()
    }

    // Both external callbacks share one deadline. A late directory response must not start capture.
    nonisolated private static func startCapture(
        window: CGRect?, owner: pid_t?, display: UInt32?,
        finish: @escaping @Sendable (Result<CGImage?, AcceptanceFailure>) -> Void
    ) {
        let deadline = ContinuousClock.now + .seconds(5)
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            guard ContinuousClock.now < deadline, let content else {
                finish(.failure(failure(error)))
                return
            }
            let filter: SCContentFilter
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            if let window, let owner {
                let matching = content.windows.filter {
                    $0.owningApplication?.processID == owner && $0.frame.integral == window.integral
                }
                // AX reports the final geometry before WindowServer has presented it.
                // No match is pending under the receiver deadline. Never guess a window.
                if matching.isEmpty {
                    finish(.success(nil))
                    return
                }
                guard matching.count == 1, let preview = matching.first else {
                    finish(.failure(AcceptanceFailure(.unknown, "preview_owner_not_unique")))
                    return
                }
                filter = SCContentFilter(desktopIndependentWindow: preview)
                config.width = Int(window.width)
                config.height = Int(window.height)
            } else if let display, let source = content.displays.first(where: { $0.displayID == display }) {
                filter = SCContentFilter(display: source, excludingWindows: [])
                config.width = source.width
                config.height = source.height
            } else {
                finish(.failure(AcceptanceFailure(.failed, "source_missing")))
                return
            }
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                finish(image.map(Result.success) ?? .failure(failure(error)))
            }
        }
    }

    static func verifySource(_ panel: MarkerPanel) async throws {
        try panel.validate()
        let picture = try await shot(window: nil, owner: nil, display: panel.displayID)
        try panel.validate()
        guard let picture, let marker = FrameMarker.read(picture), marker.source == panel.view.source else {
            throw AcceptanceFailure(.failed, "source_marker_mismatch")
        }
    }

    static func preview(_ panel: MarkerPanel, app: CandidateProcess) async throws -> FrameMarker? {
        let surface = try await app.node("capture_preview_content")
        guard let window = surface.child(kAXWindowAttribute) else {
            throw AcceptanceFailure(.unknown, "preview_window_missing")
        }
        try app.verify(window)
        let bounds = try window.bounds()
        let content = try surface.bounds().offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let source = CGDisplayBounds(panel.displayID)
        let scale = min(content.width / source.width, content.height / source.height)
        let rect = CGRect(x: content.midX - source.width * scale / 2, y: content.midY - source.height * scale / 2,
                          width: source.width * scale, height: source.height * scale)
        guard let picture = try await shot(window: bounds, owner: app.pid, display: nil) else { return nil }
        guard let video = picture.cropping(to: rect.integral) else {
            throw AcceptanceFailure(.unknown, "preview_crop_failed")
        }
        return FrameMarker.read(video)
    }
}
