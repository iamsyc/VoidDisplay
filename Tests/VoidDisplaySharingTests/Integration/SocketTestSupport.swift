@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
import Darwin
import Foundation
import Network

enum SocketIntegrationError: Error, Equatable {
    case connectionRefused
    case socketCreationFailed
    case bindFailed
    case sendFailed
    case receiveFailed
    case timeout
    case pollingFailed
}

let socketTestAccessCapability = ShareAccessCapability(
    pathComponent: String(repeating: "a", count: ShareAccessCapability.pathComponentLength)
)!

// poll(2) may block for the entire HTTP expiry interval. A detached Swift task
// would still occupy a cooperative worker needed by other tests and their timers.
private let socketPollQueue = DispatchQueue(label: "VoidDisplayTests.socket-poll", attributes: .concurrent)

private func waitForSocket(_ fd: Int32, events: Int32, deadline: ContinuousClock.Instant) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        socketPollQueue.async {
            continuation.resume(with: Result { try pollSocket(fd, events: events, deadline: deadline) })
        }
    }
}

// One monotonic budget across partial writes, reads and interruptions. A stream of
// individual bytes cannot extend the deadline or turn a truncated response into success.
private func pollSocket(_ fd: Int32, events: Int32, deadline: ContinuousClock.Instant) throws {
    var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
    while true {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw SocketIntegrationError.timeout }
        let parts = remaining.components
        let ms = parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
        let status = poll(&descriptor, 1, Int32(clamping: max(1, ms)))
        if status < 0 && errno == EINTR { continue }
        if status == 0 { continue }
        guard status > 0, descriptor.revents & Int16(POLLNVAL) == 0 else {
            throw SocketIntegrationError.pollingFailed
        }
        return
    }
}

func sendAll(_ fd: Int32, data: Data, deadline: ContinuousClock.Instant = .now + .seconds(5)) async throws {
    var bytesSent = 0
    while bytesSent < data.count {
        guard ContinuousClock.now < deadline else { throw SocketIntegrationError.timeout }
        let sent = try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { throw SocketIntegrationError.sendFailed }
            let count = Darwin.send(fd, base.advanced(by: bytesSent), buffer.count - bytesSent, MSG_DONTWAIT)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { return 0 }
            guard count > 0 else { throw SocketIntegrationError.sendFailed }
            return count
        }
        if sent == 0 { try await waitForSocket(fd, events: POLLOUT, deadline: deadline) }
        bytesSent += sent
    }
}

func connectLoopbackSocket(
    port: UInt16, deadline: ContinuousClock.Instant = .now + .seconds(5)
) async throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw SocketIntegrationError.socketCreationFailed }
    var connected = false
    defer { if !connected { close(fd) } }
    var noSIGPIPE: Int32 = 1
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size)) == 0,
          fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw SocketIntegrationError.socketCreationFailed }

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let result = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
            connect(fd, sockAddr, socklen_t(MemoryLayout<sockaddr_in>.stride))
        }
    }
    if result < 0 {
        guard errno == EINPROGRESS else { throw SocketIntegrationError.connectionRefused }
        try await waitForSocket(fd, events: POLLOUT, deadline: deadline)
        var failure: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0, failure == 0 else {
            throw SocketIntegrationError.connectionRefused
        }
    }
    connected = true
    return fd
}

private func readChunk(_ fd: Int32, deadline: ContinuousClock.Instant, allowReset: Bool = false) async throws -> Data? {
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        guard ContinuousClock.now < deadline else { throw SocketIntegrationError.timeout }
        let count = recv(fd, &buffer, buffer.count, MSG_DONTWAIT)
        if count > 0 { return Data(buffer.prefix(count)) }
        if count == 0 { return nil }
        if errno == EAGAIN || errno == EINTR {
            try await waitForSocket(fd, events: POLLIN, deadline: deadline)
            continue
        }
        if allowReset && (errno == ECONNRESET || errno == ENOTCONN) { return nil }
        throw SocketIntegrationError.receiveFailed
    }
}

