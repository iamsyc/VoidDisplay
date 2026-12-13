import CoreGraphics
import Foundation
import OSLog
import VoidDisplayObservability

/// A long-lived CoreGraphics client can lose the mode table of a surviving
/// display after a different host exits. Only the signed, fresh host observes
/// that table in this case. Never infer the active mode from a descriptor.
package struct ManagedDisplayObservation: Codable, Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let vendor: UInt32
    let product: UInt32
    package let serialNumber: UInt32
    package let mode: VirtualDisplayRuntimeDisplayMode
    package let sizeInMillimeters: CGSize
    let available: [VirtualDisplayRuntimeDisplayMode]

    func matches(_ expected: PreservedVirtualDisplayMode) -> Bool {
        displayID == expected.displayID && serialNumber == expected.serialNumber && serialNumber != 0 &&
            vendor == ManagedVirtualDisplayIdentity.vendorID && product == ManagedVirtualDisplayIdentity.productID
    }
}

package enum ManagedDisplayReadbackCommand: Codable, Sendable {
    case inspect([PreservedVirtualDisplayMode])
    case restore([PreservedVirtualDisplayMode])

    package static let argument = "--managed-mode-readback"

    /// Only used in the short-lived host. This path never dispatches another host.
    @MainActor package func execute() throws -> [ManagedDisplayObservation] {
        let preserver = SystemVirtualDisplayModePreserver()
        let displays: [PreservedVirtualDisplayMode]
        switch self {
        case .inspect(let targets): displays = targets
        case .restore(let targets):
            guard try preserver.restoreLocally(targets) == targets else {
                throw VirtualDisplayOperationError.creationFailed
            }
            displays = targets
        }
        return try displays.map { display in
            let id = display.displayID
            guard CGDisplayIsOnline(id) != 0, let mode = CGDisplayCopyDisplayMode(id) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            let observation = ManagedDisplayObservation(
                displayID: id, vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id),
                serialNumber: CGDisplaySerialNumber(id), mode: SystemVirtualDisplayModePreserver.snapshot(mode),
                sizeInMillimeters: CGDisplayScreenSize(id), available: preserver.nativeModes(displayID: id)
                    .map(SystemVirtualDisplayModePreserver.snapshot)
            )
            guard observation.matches(display) else { throw VirtualDisplayOperationError.creationFailed }
            return observation
        }
    }

    nonisolated func run(executableURL: URL?) async throws -> [ManagedDisplayObservation] {
        guard let url = executableURL else {
            throw VirtualDisplayOperationError.creationFailed
        }
        let argument = try JSONEncoder().encode(self).base64EncodedString()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let process = Process()
                    let output = Pipe()
                    process.executableURL = url
                    process.arguments = [Self.argument, argument]
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: timeout)
                    defer { timeout.cancel() }
                    let data = try output.fileHandleForReading.readToEnd()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0, let data else { throw VirtualDisplayOperationError.creationFailed }
                    return try JSONDecoder().decode([ManagedDisplayObservation].self, from: data)
                })
            }
        }
    }
}

