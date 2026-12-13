import VoidDisplayCapabilities
import CoreGraphics
import Darwin
import Foundation
import OSLog
import VoidDisplayObservability
import VoidDisplayVirtualDisplay

@MainActor
package final class CGVirtualDisplayRuntimeDriver: VirtualDisplayRuntimeDriving {
    private let executableURL: URL?
    private let arguments: [String]
    private let readyTimeout: Duration
    private let modePreserver: any VirtualDisplayModePreserving
    private var ownedModes: [UUID: PreservedVirtualDisplayMode] = [:]
    private var pendingSettlements: [UUID: Task<Void, Error>] = [:]
    private var configuring = false
    private var configurationQueue: [CheckedContinuation<Void, Never>] = []

    package init(
        executableURL: URL? = Bundle.main.url(forAuxiliaryExecutable: "VoidDisplayHost"),
        arguments: [String] = [],
        readyTimeout: Duration = .seconds(5),
        modePreserver: (any VirtualDisplayModePreserving)? = nil
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.readyTimeout = readyTimeout
        self.modePreserver = modePreserver ?? SystemVirtualDisplayModePreserver(
            readback: executableURL == Bundle.main.url(forAuxiliaryExecutable: "VoidDisplayHost")
                ? .shared : ManagedDisplayReadback(executableURL: executableURL)
        )
    }

    package func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor,
        onTermination: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling {
        try Task.checkCancellation()
        guard let executableURL else { throw VirtualDisplayOperationError.creationFailed }
        await beginConfiguration()
        defer { endConfiguration() }
        try await captureBeforeConfiguration()
        let request = VirtualDisplayHostRequest(descriptor: descriptor, preservedModes: orderedOwnedModes)
        let token = UUID()
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let termination = HostTerminationObservation()
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                termination.isObserved = true
                await self?.hostTerminated(token: token, serialNumber: descriptor.serialNumber)
                onTermination()
            }
        }
        var committed = false
        defer {
            if !committed {
                try? output.fileHandleForReading.close()
                if process.processIdentifier > 0, !termination.isObserved {
                    _ = settlement(token: token, serialNumber: descriptor.serialNumber)
                }
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
            }
        }
        do {
            try process.run()
            try input.fileHandleForReading.close()
            try output.fileHandleForWriting.close()
            // A host may exit before reading its request. Convert EPIPE into a creation error
            // instead of allowing SIGPIPE to terminate the main app.
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw VirtualDisplayOperationError.creationFailed
            }
            let connection = HostConnection(process: process, input: input.fileHandleForWriting,
                                            output: output.fileHandleForReading, timeout: readyTimeout)
            let response = try await withTaskCancellationHandler {
                try await connection.exchange(request)
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
            try Task.checkCancellation()
            guard case .ready(let displayID, let mode) = response, displayID != 0, process.isRunning,
                  VirtualDisplayModeSelection.select(current: mode, available: [], requested: descriptor.modes) != nil else {
                AppLog.virtualDisplay.error("Virtual display host did not become ready: \(String(describing: response), privacy: .public)")
                throw VirtualDisplayOperationError.creationFailed
            }
            let created = PreservedVirtualDisplayMode(displayID: displayID, serialNumber: descriptor.serialNumber, mode: mode)
            try await modePreserver.refresh([created] + orderedOwnedModes)
            try Task.checkCancellation()
            guard process.isRunning else { throw VirtualDisplayOperationError.creationFailed }
            ownedModes[token] = created
            committed = true
            return VirtualDisplayProcessHandle(descriptor: descriptor, displayID: displayID,
                                               token: token, driver: self, connection: connection)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            AppLog.virtualDisplay.error("Virtual display host creation failed: \(String(describing: error), privacy: .public)")
            throw VirtualDisplayOperationError.creationFailed
        }
    }

    // One request at a time per driver. Each mode commit includes the peer displays,
    // so independent pipes alone cannot protect the shared session snapshot.
    private func beginConfiguration() async {
        if configuring {
            await withCheckedContinuation { configurationQueue.append($0) }
        } else {
            configuring = true
        }
    }

    private func endConfiguration() {
        if configurationQueue.isEmpty {
            configuring = false
        } else {
            configurationQueue.removeFirst().resume()
        }
    }

    private func captureBeforeConfiguration() async throws {
        var settledTokens: Set<UUID> = []
        while let (token, settlement) = pendingSettlements.first(where: { !settledTokens.contains($0.key) }) {
            // The disconnect task commits surviving modes under the same lock.
            // Yield it while waiting and recheck for new releases after reacquiring.
            endConfiguration()
            let result = await settlement.result
            await beginConfiguration()
            try result.get()
            settledTokens.insert(token)
        }
        try Task.checkCancellation()
        // Capture the user's current modes before changing native topology, including
        // choices made outside the app. Only live displays owned by this driver participate.
        try await modePreserver.refresh(orderedOwnedModes)
        try refreshOwnedModes()
    }

    fileprivate func switchMode(_ request: VirtualDisplayRuntimeMode, token: UUID) async throws {
        await beginConfiguration()
        defer { endConfiguration() }
        try await captureBeforeConfiguration()
        guard let current = ownedModes[token],
              let selected = VirtualDisplayModeSelection.select(
                  current: current.mode, available: modePreserver.availableModes(displayID: current.displayID),
                  requested: [request]
              ) else { throw VirtualDisplayOperationError.creationFailed }
        let target = PreservedVirtualDisplayMode(
            displayID: current.displayID, serialNumber: current.serialNumber, mode: selected
        )
        let verified = try await modePreserver.restore([target])
        guard verified == [target], ownedModes[token] != nil else { throw VirtualDisplayOperationError.creationFailed }
        ownedModes[token] = target
    }

    fileprivate func updateModes(
        _ update: VirtualDisplayHostModeUpdate, token: UUID, connection: HostConnection
    ) async throws -> VirtualDisplayRuntimeDisplayMode {
        await beginConfiguration()
        defer { endConfiguration() }
        try await captureBeforeConfiguration()
        guard let previous = ownedModes[token] else { throw VirtualDisplayOperationError.creationFailed }
        do {
            // Consume the reply even when cancelled so a rollback cannot read a stale acknowledgement.
            let response = try await connection.exchange(update)
            guard case .applied(let displayID) = response, displayID == previous.displayID else {
                AppLog.virtualDisplay.error("Virtual display update rejected: \(String(describing: response), privacy: .public)")
                throw VirtualDisplayOperationError.creationFailed
            }
            let deadline = ContinuousClock.now + readyTimeout
            while true {
                try Task.checkCancellation()
                guard connection.process.isRunning, ownedModes[token] != nil else {
                    throw VirtualDisplayOperationError.creationFailed
                }
                try await modePreserver.refresh([previous])
                let available = modePreserver.availableModes(displayID: displayID)
                if let selected = VirtualDisplayModeSelection.afterUpdate(
                    previous: previous.mode, available: available, requested: update.modes
                ) {
                    let target = PreservedVirtualDisplayMode(
                        displayID: displayID, serialNumber: previous.serialNumber, mode: selected
                    )
                    let peers = orderedOwnedModes.filter { $0.displayID != displayID }
                    let actual = try await modePreserver.restore([target] + peers)
                    guard actual == [target] + peers else { throw VirtualDisplayOperationError.creationFailed }
                    ownedModes[token] = target
                    return selected
                }
                // WindowServer may acknowledge a catalog before AppKit has received it.
                guard ContinuousClock.now < deadline else { throw VirtualDisplayOperationError.creationFailed }
                try await Task.sleep(for: .milliseconds(25))
            }
        } catch {
            // A rejected or timed-out exchange may still have affected the current output.
            // Keep the last confirmed descriptor, but read the real selection before compensating.
            if ownedModes[token] != nil, let actual = try? modePreserver.capture([previous]).first {
                ownedModes[token] = actual
            }
            try await modePreserver.restore(orderedOwnedModes.filter { $0.displayID != previous.displayID })
            throw error
        }
    }

    private var orderedOwnedModes: [PreservedVirtualDisplayMode] {
        ownedModes.values.sorted { $0.displayID < $1.displayID }
    }

    private func refreshOwnedModes() throws {
        let captured = try modePreserver.capture(orderedOwnedModes)
        for (token, previous) in ownedModes {
            if let current = captured.first(where: { $0.displayID == previous.displayID }) {
                ownedModes[token] = current
            }
        }
    }

    @discardableResult
    fileprivate func prepareForRelease(token: UUID) -> Task<Void, Error>? {
        guard let removed = ownedModes.removeValue(forKey: token) else { return pendingSettlements[token] }
        // Consecutive releases must retain the baseline from before native reconfiguration.
        if pendingSettlements.isEmpty && !configuring {
            do {
                try refreshOwnedModes()
            } catch {
                AppLog.virtualDisplay.error("Could not snapshot surviving display modes before teardown: \(String(describing: error), privacy: .public)")
            }
        }
        return settlement(token: token, serialNumber: removed.serialNumber)
    }

    private func hostTerminated(token: UUID, serialNumber: UInt32) async {
        ownedModes[token] = nil
        _ = await settlement(token: token, serialNumber: serialNumber).result
        pendingSettlements[token] = nil
    }

    private func settlement(token: UUID, serialNumber: UInt32) -> Task<Void, Error> {
        if let pending = pendingSettlements[token] { return pending }
        let pending = Task {
            do {
                // Process exit precedes WindowServer's disconnection. Restore only after
                // native removal, and keep new creates from capturing transitional modes.
                try await modePreserver.waitForDisconnection(serialNumber: serialNumber)
                await beginConfiguration()
                defer { endConfiguration() }
                let survivors = orderedOwnedModes
                guard try await modePreserver.restore(survivors) == survivors else {
                    throw VirtualDisplayOperationError.creationFailed
                }
            } catch {
                AppLog.virtualDisplay.error("Could not settle surviving display modes after teardown: \(String(describing: error), privacy: .public)")
                throw error
            }
        }
        pendingSettlements[token] = pending
        return pending
    }

}

