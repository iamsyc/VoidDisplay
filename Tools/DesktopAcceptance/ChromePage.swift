import Darwin
import Foundation
import Security

// Chrome can switch to a macOS code-signing clone during startup. Bind the
// launched child to the installed code directory hash, independently of path.
struct ChromeIdentity: Equatable {
    let pid: pid_t
    let started: UInt64
    let codeHash: Data

    func matches(_ current: CandidateIdentity) -> Bool {
        current.pid == pid && current.started == started && current.codeHash == codeHash
    }
}

/// Private, off-the-record Chrome renderer. DevTools uses inherited pipes, never a browser port
/// or the user's profile. Only the verified child receives the link, after the codec probe.
@MainActor
final class ChromePage: ViewerPage {
    static let executable = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let profile: URL
    private var profileCreated = false
    private var identity: ChromeIdentity?
    private var sequence = 0
    private var pending = Data()
    private var session: String?

    init(in directory: URL) {
        profile = directory.appendingPathComponent("chrome-\(UUID().uuidString)", isDirectory: true)
    }

    func start() async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: Self.executable) else {
            throw AcceptanceFailure(.blocked, "chrome_missing")
        }
        var installed: SecStaticCode?
        let executable = URL(fileURLWithPath: Self.executable)
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &installed) == errSecSuccess, let installed else {
            throw AcceptanceFailure(.failed, "unverified_chrome")
        }
        let codeHash = try CandidateIdentity.signingHash(installed)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        profileCreated = true
        // Process only exposes stdin/stdout. Map them to Chrome's descriptors 3 and 4 before exec.
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"exec 3<&0 4>&1 </dev/null >/dev/null; exec "$@""#, "viewer", Self.executable,
                             "--user-data-dir=" + profile.path, "--headless", "--remote-debugging-pipe",
                             "--no-proxy-server", "--no-first-run", "--disable-background-networking", "--disable-sync", "--disable-extensions"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        for fd in [input.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor] {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
                throw AcceptanceFailure(.blocked, "chrome_pipe_unavailable")
            }
        }
        try process.run()
        let image: ProcessImage = try await observe("chrome_start") {
            guard self.process.isRunning else { throw AcceptanceFailure(.blocked, "chrome_unavailable") }
            guard let image = ProcessImage.read(self.process.processIdentifier),
                  URL(fileURLWithPath: image.executable).lastPathComponent == executable.lastPathComponent else { return nil }
            return image
        }
        guard ProcessImage.satisfies(image.pid, #"anchor apple generic and identifier "com.google.Chrome" and certificate leaf[subject.OU] = "EQHXZ8M8AV""#) else {
            throw AcceptanceFailure(.failed, "unverified_chrome")
        }
        identity = ChromeIdentity(pid: image.pid, started: image.started, codeHash: codeHash)
        let info = try await command("Browser.getVersion")
        let context = try await command("Target.createBrowserContext", ["disposeOnDetach": true])
        guard let version = info["product"] as? String, let id = context["browserContextId"] as? String else {
            throw AcceptanceFailure(.unknown, "chrome_context_unavailable")
        }
        let target = try await command("Target.createTarget", ["url": "about:blank", "browserContextId": id])
        guard let tab = target["targetId"] as? String,
              let page = try await command("Target.attachToTarget", ["targetId": tab, "flatten": true])["sessionId"] as? String else {
            throw AcceptanceFailure(.unknown, "chrome_target_unavailable")
        }
        session = page
        return version
    }

    private func command(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        guard let identity, process.isRunning,
              identity.matches(try CandidateIdentity.read(pid: identity.pid)) else {
            throw AcceptanceFailure(.failed, "chrome_process_changed")
        }
        sequence += 1
        var message: [String: Any] = ["id": sequence, "method": method, "params": params]
        if let session { message["sessionId"] = session }
        let packet = try JSONSerialization.data(withJSONObject: message) + Data([0])
        var sent = 0
        let writer = input.fileHandleForWriting.fileDescriptor, reader = output.fileHandleForReading.fileDescriptor
        return try await observe("chrome_command", timeout: .seconds(8), interval: .milliseconds(4)) {
            func pendingIO(_ count: Int) throws -> Bool {
                if count > 0 { return false }
                if count < 0 && (errno == EAGAIN || errno == EINTR) { return true }
                throw AcceptanceFailure(.unknown, "chrome_pipe_closed")
            }
            if sent < packet.count {
                let count = packet.withUnsafeBytes { write(writer, $0.baseAddress! + sent, packet.count - sent) }
                if try pendingIO(count) { return nil }
                sent += count
                if sent < packet.count { return nil }
            }
            var data = [UInt8](repeating: 0, count: 16384)
            let count = read(reader, &data, data.count)
            if try pendingIO(count) { return nil }
            self.pending.append(contentsOf: data.prefix(count))
            guard self.pending.count <= 1_048_576 else { throw AcceptanceFailure(.failed, "chrome_response_oversize") }
            while let end = self.pending.firstIndex(of: 0) {
                let reply = try JSONSerialization.jsonObject(with: self.pending[..<end]) as? [String: Any]
                self.pending.removeSubrange(...end)
                guard reply?["id"] as? Int == self.sequence else { continue }
                guard let result = reply?["result"] as? [String: Any], result["exceptionDetails"] == nil else {
                    throw AcceptanceFailure(.unknown, "chrome_command_failed")
                }
                return result
            }
            return nil
        }
    }

    func navigate(_ url: String) async throws {
        let result = try await command("Page.navigate", ["url": url])
        guard result["errorText"] == nil else { throw AcceptanceFailure(.unknown, "chrome_navigation_failed") }
    }

    func execute(_ script: String, args: [Any], asynchronous: Bool) async throws -> Any {
        let values = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        let fn = "(function(){\(script)\n})"
        let expression = asynchronous ? "new Promise(done=>\(fn)(...\(values),done))" : "\(fn)(...\(values))"
        let result = try await command("Runtime.evaluate", ["expression": expression, "returnByValue": true, "awaitPromise": true])
        guard let value = (result["result"] as? [String: Any])?["value"] else {
            throw AcceptanceFailure(.unknown, "chrome_sample_missing")
        }
        return value
    }

    func close() async -> Bool {
        if process.isRunning {
            session = nil
            _ = try? await command("Browser.close")
            try? input.fileHandleForWriting.close()
            _ = try? await observe("chrome_exit", timeout: .seconds(4)) { !self.process.isRunning ? true : nil }
        }
        let graceful = !process.isRunning
        guard await stopChild(process) else { return false }
        if profileCreated {
            do { try FileManager.default.removeItem(at: profile) } catch { return false }
            profileCreated = false
        }
        return graceful
    }
}