func sendRequestAndReadUntilClose(
    port: UInt16, request: Data, timeoutMilliseconds: Int = 5000
) async throws -> Data {
    let deadline = ContinuousClock.now + .milliseconds(timeoutMilliseconds)
    let fd = try await connectLoopbackSocket(port: port, deadline: deadline)
    defer { close(fd) }
    try await sendAll(fd, data: request, deadline: deadline)
    _ = shutdown(fd, SHUT_WR)
    var response = Data()
    while let chunk = try await readChunk(fd, deadline: deadline) {
        response.append(chunk)
    }
    return response
}

func readUntilHeaderTerminator(from fd: Int32, deadline: ContinuousClock.Instant) async throws -> Data {
    let terminator = Data("\r\n\r\n".utf8)
    var collected = Data()
    while let chunk = try await readChunk(fd, deadline: deadline) {
        collected.append(chunk)
        if let range = collected.range(of: terminator) { return collected.prefix(upTo: range.upperBound) }
    }
    throw SocketIntegrationError.receiveFailed
}

func waitForCloseOrEOF(from fd: Int32, deadlineSeconds: TimeInterval) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(deadlineSeconds)
    let decoder = WebSocketFrameDecoder(
        maxFramePayloadBytes: Int.max,
        maxContinuationPayloadBytes: Int.max
    )
    do {
        while let chunk = try await readChunk(fd, deadline: deadline, allowReset: true) {
            for frame in decoder.ingest(chunk).frames {
                if case .close = frame { return true }
            }
        }
        return true
    } catch SocketIntegrationError.timeout {
        return false
    }
}

func makeMaskedTextFrame(_ text: String) -> Data {
    let payload = Data(text.utf8)
    let mask: [UInt8] = [0x10, 0x32, 0x54, 0x76]
    var frame = Data([0x81])
    if payload.count <= 125 {
        frame.append(0x80 | UInt8(payload.count))
    } else if payload.count <= Int(UInt16.max) {
        frame.append(0x80 | 126)
        var length = UInt16(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    } else {
        frame.append(0x80 | 127)
        var length = UInt64(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    }
    frame.append(contentsOf: mask)
    for (index, byte) in payload.enumerated() {
        frame.append(byte ^ mask[index % 4])
    }
    return frame
}

func websocketUpgradeRequest(
    path: String,
    port: UInt16,
    includeOrigin: Bool = true,
    origin: String? = nil
) -> Data {
    let originHeader = includeOrigin
        ? "Origin: \(origin ?? "http://127.0.0.1:\(port)")\r\n"
        : ""
    let request =
        "GET \(path) HTTP/1.1\r\n" +
        "Host: 127.0.0.1:\(port)\r\n" +
        originHeader +
        "Upgrade: websocket\r\n" +
        "Connection: Upgrade\r\n" +
        "Sec-WebSocket-Version: 13\r\n" +
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
        "\r\n"
    return Data(request.utf8)
}

@MainActor
func startServerOnRandomPort(
    candidates: [UInt16] = TestPortAllocator.randomPortCandidates(count: 16),
    requestDeadlineClock: any Clock<Duration> = ContinuousClock(),
    authorizationResolver: @escaping @MainActor @Sendable (
        ShareTarget,
        ShareAccessCapability
    ) -> AuthorizedShareSession?,
    sharingEventSink: @escaping @Sendable (SharingSessionEvent) -> Void = { _ in }
) async throws -> (server: WebServer, port: UInt16) {
    for candidate in candidates {
        guard let endpointPort = NWEndpoint.Port(rawValue: candidate) else {
            continue
        }
        do {
            let server = try WebServer(
                using: endpointPort,
                requestDeadlineClock: requestDeadlineClock,
                authorizationResolver: authorizationResolver,
                sharingEventSink: sharingEventSink
            )
            switch await server.startListener() {
            case .ready(let boundPort) where boundPort == candidate:
                return (server, boundPort)
            case .ready:
                server.stopListener()
                throw SocketIntegrationError.bindFailed
            case .timedOut:
                server.stopListener()
                throw SocketIntegrationError.timeout
            case .failed(let error):
                server.stopListener()
                throw error
            }
        } catch {
            guard case .portInUse = WebServiceController.classifyStartFailure(
                error: error, requestedPort: candidate
            ) else { throw error }
        }
    }
    throw SocketIntegrationError.bindFailed
}
