import CoreGraphics
import CryptoKit
import Foundation
import Synchronization
import VoidDisplayVirtualDisplay

/// Report only codes we control. The underlying errors can carry a URL, user data or a window title.
struct AcceptanceFailure: Error, Equatable {
    enum Status: String, Encodable { case passed, failed, blocked, unknown }
    let status: Status
    let reason: String

    init(_ status: Status, _ reason: String) {
        self.status = status
        self.reason = reason
    }

    init(_ error: any Error) {
        if let failure = error as? Self { self = failure }
        else if error is CancellationError { self.init(.failed, "cancelled") }
        else { self.init(.unknown, "unexpected_\((error as NSError).code)") }
    }
}

@MainActor
func observe<Value>(
    _ event: String, timeout: Duration = .seconds(10), interval: Duration = .milliseconds(40),
    _ read: () throws -> Value?
) async throws -> Value {
    let deadline = ContinuousClock.now + timeout
    while true {
        try Task.checkCancellation()
        if let result = try read() { return result }
        guard ContinuousClock.now < deadline else { throw AcceptanceFailure(.unknown, "timeout_\(event)") }
        try await Task.sleep(until: min(deadline, .now + interval), clock: .continuous)
    }
}

func sha256(_ url: URL) throws -> String {
    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
    return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

/// A missing file is distinct from an empty file or an inaccessible path.
struct ConfigSnapshot: Equatable {
    private let digests: [String?]

    init(_ files: [URL]) throws {
        digests = try files.map { file in
            var info = stat()
            if lstat(file.path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw AcceptanceFailure(.unknown, "configuration_unreadable")
            }
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw AcceptanceFailure(.unknown, "configuration_not_regular")
            }
            return try sha256(file)
        }
    }
}

struct Output: Equatable {
    let id: CGDirectDisplayID
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32
    let main: Bool
    var managed: Bool {
        vendor == ManagedVirtualDisplayIdentity.vendorID && product == ManagedVirtualDisplayIdentity.productID
    }
}

struct DisplayList {
    let outputs: [Output]
    let primary: Output

    init(preflight: CGError, count: UInt32, read: CGError, outputs: [Output], main: UInt32) throws {
        guard preflight == .success, read == .success, count > 0, outputs.count == Int(count),
              !outputs.contains(where: { $0.id == 0 }), Set(outputs.map(\.id)).count == outputs.count,
              outputs.filter(\.main).count == 1, let primary = outputs.first(where: \.main), primary.id == main else {
            throw AcceptanceFailure(.unknown, "display_list_inconsistent")
        }
        self.outputs = outputs
        self.primary = primary
    }

    static func read() throws -> Self {
        var count: UInt32 = 0
        let preflight = CGGetOnlineDisplayList(0, nil, &count)
        guard preflight == .success, count > 0 else { throw AcceptanceFailure(.blocked, "no_online_displays") }
        // One spare slot detects a concurrent addition instead of silently truncating it.
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count) + 1)
        var actual: UInt32 = 0
        let result = CGGetOnlineDisplayList(count + 1, &ids, &actual)
        let outputs = ids.prefix(Int(actual)).map { id in
            Output(id: id, vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id),
                   serial: CGDisplaySerialNumber(id), main: CGDisplayIsMain(id) != 0)
        }
        return try Self(preflight: preflight, count: count, read: result, outputs: outputs, main: CGMainDisplayID())
    }

    func samePrimary(as previous: Self, uninterrupted: Bool) -> Bool? {
        let before = previous.primary
        guard primary.vendor == before.vendor, primary.product == before.product,
              primary.serial == before.serial else { return false }
        if before.serial != 0, outputs.filter({ $0.serial == before.serial }).count == 1,
           previous.outputs.filter({ $0.serial == before.serial }).count == 1 {
            return true
        }
        return uninterrupted && primary.id == before.id ? true : nil
    }
}

/// Use the connection lifetime only if monitoring began before the initial read.
/// No callbacks store user data or attempt to restore layouts.
private let interruptedConnections = Mutex<Set<CGDirectDisplayID>>([])

private func noteConnectionChange(_ id: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags,
                                  _: UnsafeMutableRawPointer?) {
    if !flags.isDisjoint(with: [.addFlag, .removeFlag, .disabledFlag, .enabledFlag]) {
        _ = interruptedConnections.withLock { $0.insert(id) }
    }
}

struct Restoration: Encodable {
    let resourcesReleased: Bool
    let configurationUnchanged: Bool
    let countUnchanged: Bool
    let primaryUnchanged: Bool
    let primaryVerified: Bool
    let beforeCount: Int
    let afterCount: Int?

    var passed: Bool { resourcesReleased && configurationUnchanged && countUnchanged && primaryUnchanged }

    init(before: DisplayList, after: DisplayList?, configurationUnchanged: Bool, uninterrupted: Bool, released: Bool) {
        let match = after?.samePrimary(as: before, uninterrupted: uninterrupted)
        primaryVerified = match != nil
        primaryUnchanged = match == true
        beforeCount = before.outputs.count
        afterCount = after?.outputs.count
        countUnchanged = beforeCount == afterCount
        self.configurationUnchanged = configurationUnchanged
        resourcesReleased = released
    }
}

struct SessionOutcome {
    let failure: AcceptanceFailure?
    let cleanup: Restoration
}

/// Keep the first functional error separate from the independently observed cleanup result.
@MainActor
struct DesktopSession {
    let files: [URL]
    let displays: () throws -> DisplayList
    let uninterrupted: (CGDirectDisplayID) -> Bool

    static func live(
        files: [URL], operation: () async throws -> Void, cleanup: @escaping @MainActor () async -> Bool
    ) async throws -> SessionOutcome {
        interruptedConnections.withLock { $0.removeAll() }
        guard CGDisplayRegisterReconfigurationCallback(noteConnectionChange, nil) == .success else {
            throw AcceptanceFailure(.blocked, "display_monitor_unavailable")
        }
        defer { CGDisplayRemoveReconfigurationCallback(noteConnectionChange, nil) }
        return try await Self(files: files, displays: DisplayList.read, uninterrupted: { id in
            interruptedConnections.withLock { !$0.contains(id) }
        }).run(operation: operation, cleanup: cleanup)
    }

    func run(operation: () async throws -> Void,
             cleanup: @escaping @MainActor () async -> Bool) async throws -> SessionOutcome {
        let original = try ConfigSnapshot(files)
        let before = try displays()
        guard before.samePrimary(as: before, uninterrupted: uninterrupted(before.primary.id)) == true else {
            throw AcceptanceFailure(.unknown, "primary_unverified_at_start")
        }
        let failure: AcceptanceFailure?
        do {
            try Task.checkCancellation()
            try await operation()
            try Task.checkCancellation()
            failure = nil
        } catch {
            failure = AcceptanceFailure(error)
        }
        // Cancellation must not cancel the bounded resource teardown itself.
        let released = await Task { @MainActor in await cleanup() }.value
        let after = try? displays()
        let restoration = Restoration(before: before, after: after,
                                      configurationUnchanged: (try? ConfigSnapshot(files)) == original,
                                      uninterrupted: uninterrupted(before.primary.id), released: released)
        return SessionOutcome(failure: failure, cleanup: restoration)
    }
}
