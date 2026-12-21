import CFNetwork
import Foundation

func hasDirectRoute(to url: URL, settings: CFDictionary?) -> Bool {
    guard let settings,
          let entries = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
          entries.count == 1 else { return false }
    return entries[0][kCFProxyTypeKey as String] as? String == kCFProxyTypeNone as String
}

/// Only the in-memory value reaches the WebDriver HTTP request. Never pass it to another process in argv.
struct ViewerLink {
    fileprivate let url: URL

    init(event: LaunchEvent, request: Int, display: UInt32, port: UInt16, localAddresses: Set<String>) throws {
        guard event.request == request, event.displayID == display else {
            throw AcceptanceFailure(.failed, "stale_or_misdirected_link")
        }
        if event.kind == "noAddress" { throw AcceptanceFailure(.blocked, "lan_address_unavailable") }
        guard event.kind == "share", let raw = event.url, let url = URL(string: raw),
              let host = url.host, localAddresses.contains(host), url.port == Int(port),
              url.scheme == "http", url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw AcceptanceFailure(.failed, "link_not_delivered_or_wrong_listener")
        }
        let route = url.pathComponents
        guard route.count == 4, route[1] == "display", let id = UInt32(route[2]), id != 0,
              String(id) == route[2], route[3].count == 64,
              route[3].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              url.path(percentEncoded: true) == "/display/\(id)/\(route[3])" else {
            throw AcceptanceFailure(.failed, "wrong_share_route")
        }
        self.url = url
    }

    static func addresses() -> Set<String> {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var result = Set<String>()
        var next = head
        while let entry = next {
            next = entry.pointee.ifa_next
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == AF_INET || address.pointee.sa_family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                result.insert(String(decoding: host.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return result
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ViewerSample: Decodable {
    struct Stats: Codable, Equatable {
        let timestamp, framesPerSecond, bitrateBps, framesDropped, presentationDrops: Double
    }
    let bits: [UInt8]
    let width, height: Int
    let expectedMilliseconds: Double?
    let readMilliseconds: Double?
    let stats: Stats?
    var marker: FrameMarker? { FrameMarker.decode(bits) }
}

@MainActor
func ownsListener(pid: pid_t, port: UInt16) async throws -> Bool {
    guard pid > 0 else { throw AcceptanceFailure(.failed, "listener_owner_missing") }
    return try await runCheck("/usr/sbin/lsof", ["-nP", "-a", "-p", String(pid), "-iTCP:\(port)", "-sTCP:LISTEN", "-t"])
}

@MainActor
protocol ViewerPage {
    func start() async throws -> String
    func navigate(_ url: String) async throws
    func execute(_ script: String, args: [Any], asynchronous: Bool) async throws -> Any
    func close() async -> Bool
}

private extension URLSession {
    static func isolated() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw AcceptanceFailure(.failed, "unexpected_http_response")
        }
        return (data, http.statusCode)
    }
}

/// Each instance owns one driver and one ephemeral Safari automation session.
@MainActor
private final class SafariPage: ViewerPage {
    private let driver = Process()
    private let port: UInt16
    private let transport: URLSession
    private var service: ProcessImage?
    private var sessionID: String?

    init(transport: URLSession) throws {
        port = try availablePort()
        self.transport = transport
    }

    private func command(_ path: String, _ body: [String: Any]?, method: String = "POST") async throws -> Any {
        guard driver.isRunning, let service, ProcessImage.read(service.pid) == service,
              let endpoint = URL(string: "http://127.0.0.1:\(port)/session" + path) else {
            throw AcceptanceFailure(.blocked, "safaridriver_not_running")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, status) = try await transport.send(request)
        let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard status == 200, let value = response?["value"] else {
            let cause = response?["value"] as? [String: Any]
            if path.isEmpty, cause?["error"] as? String == "session not created" {
                let message = (cause?["message"] as? String ?? "").lowercased()
                if message.contains("allow remote automation") || message.contains("允许远程自动化") {
                    throw AcceptanceFailure(.blocked, "safari_remote_automation_disabled")
                }
                throw AcceptanceFailure(.blocked, "safari_automation_unavailable")
            }
            throw AcceptanceFailure(.unknown, "webdriver_http_\(status)")
        }
        return value
    }

    private func listener() async throws -> ProcessImage? {
        let pipe = Pipe()
        guard try await runCheck("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"],
                                 output: pipe.fileHandleForWriting) else { return nil }
        try pipe.fileHandleForWriting.close()
        guard let data = try pipe.fileHandleForReading.read(upToCount: 64),
              let pid = pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)),
              let image = ProcessImage.read(pid) else {
            throw AcceptanceFailure(.blocked, "ambiguous_webdriver_listener")
        }
        return image
    }

    func start() async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/safaridriver") else {
            throw AcceptanceFailure(.blocked, "safaridriver_missing")
        }
        driver.executableURL = URL(fileURLWithPath: "/usr/bin/safaridriver")
        driver.arguments = ["--port", String(port)]
        driver.standardOutput = FileHandle.nullDevice
        driver.standardError = FileHandle.nullDevice
        _ = try availablePort(port)
        try driver.run()
        guard let launch = ProcessImage.read(driver.processIdentifier) else {
            throw AcceptanceFailure(.blocked, "safaridriver_unavailable")
        }
        let deadline = ContinuousClock.now + .seconds(8)
        while service == nil {
            if let image = try await listener() {
                guard image.matchesWebDriver(launchedAt: launch.started) else {
                    throw AcceptanceFailure(.blocked, "unexpected_webdriver_listener")
                }
                service = image
                break
            }
            guard driver.isRunning else { throw AcceptanceFailure(.blocked, "safaridriver_unavailable") }
            guard ContinuousClock.now < deadline else { throw AcceptanceFailure(.unknown, "timeout_safaridriver") }
            try await Task.sleep(for: .milliseconds(80))
        }
        let response = try await command("", ["capabilities": ["alwaysMatch": ["browserName": "Safari"]]])
        guard let fields = response as? [String: Any], let id = fields["sessionId"] as? String,
              !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw AcceptanceFailure(.unknown, "missing_automation_session")
        }
        sessionID = id
        let capabilities = fields["capabilities"] as? [String: Any]
        guard let browser = capabilities?["browserVersion"] as? String, !browser.isEmpty else {
            throw AcceptanceFailure(.unknown, "unknown_browser_version")
        }
        _ = try await command("/\(id)/timeouts", ["script": 4000, "pageLoad": 7000])
        return "Safari/" + browser
    }

    func navigate(_ url: String) async throws {
        if url != "about:blank" {
            guard let address = URL(string: url),
                  hasDirectRoute(to: address, settings: CFNetworkCopySystemProxySettings()?.takeRetainedValue()) else {
                throw AcceptanceFailure(.blocked, "safari_direct_route_unverified")
            }
        }
        guard let sessionID, let service, try await listener() == service else {
            throw AcceptanceFailure(.failed, "webdriver_listener_changed")
        }
        _ = try await command("/\(sessionID)/url", ["url": url])
    }

    func execute(_ script: String, args: [Any], asynchronous: Bool) async throws -> Any {
        guard let sessionID else { throw AcceptanceFailure(.failed, "viewer_not_started") }
        let method = asynchronous ? "async" : "sync"
        return try await command("/\(sessionID)/execute/\(method)", ["script": script, "args": args])
    }

    func close() async -> Bool {
        var closed = true
        if let sessionID {
            do { _ = try await command("/\(sessionID)", nil, method: "DELETE") }
            catch { closed = false }
            self.sessionID = nil
        }
        let stopped = await stopChild(driver)
        if let service {
            let gone = try? await observe("webdriver_exit", timeout: .seconds(5)) {
                ProcessImage.read(service.pid) == service ? nil : true
            }
            closed = closed && gone == true
        }
        return closed && stopped
    }
}

