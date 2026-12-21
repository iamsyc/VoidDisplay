import AppKit
import ApplicationServices
import Security
import VoidDisplayFoundation

struct SignedBuild: Decodable, Equatable {
    let status, bundleIdentifier, teamIdentifier, signingAuthority: String
    let appPath, displayHostPath, sourceFingerprint: String
    let appSha256, hostSha256: String

    var executable: String { appPath + "/Contents/MacOS/VoidDisplay" }

    func validate(root: URL, team: String) throws {
        let expected = root.path + "/xcode-build/DerivedData/Build/Products/Debug/VoidDisplay.app"
        guard status == "passed", bundleIdentifier == PersistenceContext.acceptanceBundleIdentifier,
              teamIdentifier == team, signingAuthority.hasPrefix("Apple Development: "),
              appPath == expected, displayHostPath == expected + "/Contents/MacOS/VoidDisplayHost",
              [appSha256, hostSha256, sourceFingerprint].allSatisfy({ $0.count == 64 && $0.allSatisfy(\.isHexDigit) }) else {
            throw AcceptanceFailure(.failed, "invalid_signed_summary")
        }
    }
}

/// Track only the child images actually launched by our app. A path or a recycled PID
/// alone cannot identify a process still belonging to this run.
struct ProcessImage: Hashable {
    let pid: pid_t
    let started: UInt64
    let executable: String

    // WebDriver uses a launchd-managed HTTP service. Require a new, signed
    // instance on the requested port before delivering any viewing link.
    func matchesWebDriver(launchedAt start: UInt64) -> Bool {
        started >= start && Self.isAppleService(pid, "com.apple.WebDriver.HTTPService") && Self.read(pid) == self
    }

    static func isAppleService(_ pid: pid_t, _ identifier: String) -> Bool {
        satisfies(pid, "anchor apple and identifier \"\(identifier)\"")
    }

    static func satisfies(_ pid: pid_t, _ identity: String) -> Bool {
        var guest: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }

    static func read(_ pid: pid_t) -> Self? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        var path = [UInt8](repeating: 0, count: 4096)
        let used = proc_pidpath(pid, &path, UInt32(path.count))
        guard used > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Self(pid: pid, started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec,
                    executable: String(decoding: path.prefix(while: { $0 != 0 }), as: UTF8.self))
    }
}

struct CandidateIdentity: Equatable {
    let pid: pid_t
    let started: UInt64
    let executable: String
    let codeHash: Data

    func verify(expected: Self, windowOwner: pid_t?) throws {
        guard self == expected, windowOwner == pid else {
            throw AcceptanceFailure(.failed, "wrong_running_image_or_window")
        }
    }

    static func read(pid: pid_t) throws -> Self {
        guard let running = ProcessImage.read(pid) else {
            throw AcceptanceFailure(.failed, "cannot_read_process")
        }
        var guest: SecCode?
        var code: SecStaticCode?
        let attr = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attr, [], &guest) == errSecSuccess, let guest,
              SecCodeCheckValidity(guest, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code else {
            throw AcceptanceFailure(.failed, "cannot_identify_candidate")
        }
        return Self(pid: pid, started: running.started, executable: running.executable, codeHash: try signingHash(code))
    }

