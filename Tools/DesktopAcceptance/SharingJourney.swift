import ApplicationServices
import AppKit
import VoidDisplayVirtualDisplay

@MainActor
final class SharingJourney {
    private let displays: DisplayJourney
    private var app: CandidateProcess { displays.app }
    private let directory: URL
    private var chromeDirectory: URL?
    private(set) var receiver: String?
    private var browser: BrowserSession?
    private var revokedViewer: BrowserSession?
    private var panels: [MarkerPanel] = []
    private var request = 0
    private(set) var frames: [String: [UInt32]] = [:]
    private(set) var diagnostics: ViewerSample.Stats?
    private var browserReleased = true

    init(_ displays: DisplayJourney, directory: URL) {
        self.displays = displays
        self.directory = directory
    }

    private func checkCapture() throws {
        try app.checkRunning()
        guard app.permission, CGPreflightScreenCaptureAccess(),
              app.lookup("home_header_screen_recording_permission_status") == nil else {
            throw AcceptanceFailure(.blocked, "screen_capture_denied")
        }
        for panel in panels { try panel.validate() }
    }

    private func preflight() async throws {
        do {
            try checkCapture()
        } catch let failure as AcceptanceFailure where failure.reason == "screen_capture_denied" {
            displays.record("capture_blocked_before_test")
            throw failure
        }
        let probe = try BrowserSession()
        browser = probe
        do {
            try await probe.start()
        } catch let failure as AcceptanceFailure where failure.reason == "safari_remote_automation_disabled" {
            displays.record("automation_blocked_before_viewing")
            throw failure
        }
        let supported = try await probe.checkCanvas()
        browserReleased = await probe.close()
        browser = nil
        guard browserReleased else { throw AcceptanceFailure(.failed, "safari_probe_cleanup_failed") }
        displays.record("safari_canvas_verified")
        if !supported {
            displays.record("safari_main_level6_unavailable")
            guard FileManager.default.isExecutableFile(atPath: ChromePage.executable) else {
                throw AcceptanceFailure(.blocked, "chrome_missing")
            }
            chromeDirectory = directory
        }
    }

    private func install(_ sources: [VirtualDisplayConfig]) async throws {
        let run = UInt32.random(in: 1...0xffffff)
        for (index, config) in sources.enumerated() {
            let id = try await displays.online(config)
            let panel = try await MarkerPanel(displayID: id, serial: config.serialNum, run: run, target: UInt8(index + 1))
            panels.append(panel)
            try await observe("marker_presented") { panel.view.sequence > 0 ? () : nil } as Void
            try await ScreenProbe.verifySource(panel)
        }
    }

    private func pressMediaControl(_ id: String, for config: VirtualDisplayConfig, sharing: Bool? = nil) async throws {
        let deck = try await app.node("studio_display_deck")
        let button: AXUIElement = try await observe("enabled_media_control") {
            try self.app.checkRunning()
            guard let item = deck.match(id), item.enabled else { return nil }
            return item
        }
        try checkCapture()
        guard deck.match("studio_selected_display_title")?.text == config.displayName,
              sharing == nil || (deck.match("studio_inline_share_bar") != nil) == sharing else {
            throw AcceptanceFailure(.failed, "changed_media_target")
        }
        try app.press(button)
    }

    private func startSharing(_ config: VirtualDisplayConfig, on panel: MarkerPanel) async throws -> ViewerLink {
        try await displays.select(config)
        guard try displays.liveID(config) == panel.displayID else { throw AcceptanceFailure(.failed, "wrong_display") }
        try checkCapture()
        try await ScreenProbe.verifySource(panel)
        if request == 0 { _ = try availablePort(app.port) }
        try await pressMediaControl("home_web_view_button", for: config, sharing: false)
        request += 1
        let event: LaunchEvent
        do {
            event = try await app.event()
        } catch {
            try checkCapture()
            if app.lookup("studio_share_address") != nil { throw AcceptanceFailure(.failed, "link_delivery_failed") }
            throw error
        }
        let link = try ViewerLink(event: event, request: request, display: panel.displayID,
                                  port: app.port, localAddresses: ViewerLink.addresses())
        guard try await ownsListener(pid: app.pid, port: app.port) else {
            throw AcceptanceFailure(.failed, "listener_ownership_unverified")
        }
        try await app.node("studio_inline_share_bar")
        return link
    }