@MainActor
final class BrowserSession {
    private let page: any ViewerPage
    private let transport = URLSession.isolated()
    private(set) var version = ""

    init(chromeDirectory: URL? = nil) throws {
        if let chromeDirectory { page = ChromePage(in: chromeDirectory) }
        else { page = try SafariPage(transport: transport) }
    }

    func start() async throws { version = try await page.start() }

    func checkCanvas() async throws -> Bool {
        let marker = FrameMarker(source: .init(run: UInt32.random(in: 1...0xffffff), target: 1, phase: 1),
                                 sequence: 7, milliseconds: 1)
        let script = """
        const canvas = document.createElement("canvas");
        canvas.width = 100; canvas.height = 50;
        const ctx = canvas.getContext("2d");
        arguments[0].forEach((bit, i) => {
            ctx.fillStyle = bit ? "white" : "black";
            ctx.fillRect((2 + i%16)*5, (1 + Math.floor(i/16))*5, 5, 5);
        });
        \(Self.grid)
        return readGrid(canvas);
        """
        guard let bits = try await page.execute(script, args: [marker.bits], asynchronous: false) as? [UInt8],
              FrameMarker.decode(bits) == marker else { throw AcceptanceFailure(.blocked, "browser_canvas_unavailable") }

        // Check the very same Main Level 6 contract that the real viewer enforces.
        let capability = try Self.receiverProbe()
        guard let supported = try await page.execute(capability, args: [], asynchronous: false) as? Bool else {
            throw AcceptanceFailure(.unknown, "browser_codec_not_verified")
        }
        return supported
    }