@MainActor
package func makeVirtualDisplayRuntimeDriver() -> any VirtualDisplayRuntimeDriving {
    CGVirtualDisplayRuntimeDriver()
}

@MainActor
private final class HostTerminationObservation {
    var isObserved = false
}

private struct HostConnection: Sendable {
    let process: Process
    let input: FileHandle
    let output: FileHandle
    let timeout: Duration

    func exchange(_ request: some Encodable) async throws -> VirtualDisplayHostResponse {
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        let timer = Task {
            try await Task.sleep(for: timeout)
            if process.isRunning { process.terminate() }
        }
        defer { timer.cancel() }
        return try await Self.exchangeRequest(data, input: input, output: output)
    }

    private nonisolated static func exchangeRequest(
        _ request: Data, input: FileHandle, output: FileHandle
    ) async throws -> VirtualDisplayHostResponse {
        try await withCheckedThrowingContinuation { continuation in
            // Pipe I/O can block. Keep cooperative workers available for timeout and cancellation tasks.
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try input.write(contentsOf: request)
                    var response = Data()
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let count = Darwin.read(output.fileDescriptor, &buffer, buffer.count)
                        if count < 0, errno == EINTR { continue }
                        guard count > 0 else { throw VirtualDisplayOperationError.creationFailed }
                        response.append(contentsOf: buffer.prefix(count))
                        if let newline = response.firstIndex(of: 0x0A) {
                            return try JSONDecoder().decode(VirtualDisplayHostResponse.self, from: response.prefix(upTo: newline))
                        }
                    }
                })
            }
        }
    }
}