    private func stopSharing(_ config: VirtualDisplayConfig) async throws {
        try await displays.select(config)
        try await app.node("studio_inline_share_bar")
        try await pressMediaControl("home_web_view_button", for: config, sharing: true)
        try await app.waitGone("studio_inline_share_bar")
    }

    private func waitForViewerCount(_ count: Int) async throws {
        try await observe("viewer_count_\(count)") {
            try self.checkCapture()
            guard let text = self.app.lookup("studio_viewer_count")?.text else { return nil }
            // Compare the count across media baselines independently of the unit label.
            let viewers = text == "Waiting for connections" ? 0 : text.split(separator: " ").first.flatMap { Int($0) }
            return viewers == count ? () : nil
        } as Void
    }

    private func setPreview(_ enabled: Bool, on config: VirtualDisplayConfig) async throws {
        try await displays.select(config)
        try checkCapture()
        try await pressMediaControl("home_open_preview_button", for: config)
        if enabled { try await app.node("capture_preview_content") }
        else { try await app.waitGone("capture_preview_content") }
    }

    private func readPreview(_ panel: MarkerPanel, key: String) async throws {
        frames[key] = try await PlaybackProbe.requireProgress(panel, app: app) {
            try self.checkCapture()
            return try await ScreenProbe.preview(panel, app: self.app)
        }
        displays.record(key)
    }

    private func readViewer(_ browser: BrowserSession, _ panel: MarkerPanel, key: String) async throws {
        frames[key] = try await PlaybackProbe.requireProgress(panel, app: app) {
            try self.checkCapture()
            let sample = try await browser.sample()
            if let stats = sample?.stats { self.diagnostics = stats }
            return sample?.marker
        }
        displays.record(key)
    }

    private func startViewer(_ viewer: BrowserSession, link: ViewerLink) async throws {
        try await viewer.start()
        receiver = viewer.version
        if chromeDirectory != nil {
            guard try await viewer.checkCanvas() else { throw AcceptanceFailure(.blocked, "chrome_main_level6_unavailable") }
            displays.record("chrome_canvas_verified")
        }
        try checkCapture()
        guard try await ownsListener(pid: app.pid, port: app.port), try await viewer.status(link) == 200 else {
            throw AcceptanceFailure(.failed, "shared_route_unavailable")
        }
        try await viewer.open(link)
        try await waitForViewerCount(1)
        _ = try app.readHelpers()
    }