    static func receiverProbe() throws -> String {
        let codec = try String(contentsOfFile: "Sources/VoidDisplaySharing/Resources/displayPageCodec.js", encoding: .utf8)
        return """
        \(codec)
        const codec = globalThis.VoidDisplayBrowser.codec;
        const capabilities = globalThis.RTCRtpReceiver?.getCapabilities?.("video");
        if (!Array.isArray(capabilities?.codecs) || !capabilities.codecs.length ||
            !capabilities.codecs.every(c => typeof c?.mimeType === "string" && c.mimeType.toLowerCase().startsWith("video/"))) {
            return null;
        }
        try {
            return codec.receiverCodecPreferences({getCapabilities: () => capabilities}, "Main Level 6", false).length > 0;
        } catch (error) {
            if (codec.isCodecRequirementError(error)) return false;
            throw error;
        }
        """
    }

    func open(_ link: ViewerLink) async throws { try await page.navigate(link.url.absoluteString) }

    func waitForRevocation() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let detached = try await self.page.execute("""
            const player = document.querySelector("video#player");
            return !!player && player.srcObject === null && player.readyState === 0;
            """, args: [], asynchronous: false)
            if detached as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw AcceptanceFailure(.failed, "active_viewer_not_revoked")
    }

    func disconnect() async throws { try await page.navigate("about:blank") }

    func status(_ link: ViewerLink) async throws -> Int {
        try await transport.send(URLRequest(url: link.url, cachePolicy: .reloadIgnoringLocalCacheData)).1
    }

    private static let grid = """
    function readGrid(input) {
        const small = document.createElement("canvas");
        small.width = 100; small.height = 50;
        const sample = small.getContext("2d");
        sample.drawImage(input,0,0,100,50);
        const pixels = sample.getImageData(0,0,100,50).data;
        const bits = [];
        for (let y=1; y<=8; ++y) for (let x=2; x<=17; ++x)
            bits.push(pixels[((y*5+2)*100 + x*5+2)*4] > 127 ? 1 : 0);
        return bits;
    }
    """

    private static let script = """
    \(grid)
    const timed = arguments[0], done = arguments[arguments.length - 1];
    const video = document.querySelector("video#player");
    if (!video || typeof video.requestVideoFrameCallback !== "function") { done("unsupported"); return; }
    if (video.readyState < 2 || video.paused) { done(null); return; }
    const token = video.requestVideoFrameCallback((_, meta) => {
        clearTimeout(limit);
        const start = performance.now();
        let frame;
        try {
            if (timed) {
                if (!window.VideoFrame || !Number.isFinite(meta.rtpTimestamp)) { done("unsupported"); return; }
                frame = new VideoFrame(video);
                const stamp = frame.metadata?.().rtpTimestamp;
                if (!Number.isFinite(stamp)) { done("unsupported"); return; }
                if (stamp !== meta.rtpTimestamp) { done("mismatch"); return; }
            }
            const bits = readGrid(frame || video);
            const diagnostics = window.VoidDisplayBrowser?.stats?.getLatestDiagnostics();
            const interval = diagnostics?.interval;
            const keys = ["framesPerSecond","bitrateBps","framesDropped","presentationDrops"];
            const stats = interval && keys.every(key => Number.isFinite(interval[key]))
                ? {timestamp: diagnostics.timestamp, ...Object.fromEntries(keys.map(key => [key,interval[key]]))} : null;
            done({bits, width: video.videoWidth, height: video.videoHeight, stats,
                  expectedMilliseconds: timed ? performance.timeOrigin + meta.expectedDisplayTime : null,
                  readMilliseconds: performance.now() - start});
        } catch { done("unsupported"); }
        finally { frame?.close(); }
    });
    const limit = setTimeout(() => { video.cancelVideoFrameCallback(token); done(null); }, 1800);
    """

    private(set) var timestampMismatches = 0

    func sample(timed: Bool = false) async throws -> ViewerSample? {
        let value = try await page.execute(Self.script, args: [timed], asynchronous: true)
        if value is NSNull { return nil }
        if value as? String == "mismatch" { timestampMismatches += 1; return nil }
        if value is String { throw AcceptanceFailure(.blocked, timed ? "frame_timing_unavailable" : "canvas_unavailable") }
        return try JSONDecoder().decode(ViewerSample.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func close() async -> Bool {
        defer { transport.invalidateAndCancel() }
        return await page.close()
    }
}