    static func signingHash(_ code: SecStaticCode, build: SignedBuild? = nil) throws -> Data {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let attributes = info as? [String: Any],
              let hash = attributes[kSecCodeInfoUnique as String] as? Data else {
            throw AcceptanceFailure(.failed, "signing_information_missing")
        }
        if let build {
            guard attributes[kSecCodeInfoTeamIdentifier as String] as? String == build.teamIdentifier,
                  let leaf = (attributes[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
                  SecCertificateCopySubjectSummary(leaf) as String? == build.signingAuthority else {
                throw AcceptanceFailure(.failed, "wrong_signing_identity")
            }
        }
        return hash
    }
}

struct PinnedCandidate {
    let summary: URL
    let summaryHash: String
    let build: SignedBuild
    let codeHash: Data

    private static func load(_ url: URL) throws -> SignedBuild {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SignedBuild.self, from: Data(contentsOf: url))
    }

    @MainActor init(_ file: URL) async throws {
        summary = file.standardizedFileURL.resolvingSymlinksInPath()
        let root = summary.deletingLastPathComponent()
        guard summary.lastPathComponent == "signed-runtime-summary.json" else {
            throw AcceptanceFailure(.failed, "wrong_summary_path")
        }
        try await Self.checkLocks(root)
        summaryHash = try sha256(summary)
        build = try Self.load(summary)
        let team = ProcessInfo.processInfo.environment["VOIDDISPLAY_DEVELOPMENT_TEAM_IDENTIFIER"] ?? "6HCGZ4HUVA"
        try build.validate(root: root, team: team)
        codeHash = try Self.verifySignatures(build)
    }

    @MainActor private static func checkLocks(_ root: URL) async throws {
        guard try await runCheck("/bin/bash", ["scripts/lib/ui_test_session.sh", "validate-acceptance", root.path]) else {
            throw AcceptanceFailure(.blocked, "desktop_or_output_lock_unowned")
        }
    }

    @MainActor func revalidate() async throws {
        try await Self.checkLocks(summary.deletingLastPathComponent())
        guard try sha256(summary) == summaryHash, try Self.verifySignatures(build) == codeHash else {
            throw AcceptanceFailure(.failed, "pinned_build_changed")
        }
    }

    private static func verifySignatures(_ build: SignedBuild) throws -> Data {
        func verify(_ path: String, executable: String, digest: String, identifier: String) throws -> Data {
            let url = URL(fileURLWithPath: path)
            let binary = URL(fileURLWithPath: executable)
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let anchor = "identifier \"\(identifier)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1]"
            let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
            guard url.resolvingSymlinksInPath().path == path, binary.resolvingSymlinksInPath().path == executable,
                  try sha256(binary) == digest,
                  SecRequirementCreateWithString(anchor as CFString, [], &requirement) == errSecSuccess,
                  let requirement, SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
                throw AcceptanceFailure(.failed, "signature_or_binary_changed")
            }
            return try CandidateIdentity.signingHash(code, build: build)
        }
        _ = try verify(build.displayHostPath, executable: build.displayHostPath,
                       digest: build.hostSha256, identifier: "VoidDisplayHost")
        return try verify(build.appPath, executable: build.executable,
                          digest: build.appSha256, identifier: build.bundleIdentifier)
    }
}

@MainActor
func stopChild(_ process: Process) async -> Bool {
    if !process.isRunning { return true }
    process.terminate()
    if (try? await observe("child_exit", timeout: .seconds(3), { process.isRunning ? nil : true })) != nil {
        return true
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    return (try? await observe("child_killed", timeout: .seconds(3), { process.isRunning ? nil : true })) == true
}

@MainActor
func runCheck(_ executable: String, _ args: [String], output: FileHandle = .nullDevice) async throws -> Bool {
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: executable)
    helper.arguments = args
    helper.standardOutput = output
    helper.standardError = FileHandle.nullDevice
    try helper.run()
    do {
        return try await observe("helper_exit") {
            if helper.isRunning { return nil }
            guard helper.terminationReason == .exit, [0, 1].contains(helper.terminationStatus) else {
                throw AcceptanceFailure(.unknown, "helper_abnormal_exit")
            }
            return helper.terminationStatus == 0
        }
    } catch {
        _ = await Task { @MainActor in await stopChild(helper) }.value
        throw error
    }
}

/// Bind without SO_REUSEPORT. The candidate must still prove it owns the actual listener.
func availablePort(_ requested: UInt16 = 0) throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw AcceptanceFailure(.blocked, "tcp_socket_unavailable") }
    defer { close(fd) }
    var address = sockaddr_in()
    var size = socklen_t(MemoryLayout.size(ofValue: address))
    address.sin_family = sa_family_t(AF_INET)
    address.sin_len = UInt8(size)
    address.sin_port = requested.bigEndian
    let port = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> UInt16? in
            guard bind(fd, pointer, size) == 0, getsockname(fd, pointer, &size) == 0 else { return nil }
            return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
        }
    }
    guard let port, port >= 1024 else { throw AcceptanceFailure(.blocked, "test_port_occupied") }
    return port
}