    func checkPlayback() async throws {
        // Browser setup is independent of native preview and HTTP revocation.
        // Preserve a proven Safari blocker even if those checks succeed.
        var blocker: AcceptanceFailure?
        do {
            try await preflight()
        } catch let failure as AcceptanceFailure where failure.status == .blocked &&
            (failure.reason.hasPrefix("safari") || failure.reason == "browser_canvas_unavailable" || failure.reason == "chrome_missing") {
            guard await closeBrowser() else { throw AcceptanceFailure(.failed, "safari_probe_cleanup_failed") }
            blocker = failure
            displays.record(failure.reason)
        }
        try checkCapture()
        let pair = try await displays.pair()
        try await install(pair)
        let target = panels[0], other = panels[1]
        try await setPreview(true, on: pair[0])
        try await readPreview(target, key: "local_preview")
        let link = try await startSharing(pair[0], on: target)
        let viewer = try BrowserSession(chromeDirectory: chromeDirectory)
        browser = viewer
        if blocker == nil {
            try await startViewer(viewer, link: link)
            try await readPreview(target, key: "preview_updates")
            try await readViewer(viewer, target, key: "viewer_updates")
            try await setPreview(false, on: pair[0])
            target.view.advancePhase()
            try await readViewer(viewer, target, key: "viewer_after_preview_close")

            try await setPreview(true, on: pair[0])
            try await readPreview(target, key: "reopened_preview")
            if let stats = try await viewer.sample()?.stats { diagnostics = stats }
            try await viewer.disconnect()
            try await waitForViewerCount(0)
            target.view.advancePhase()
            try await readPreview(target, key: "preview_after_disconnect")
        }
        try await setPreview(false, on: pair[0])

        let survivor = try await startSharing(pair[1], on: other)
        guard try await ownsListener(pid: app.pid, port: app.port),
              try await viewer.status(link) == 200, try await viewer.status(survivor) == 200 else {
            throw AcceptanceFailure(.failed, "shared_route_unavailable")
        }
        displays.record("two_live_routes")
        if blocker == nil {
            try await viewer.open(survivor)
            try await waitForViewerCount(1)
            try await readViewer(viewer, other, key: "second_viewer")
            // Safari WebDriver has one session. Keep B playing while an isolated Chrome viewer rejoins A.
            try await displays.select(pair[0])
            let active = try BrowserSession(chromeDirectory: directory)
            revokedViewer = active
            try await active.start()
            guard try await active.checkCanvas() else { throw AcceptanceFailure(.blocked, "chrome_main_level6_unavailable") }
            try checkCapture()
            guard try await ownsListener(pid: app.pid, port: app.port) else {
                throw AcceptanceFailure(.failed, "listener_ownership_unverified")
            }
            try await active.open(link)
            try await waitForViewerCount(1)
            try await readViewer(active, target, key: "active_before_revoke")
        }
        try await stopSharing(pair[0])
        guard try await ownsListener(pid: app.pid, port: app.port), try await viewer.status(link) == 404,
              try await viewer.status(survivor) == 200 else {
            throw AcceptanceFailure(.failed, "revocation_not_verified")
        }
        displays.record("revoked_404")
        if let revokedViewer {
            try await revokedViewer.waitForRevocation()
            displays.record("active_viewer_detached")
        }
        if blocker == nil {
            other.view.advancePhase()
            try await readViewer(viewer, other, key: "other_viewer_updates")
            try await viewer.disconnect()
        }
        try await displays.select(pair[1])
        try await waitForViewerCount(0)
        try await stopSharing(pair[1])
        try await verifyListenerClosed()
        if let blocker { throw blocker }
    }

    func sampleMedia<Result>(_ measure: (BrowserSession, MarkerPanel) async throws -> Result) async throws -> Result {
        try await preflight()
        let screen = try await displays.create(1)
        try await install([screen])
        let link = try await startSharing(screen, on: panels[0])
        let viewer = try BrowserSession(chromeDirectory: chromeDirectory)
        browser = viewer
        try await startViewer(viewer, link: link)
        try await readViewer(viewer, panels[0], key: "media_viewer")
        let result = try await measure(viewer, panels[0])
        try await viewer.disconnect()
        try await waitForViewerCount(0)
        try await stopSharing(screen)
        try await verifyListenerClosed()
        return result
    }

    private func verifyListenerClosed() async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while try await ownsListener(pid: app.pid, port: app.port) {
            guard ContinuousClock.now < deadline else { throw AcceptanceFailure(.failed, "listener_still_active") }
            try await Task.sleep(for: .milliseconds(100))
        }
        try app.checkRunning()
        displays.record("listener_released")
    }

    func closeBrowser() async -> Bool {
        if let revokedViewer {
            browserReleased = await revokedViewer.close() && browserReleased
            self.revokedViewer = nil
        }
        if let browser {
            browserReleased = await browser.close() && browserReleased
            self.browser = nil
        }
        return browserReleased
    }

    // Keep marker panels opaque until the candidate and all of its shares have stopped.
    func removePanels() {
        for panel in panels { panel.close() }
        panels.removeAll()
    }
}
