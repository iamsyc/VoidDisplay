import AppKit
import Darwin
import Foundation
import Security
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplaySharing
import VoidDisplayVirtualDisplay

@MainActor
enum AppLaunchRole: Equatable {
    case daily, ui, unitTest
    #if DEBUG
    case acceptance
    #endif

    static func resolve(
        bundle: String? = Bundle.main.bundleIdentifier,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments,
        developmentSigned: @MainActor () -> Bool = AppLaunchRole.developmentSigned
    ) -> Self? {
        let ui = environment[UITestRuntime.modeEnvironmentKey] == "1"
        let isolation = environment[PersistenceContext.testIsolationIDEnvironmentKey]
        let nonce = environment["VOIDDISPLAY_ACCEPTANCE_NONCE"]
        switch bundle {
        case PersistenceContext.uiBundleIdentifier:
            guard ui, nonce == nil, PersistenceContext.validatedIsolationID(isolation) != nil else { return nil }
            return .ui
        #if DEBUG
        case PersistenceContext.acceptanceBundleIdentifier:
            guard !ui, environment[PersistenceContext.xCTestConfigurationEnvironmentKey] == nil,
                  let isolation, UUID(uuidString: isolation) != nil,
                  let nonce, UUID(uuidString: nonce) != nil,
                  let key = arguments.firstIndex(of: "-" + SharingPortPreferenceKeys.preferredPort),
                  arguments.indices.contains(key + 1), let port = UInt16(arguments[key + 1]), port >= 1024,
                  developmentSigned() else { return nil }
            return .acceptance
        #endif
        default:
            guard bundle != PersistenceContext.acceptanceBundleIdentifier, !ui, isolation == nil, nonce == nil else { return nil }
            return .daily
        }
    }

    private static func developmentSigned() -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let development = #"anchor apple generic and certificate leaf[subject.CN] = "Apple Development:"*"#
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(development as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return false }
        return true
    }

    func configureLinks(
        in workspace: DisplayWorkspace,
        pasteboard: @escaping (String) -> Void = { value in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
    ) {
        switch self {
        case .daily:
            workspace.copyLink = pasteboard
        case .ui, .unitTest:
            workspace.copyLink = { _ in }
        #if DEBUG
        case .acceptance:
            guard let channel = AcceptanceLaunch.open() else { exit(EXIT_FAILURE) }
            workspace.onShareStarted = channel.deliver
            channel.ready(permission: PreflightOnlyScreenCapturePermissionProvider().preflight())
        #endif
        }
    }
}

#if DEBUG
/// Child to parent only. No application commands, persisted tokens or clipboard transfers.
@MainActor
final class AcceptanceLaunch {
    enum CaptureFailure: Error { case unownedOutput }

    static func captureAuthorization(
        for facade: any VirtualDisplayFacade,
        bundle: String? = Bundle.main.bundleIdentifier,
        onlineSerial: @escaping @MainActor @Sendable (CGDirectDisplayID) -> UInt32? = independentSerial
    ) -> DisplayCaptureRegistry.AuthorizeCapture? {
        guard bundle == PersistenceContext.acceptanceBundleIdentifier else { return nil }
        return { id in
            // This facade was built exclusively from the current run's isolated directory.
            // An old catalogue entry or the same display ID alone cannot authorize capture.
            let snapshot = facade.snapshot
            let matches = snapshot.managedDisplays.filter { $0.displayID == id && $0.isLiveRuntime }
            guard matches.count == 1, let output = matches.first, output.generation != nil,
                  snapshot.runningConfigIds.contains(output.configId),
                  snapshot.configs.contains(where: { $0.id == output.configId && $0.serialNum == output.serialNum }),
                  output.serialNum != 0, !ExternalHiDPICompanionCoordinator.reservedSerials.contains(output.serialNum),
                  onlineSerial(id) == output.serialNum else { throw CaptureFailure.unownedOutput }
        }
    }

    private static func independentSerial(_ id: CGDirectDisplayID) -> UInt32? {
        guard CGDisplayIsOnline(id) != 0, CGDisplayIsActive(id) != 0,
              CGDisplayIsMain(id) == 0, CGDisplayIsInMirrorSet(id) == 0,
              CGDisplayVendorNumber(id) == ManagedVirtualDisplayIdentity.vendorID,
              CGDisplayModelNumber(id) == ManagedVirtualDisplayIdentity.productID else { return nil }
        return CGDisplaySerialNumber(id)
    }

    private struct Event: Encodable {
        let nonce: String
        let pid = getpid()
        let kind: String
        var permission: Bool?
        var displayID: UInt32?
        var request: Int?
        var url: String?
    }

    private let nonce: String
    private let pipe: FileHandle
    private var request = 0

    private init(nonce: String, pipe: FileHandle) {
        self.nonce = nonce
        self.pipe = pipe
    }

    static func open(
        nonce: String? = ProcessInfo.processInfo.environment["VOIDDISPLAY_ACCEPTANCE_NONCE"],
        output: Int32 = STDOUT_FILENO
    ) -> AcceptanceLaunch? {
        var info = stat()
        guard let nonce, fstat(output, &info) == 0, (info.st_mode & S_IFMT) == S_IFIFO else { return nil }
        let sink = Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        guard sink >= 0 else { return nil }
        defer { Darwin.close(sink) }
        let fd = fcntl(output, F_DUPFD_CLOEXEC, 3)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard dup2(sink, output) >= 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        return AcceptanceLaunch(nonce: nonce, pipe: handle)
    }

    func ready(permission: Bool) {
        send(Event(nonce: nonce, kind: "ready", permission: permission))
    }

    func deliver(displayID: UInt32, resolution: Result<URL, SharingController.SharePageURLFailure>) {
        request += 1
        switch resolution {
        case .success(let url):
            send(Event(nonce: nonce, kind: "share", displayID: displayID, request: request, url: url.absoluteString))
        case .failure(.lanUnavailable):
            send(Event(nonce: nonce, kind: "noAddress", displayID: displayID, request: request))
        case .failure:
            send(Event(nonce: nonce, kind: "unavailable", displayID: displayID, request: request))
        }
    }

    private func send(_ event: Event) {
        do {
            var data = try JSONEncoder().encode(event)
            data.append(0x0A)
            try pipe.write(contentsOf: data)
        } catch {
            // Losing the observer must never redirect credentials to stdout or the pasteboard.
            NSApp.terminate(nil)
        }
    }
}
#endif