struct LaunchEvent: Decodable {
    let nonce, kind: String
    let pid: pid_t
    let permission: Bool?
    let displayID: UInt32?
    let url: String?
    let request: Int?

    func validate(nonce: String, pid: pid_t) throws {
        guard self.nonce == nonce, self.pid == pid else { throw AcceptanceFailure(.failed, "foreign_event") }
    }
}

@MainActor
final class CandidateProcess {
    static let performanceMode = "automatic"
    let pinned: PinnedCandidate
    let isolation = UUID().uuidString
    let context: PersistenceContext
    let port: UInt16
    private(set) var process: Process?
    private(set) var permission = false
    private var identity: CandidateIdentity?
    private var helpers = Set<ProcessImage>()
    private(set) var started = false
    private var channel: FileHandle?
    private var pending = Data()
    private var nonce = ""
    var pid: pid_t { process?.processIdentifier ?? -1 }

    init(_ pinned: PinnedCandidate) throws {
        self.pinned = pinned
        port = try availablePort()
        let env = [PersistenceContext.testIsolationIDEnvironmentKey: isolation]
        context = PersistenceContext.resolve(environment: env, bundleIdentifier: pinned.build.bundleIdentifier)
        guard context.bundleIdentifier == pinned.build.bundleIdentifier + ".tests." + isolation,
              context.guardWriteAllowed(targetURL: context.virtualDisplayConfigsURL, operation: "acceptance"),
              !FileManager.default.fileExists(atPath: context.appSupportRootURL.path),
              context.userDefaults.persistentDomain(forName: context.bundleIdentifier) == nil else {
            throw AcceptanceFailure(.failed, "isolation_conflict")
        }
    }

    var relayPath: String { pinned.build.appPath + "/Contents/Resources/voiddisplay-relay" }

    @discardableResult
    func readHelpers() throws -> [ProcessImage] {
        try checkRunning()
        var children = [pid_t](repeating: 0, count: 64)
        let size = Int32(children.count * MemoryLayout<pid_t>.stride)
        let count = proc_listchildpids(pid, &children, size)
        guard count >= 0, count < children.count else { throw AcceptanceFailure(.unknown, "helper_list_unavailable") }
        let images = children.prefix(Int(count)).compactMap(ProcessImage.read).filter {
            $0.executable == pinned.build.displayHostPath || $0.executable == relayPath
        }
        helpers.formUnion(images)
        return images
    }

    func waitForHelpers() async throws {
        try await observe("candidate_helpers_exit") {
            self.helpers.contains { ProcessImage.read($0.pid) == $0 } ? nil : ()
        } as Void
        helpers.removeAll()
    }

