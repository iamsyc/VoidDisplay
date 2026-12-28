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
    #if DEBUG
    var beforeInitialHostExchange: (@MainActor () async -> Void)?
    var onWaitingForSettlement: ((UUID) -> Void)?
    var queuedConfigurationCount: Int { configurationQueue.count }
    #endif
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
                termination.didExit()
                await self?.hostTerminated(token: token, serialNumber: descriptor.serialNumber, termination: termination)
                onTermination()
            }
        }
        var committed = false
        defer {
            if !committed {
                try? output.fileHandleForReading.close()
                if process.processIdentifier > 0, !termination.isObserved {
                    _ = settlement(token: token, serialNumber: descriptor.serialNumber, awaiting: termination)
                }
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
            }
        }
        do {
            try process.run()
            try input.fileHandleForReading.close()
            try output.fileHandleForWriting.close()
            let connection = HostConnection(process: process, termination: termination, input: input.fileHandleForWriting,
                                            output: output.fileHandleForReading, timeout: readyTimeout)
            #if DEBUG
            await beforeInitialHostExchange?()
            #endif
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
            #if DEBUG
            onWaitingForSettlement?(token)
            #endif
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
    fileprivate func prepareForRelease(token: UUID, termination: HostTerminationObservation) -> Task<Void, Error>? {
        guard let removed = ownedModes.removeValue(forKey: token) else { return pendingSettlements[token] }
        // Consecutive releases must retain the baseline from before native reconfiguration.
        if pendingSettlements.isEmpty && !configuring {
            do {
                try refreshOwnedModes()
            } catch {
                AppLog.virtualDisplay.error("Could not snapshot surviving display modes before teardown: \(String(describing: error), privacy: .public)")
            }
        }
        return settlement(token: token, serialNumber: removed.serialNumber, awaiting: termination)
    }

    private func hostTerminated(token: UUID, serialNumber: UInt32, termination: HostTerminationObservation) async {
        ownedModes[token] = nil
        if let pending = pendingSettlements[token] {
            _ = await pending.result
            pendingSettlements[token] = nil
            // A timeout only ends the caller's wait. Late exits still need their
            // first native disconnection check before another host can start.
            guard termination.didTimeOut else { return }
        }
        _ = await settlement(token: token, serialNumber: serialNumber).result
        pendingSettlements[token] = nil
    }

    private func settlement(
        token: UUID, serialNumber: UInt32, awaiting termination: HostTerminationObservation? = nil
    ) -> Task<Void, Error> {
        if let pending = pendingSettlements[token] { return pending }
        let pending = Task {
            do {
                // A rejected host can still be alive without an online display.
                // Wait for exit first, then confirm that WindowServer dropped its output.
                try await termination?.waitForExit(timeout: readyTimeout)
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
    private(set) var isObserved = false
    private(set) var didTimeOut = false
    private let exit = AsyncStream<Void>.makeStream()

    func didExit() {
        isObserved = true
        exit.continuation.finish()
    }

    func waitForExit(timeout: Duration) async throws {
        guard !isObserved else { return }
        let deadline = ContinuousClock.now + timeout
        let exited = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { [stream = exit.stream] in
                for await _ in stream {}
                return true
            }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                return false
            }
            defer { group.cancelAll() }
            return try await group.next() == true
        }
        if !exited {
            didTimeOut = true
            throw VirtualDisplayOperationError.teardownTimedOut
        }
    }
}

private struct HostConnection: Sendable {
    let process: Process
    let termination: HostTerminationObservation
    let input: FileHandle
    let output: FileHandle
    let timeout: Duration

    private struct ExchangeTimedOut: Error {}

    @MainActor
    func exchange(_ request: some Encodable) async throws -> VirtualDisplayHostResponse {
        let deadline = ContinuousClock.now + timeout
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        // A concurrent release can close the original input. Keep this exchange's
        // descriptors valid until its worker returns, even if the host exits.
        let writer = try Self.nonblockingDescriptor(input)
        defer { Darwin.close(writer) }
        let reader = try Self.nonblockingDescriptor(output)
        defer { Darwin.close(reader) }
        // Convert EPIPE into a creation error if the host exits before reading.
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0 else { throw VirtualDisplayOperationError.creationFailed }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { [data] in
                    continuation.resume(with: Result {
                        try Self.exchangeRequest(data, writer: writer, reader: reader, deadline: deadline)
                    })
                }
            }
        } catch is ExchangeTimedOut {
            // Invalidate the channel so a late acknowledgement cannot be
            // mistaken for the reply to a subsequent mode update.
            try? input.close()
            try? output.close()
            if process.isRunning { process.terminate() }
            throw VirtualDisplayOperationError.creationFailed
        }
    }

    private static func nonblockingDescriptor(_ handle: FileHandle) throws -> Int32 {
        let fd = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { throw VirtualDisplayOperationError.creationFailed }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(fd)
            throw VirtualDisplayOperationError.creationFailed
        }
        return fd
    }

    private static func exchangeRequest(
        _ request: Data, writer: Int32, reader: Int32, deadline: ContinuousClock.Instant
    ) throws -> VirtualDisplayHostResponse {
        try request.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw VirtualDisplayOperationError.creationFailed }
            var offset = 0
            while offset < bytes.count {
                let count = try transfer(writer, events: POLLOUT, deadline: deadline) {
                    Darwin.write(writer, base.advanced(by: offset), bytes.count - offset)
                }
                offset += count
            }
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = try transfer(reader, events: POLLIN, deadline: deadline) {
                Darwin.read(reader, &buffer, buffer.count)
            }
            let chunk = buffer.prefix(count)
            if let newline = chunk.firstIndex(of: 0x0A) {
                response.append(contentsOf: chunk[..<newline])
                return try JSONDecoder().decode(VirtualDisplayHostResponse.self, from: response)
            }
            response.append(contentsOf: chunk)
        }
    }

    // A writable pipe may still lack room for the entire request. Nonblocking
    // transfers and a single absolute deadline bound partial progress in either direction.
    private static func transfer(
        _ fd: Int32, events: Int32, deadline: ContinuousClock.Instant, operation: () -> Int
    ) throws -> Int {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw ExchangeTimedOut() }
            let milliseconds = (remaining / .milliseconds(1)).rounded(.up)
            let status = poll(&descriptor, 1, Int32(min(milliseconds, Double(Int32.max))))
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0 else { throw VirtualDisplayOperationError.creationFailed }
            guard ContinuousClock.now < deadline else { throw ExchangeTimedOut() }
            let count = operation()
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { throw VirtualDisplayOperationError.creationFailed }
            return count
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
        let pending = driver.prepareForRelease(token: token, termination: connection.termination)
        try connection.input.close()
        try await pending?.value
    }

    deinit {
        MainActor.assumeIsolated { _ = driver.prepareForRelease(token: token, termination: connection.termination) }
        try? connection.input.close()
        try? connection.output.close()
    }
}