@MainActor
package final class ManagedDisplayReadback {
    struct LocalReading {
        let serialNumber: UInt32
        let mode: VirtualDisplayRuntimeDisplayMode?

        static func read(_ id: CGDirectDisplayID) -> Self? {
            guard CGDisplayIsOnline(id) != 0,
                  CGDisplayVendorNumber(id) == ManagedVirtualDisplayIdentity.vendorID,
                  CGDisplayModelNumber(id) == ManagedVirtualDisplayIdentity.productID else { return nil }
            return .init(serialNumber: CGDisplaySerialNumber(id),
                         mode: CGDisplayCopyDisplayMode(id).map(SystemVirtualDisplayModePreserver.snapshot))
        }
    }

    package static let shared = ManagedDisplayReadback(executableURL: Bundle.main.url(forAuxiliaryExecutable: "VoidDisplayHost"))

    package convenience init(executableURL: URL?) {
        self.init(local: LocalReading.read, query: { try await $0.run(executableURL: executableURL) })
    }

    private let local: (CGDirectDisplayID) -> LocalReading?
    private let query: (ManagedDisplayReadbackCommand) async throws -> [ManagedDisplayObservation]
    private var observations: [CGDirectDisplayID: ManagedDisplayObservation] = [:]
    private var revisions: [CGDirectDisplayID: UInt64] = [:]
    private var tracked: [CGDirectDisplayID: PreservedVirtualDisplayMode] = [:]
    private var pendingRefresh: Task<Void, Never>?

    init(local: @escaping (CGDirectDisplayID) -> LocalReading?,
         query: @escaping (ManagedDisplayReadbackCommand) async throws -> [ManagedDisplayObservation]) {
        self.local = local
        self.query = query
    }

    package func observation(displayID id: CGDirectDisplayID, serialNumber: UInt32) -> ManagedDisplayObservation? {
        guard let value = observations[id], let current = local(id),
              serialNumber == 0 || value.serialNumber == serialNumber,
              current.serialNumber == 0 || value.serialNumber == current.serialNumber,
              current.mode == nil || value.mode == current.mode else { return nil }
        return value
    }

    func serialNumber(for id: CGDirectDisplayID) -> UInt32 {
        let serial = CGDisplaySerialNumber(id)
        return serial != 0 ? serial : observation(displayID: id, serialNumber: 0)?.serialNumber ?? 0
    }

    func currentMode(displayID id: CGDirectDisplayID, serialNumber: UInt32) -> VirtualDisplayRuntimeDisplayMode? {
        guard serialNumber != 0, let current = local(id) else { return nil }
        if current.serialNumber == serialNumber, let mode = current.mode { return mode }
        return observation(displayID: id, serialNumber: serialNumber)?.mode
    }

    func needsHost(_ target: PreservedVirtualDisplayMode) -> Bool {
        guard let current = local(target.displayID) else { return true }
        return current.serialNumber != target.serialNumber || current.mode == nil
    }

    func invalidate(_ id: CGDirectDisplayID) {
        if tracked[id] != nil { revisions[id, default: 0] &+= 1 }
        observations[id] = nil
    }

    /// Coalesce WindowServer callbacks. An external mode change must not leave
    /// an older selection visible while the current mode is unavailable.
    func reconfigured(_ id: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.removeFlag) {
            tracked[id] = nil
            revisions[id] = nil
        }
        if !flags.isDisjoint(with: [.removeFlag, .addFlag, .setModeFlag]) {
            invalidate(id)
        } else {
            return
        }
        pendingRefresh?.cancel()
        guard !tracked.isEmpty else { return }
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            let pending = tracked.values.filter { observations[$0.displayID] == nil && needsHost($0) }
            try? await refresh(pending)
        }
    }

    // A newly added display can send several callbacks while a survivor is
    // being inspected. Only events for the requested IDs invalidate that read.
    private func track(_ targets: [PreservedVirtualDisplayMode]) {
        for target in targets {
            let id = target.displayID
            if tracked[id]?.serialNumber != target.serialNumber {
                tracked[id] = target
                invalidate(id)
            }
        }
    }

    private func versions(_ targets: [PreservedVirtualDisplayMode]) -> [UInt64?] {
        targets.map { revisions[$0.displayID] }
    }

    /// Read in one batch at a mutation boundary, never from view evaluation.
    /// A mode-change notification during the query requires a fresh sample.
    func refresh(_ targets: [PreservedVirtualDisplayMode]) async throws {
        track(targets)
        let missing = targets.filter(needsHost)
        guard !missing.isEmpty else { return }
        for display in missing { observations[display.displayID] = nil }
        let start = versions(missing)
        var result = try await query(.inspect(missing))
        if versions(missing) != start {
            guard missing.allSatisfy({ tracked[$0.displayID]?.serialNumber == $0.serialNumber }) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            let retry = versions(missing)
            result = try await query(.inspect(missing))
            guard versions(missing) == retry else {
                AppLog.virtualDisplay.error("Managed display modes changed again during readback.")
                throw VirtualDisplayOperationError.creationFailed
            }
        }
        try accept(result, for: missing, requireSelection: false)
    }

    func restore(_ targets: [PreservedVirtualDisplayMode]) async throws -> [PreservedVirtualDisplayMode] {
        for display in targets {
            guard let current = local(display.displayID), display.serialNumber != 0,
                  current.serialNumber == 0 || current.serialNumber == display.serialNumber else {
                throw VirtualDisplayOperationError.creationFailed
            }
        }
        track(targets)
        for display in targets { invalidate(display.displayID) }
        let start = versions(targets)
        let result = try await query(.restore(targets))
        guard targets.allSatisfy({ tracked[$0.displayID]?.serialNumber == $0.serialNumber }) else {
            throw VirtualDisplayOperationError.creationFailed
        }
        try accept(result, for: targets, requireSelection: true)
        if start != versions(targets) { try await refresh(targets) }
        let actual = try capture(targets)
        guard actual == targets else { throw VirtualDisplayOperationError.creationFailed }
        return actual
    }

    func capture(_ targets: [PreservedVirtualDisplayMode]) throws -> [PreservedVirtualDisplayMode] {
        try targets.map { target in
            guard let mode = currentMode(displayID: target.displayID, serialNumber: target.serialNumber) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            return .init(displayID: target.displayID, serialNumber: target.serialNumber, mode: mode)
        }
    }

    private func accept(
        _ readings: [ManagedDisplayObservation], for targets: [PreservedVirtualDisplayMode], requireSelection: Bool
    ) throws {
        guard readings.count == targets.count else { throw VirtualDisplayOperationError.creationFailed }
        for (reading, target) in zip(readings, targets) {
            guard reading.matches(target), let current = local(target.displayID),
                  current.serialNumber == 0 || current.serialNumber == target.serialNumber,
                  current.mode == nil || current.mode == reading.mode,
                  !requireSelection || reading.mode == target.mode else {
                let id = target.displayID
                AppLog.virtualDisplay.error(
                    "Managed mode identity or selection mismatch for display \(id), expected serial \(target.serialNumber), host serial \(reading.serialNumber), parent serial \(CGDisplaySerialNumber(id)), vendor \(CGDisplayVendorNumber(id)), model \(CGDisplayModelNumber(id))."
                )
                throw VirtualDisplayOperationError.creationFailed
            }
        }
        for reading in readings { observations[reading.displayID] = reading }
    }
}