    func launch(beforeRun: () throws -> Void) async throws {
        try await pinned.revalidate()
        let bundle = pinned.build.bundleIdentifier
        guard process == nil, NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else {
            throw AcceptanceFailure(.blocked, "acceptance_instance_already_running")
        }
        _ = try availablePort(port)
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
            throw AcceptanceFailure(.blocked, "pipe_unavailable")
        }
        channel = reader
        pending.removeAll()
        nonce = UUID().uuidString
        let app = Process()
        app.executableURL = URL(fileURLWithPath: pinned.build.executable)
        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "__CF_USER_TEXT_ENCODING"].contains($0.key)
        }
        environment[PersistenceContext.testIsolationIDEnvironmentKey] = isolation
        environment["VOIDDISPLAY_ACCEPTANCE_NONCE"] = nonce
        app.environment = environment
        app.arguments = ["-sharing.preferredPort", String(port), "-capture.performanceMode", Self.performanceMode, "-AppleLanguages", "(en)"]
        app.standardInput = FileHandle.nullDevice
        app.standardOutput = pipe
        app.standardError = FileHandle.nullDevice
        try beforeRun()
        let start = UInt64(Date.now.timeIntervalSince1970 * 1_000_000)
        try app.run()
        process = app
        started = true
        let ready = try await event()
        guard ready.kind == "ready", let permission = ready.permission else {
            throw AcceptanceFailure(.failed, "missing_permission_preflight")
        }
        self.permission = permission
        let actual = try CandidateIdentity.read(pid: pid)
        guard actual.started >= start, actual.executable == pinned.build.executable, actual.codeHash == pinned.codeHash else {
            throw AcceptanceFailure(.failed, "candidate_image_mismatch")
        }
        identity = actual
        try await observe("candidate_main_window", timeout: .seconds(20)) {
            try self.checkRunning()
            guard let running = NSRunningApplication(processIdentifier: self.pid),
                  running.bundleIdentifier == bundle, running.bundleURL?.path == self.pinned.build.appPath,
                  let window = self.ax.windows.first(where: { $0.match("detail_home") != nil }) else { return nil }
            try self.verify(window)
            return ()
        } as Void
    }

    var ax: AXUIElement { AXUIElementCreateApplication(pid) }

    func verify(_ element: AXUIElement) throws {
        var owner: pid_t = 0
        guard let identity, process?.isRunning == true, AXUIElementGetPid(element, &owner) == .success else {
            throw AcceptanceFailure(.failed, "candidate_exited_or_no_owner")
        }
        try CandidateIdentity.read(pid: pid).verify(expected: identity, windowOwner: owner)
    }

    /// Never use a blocking readline, even when the child has emitted a partial JSON object.
    func event() async throws -> LaunchEvent {
        guard let channel else { throw AcceptanceFailure(.failed, "missing_channel") }
        return try await observe("candidate_message", timeout: .seconds(20)) {
            guard process?.isRunning == true else { throw AcceptanceFailure(.failed, "candidate_exited_before_message") }
            try self.checkRunning()
            if !pending.contains(10) {
                var bytes = [UInt8](repeating: 0, count: 4096)
                let size = read(channel.fileDescriptor, &bytes, bytes.count)
                if size > 0 { pending.append(contentsOf: bytes.prefix(size)) }
                else if size == 0 || (errno != EAGAIN && errno != EINTR) { throw AcceptanceFailure(.failed, "channel_closed") }
            }
            guard pending.count <= 8192 else { throw AcceptanceFailure(.failed, "message_too_large") }
            guard let end = pending.firstIndex(of: 10) else { return nil }
            let event = try JSONDecoder().decode(LaunchEvent.self, from: pending[..<end])
            pending.removeSubrange(...end)
            try event.validate(nonce: nonce, pid: pid)
            return event
        }
    }

    func exitApplication() async -> Bool {
        guard let process else { return true }
        let wasRunning = process.isRunning
        _ = try? readHelpers()
        if wasRunning, let identity, (try? CandidateIdentity.read(pid: pid)) == identity {
            if let menu = lookup("virtual_display_edit_button")?.child(kAXParentAttribute),
               (try? verify(menu)) != nil {
                _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            }
            _ = NSRunningApplication(processIdentifier: pid)?.terminate()
            _ = try? await observe("graceful_application_exit", timeout: .seconds(10)) {
                process.isRunning ? nil : true
            }
        }
        let graceful = wasRunning && !process.isRunning && process.terminationStatus == 0
        let stopped = await stopChild(process)
        if stopped {
            self.process = nil
            identity = nil
            try? channel?.close()
            channel = nil
        }
        return graceful && stopped
    }

    func removeData() -> Bool {
        guard process == nil, context.guardWriteAllowed(targetURL: context.virtualDisplayConfigsURL,
                                                        operation: "acceptance_cleanup") else { return false }
        let root = context.appSupportRootURL
        context.userDefaults.removePersistentDomain(forName: context.bundleIdentifier)
        do {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            return !FileManager.default.fileExists(atPath: root.path)
                // cfprefsd can retain an empty domain after the last key is removed.
                && context.userDefaults.persistentDomain(forName: context.bundleIdentifier)?.isEmpty != false
        } catch { return false }
    }
}