@MainActor
private final class VirtualDisplayProcessHandle: VirtualDisplayRuntimeHandling {
    var serialNum: UInt32 { descriptor.serialNumber }
    private(set) var descriptor: VirtualDisplayRuntimeDescriptor
    let displayID: CGDirectDisplayID
    private let token: UUID
    private let driver: CGVirtualDisplayRuntimeDriver
    private let connection: HostConnection

    init(descriptor: VirtualDisplayRuntimeDescriptor, displayID: CGDirectDisplayID, token: UUID,
         driver: CGVirtualDisplayRuntimeDriver, connection: HostConnection) {
        self.descriptor = descriptor
        self.displayID = displayID
        self.token = token
        self.driver = driver
        self.connection = connection
    }

    func updateModes(_ descriptor: VirtualDisplayRuntimeDescriptor) async throws -> VirtualDisplayRuntimeDisplayMode {
        guard self.descriptor.canUpdateModes(to: descriptor) else { throw VirtualDisplayOperationError.creationFailed }
        let update = VirtualDisplayHostModeUpdate(descriptor)
        let actual = try await driver.updateModes(update, token: token, connection: connection)
        self.descriptor = self.descriptor.applying(update)
        return actual
    }

    func switchMode(_ mode: VirtualDisplayRuntimeMode) async throws {
        try await driver.switchMode(mode, token: token)
    }

    func release() async throws {
        let pending = driver.prepareForRelease(token: token)
        try connection.input.close()
        try await pending?.value
    }

    deinit {
        MainActor.assumeIsolated { _ = driver.prepareForRelease(token: token) }
        try? connection.input.close()
        try? connection.output.close()
    }
}
