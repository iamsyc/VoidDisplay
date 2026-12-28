import Foundation
import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
import CryptoKit
import Network
import OSLog

@MainActor
package final class WebServer {
    private enum InitError: Error {
        case missingDisplayPageResource
    }

    package enum ListenerStartResult {
        case ready(boundPort: UInt16)
        case failed(error: Error)
        case timedOut
    }

    private enum LifecycleError: Error {
        case listenerCancelled
        case listenerMissingBoundPort
    }

    nonisolated static let requestHeaderTerminator = Data("\r\n\r\n".utf8)
    nonisolated static let maxRequestBytes = 32 * 1024
    nonisolated static let receiveChunkSize = 4096
    nonisolated private static let maxSignalBufferBytes = 256 * 1024

    nonisolated private static func endpointDescription(for connection: NWConnection) -> String {
        String(describing: connection.endpoint)
    }

    static func logConnectionIssue(_ operation: String, error: Error) {
        if shouldTreatAsExpectedClientDisconnect(error) {
            AppLog.web.debug(
                "\(operation, privacy: .public) ended by client disconnect: \(String(describing: error), privacy: .public)"
            )
            return
        }
        AppErrorMapper.logFailure(operation, error: error, logger: AppLog.web)
    }

    // Only the signed bundle resources are shared. Request-specific values
    // are always generated below, and a failed read can be retried.
    private static var pageTemplate: PageTemplate?

    private struct PageTemplate {
        enum Field: String, CaseIterable {
            case signal = "__SIGNAL_PATH__"
            case bootstrap = "__BOOTSTRAP_JSON__"
            case nonce = "__SCRIPT_NONCE__"
        }

        let html: String
        let fields: [(Range<String.Index>, Field)]

        init(_ html: String) {
            self.html = html
            var fields: [(Range<String.Index>, Field)] = []
            for field in Field.allCases {
                var start = html.startIndex
                while let range = html.range(of: field.rawValue, options: .literal, range: start..<html.endIndex) {
                    fields.append((range, field))
                    start = range.upperBound
                }
            }
            self.fields = fields.sorted { $0.0.lowerBound < $1.0.lowerBound }
        }

        // Scan the bundle once. Insert each value verbatim so data in a
        // bootstrap string can never be interpreted as another placeholder.
        func render(signal: String, bootstrap: String, nonce: String) -> String {
            var page = ""
            page.reserveCapacity(html.utf8.count + bootstrap.utf8.count)
            var start = html.startIndex
            for (range, field) in fields {
                page += html[start..<range.lowerBound]
                switch field {
                case .signal: page += signal
                case .bootstrap: page += bootstrap
                case .nonce: page += nonce
                }
                start = range.upperBound
            }
            page += html[start...]
            return page
        }
    }

    private static let displayPageRuntimeResourceNames = [
        "displayPageUI",
        "displayPageCodec",
        "displayPageStats",
        "displayPagePeer",
        "displayPageConnection",
        "displayPageRuntime"
    ]

    private static func loadResource(named name: String, ofType type: String) throws -> String {
        if let path = Bundle.module.path(forResource: name, ofType: type) {
            return try String(contentsOfFile: path, encoding: .utf8)
        }
        throw InitError.missingDisplayPageResource
    }

    private static func loadPageTemplate() throws -> PageTemplate {
        if let pageTemplate { return pageTemplate }
        let runtimeScript = try displayPageRuntimeResourceNames
            .map { try loadResource(named: $0, ofType: "js") }
            .joined(separator: "\n\n")
        let html = try loadResource(named: "displayPage", ofType: "html")
            .replacingOccurrences(of: "__PAGE_TITLE__", with: "Screen Share")
            .replacingOccurrences(of: "__DISPLAY_PAGE_STYLES__", with: loadResource(named: "displayPage", ofType: "css"))
            .replacingOccurrences(of: "__DISPLAY_PAGE_MESSAGES_SCRIPT__", with: loadResource(named: "displayPageMessages", ofType: "js"))
            .replacingOccurrences(of: "__DISPLAY_PAGE_RUNTIME_SCRIPT__", with: runtimeScript)
        let template = PageTemplate(html)
        pageTemplate = template
        return template
    }

    private struct ActiveConnection {
        let target: ShareTarget
        let clientID: String
        let connection: NWConnection
        let sessionHub: any SignalSessionHub
    }

    var listener: NWListener?
    var pendingHTTPRequests: [ObjectIdentifier: PendingHTTPRequest] = [:]
    let requestDeadlineClock: any Clock<Duration>
    private let template: PageTemplate
    private let requestHandler = WebRequestHandler()
    private var activeConnections: [ObjectIdentifier: ActiveConnection] = [:]
    private var signalDecodersByConnectionKey: [ObjectIdentifier: WebSocketFrameDecoder] = [:]
    private let authorizationResolver: @MainActor @Sendable (
        ShareTarget,
        ShareAccessCapability
    ) -> AuthorizedShareSession?
    private let sharingEventSink: @Sendable (SharingSessionEvent) -> Void
    private let onListenerStopped: (@MainActor @Sendable (WebServiceServerStopReason) -> Void)?
    private var didNotifyListenerStopped = false
    private var startupWaiter: CheckedContinuation<ListenerStartResult, Never>?
    private var startupTimeoutTask: Task<Void, Never>?
    nonisolated let networkQueue = DispatchQueue(
        label: "com.developerchen.voiddisplay.web.network",
        qos: .userInitiated
    )

    package init(
        using port: NWEndpoint.Port = .http,
        requestDeadlineClock: any Clock<Duration> = ContinuousClock(),
        authorizationResolver: @escaping @MainActor @Sendable (
            ShareTarget,
            ShareAccessCapability
        ) -> AuthorizedShareSession?,
        sharingEventSink: @escaping @Sendable (SharingSessionEvent) -> Void,
        onListenerStopped: (@MainActor @Sendable (WebServiceServerStopReason) -> Void)? = nil
    ) throws {
        self.requestDeadlineClock = requestDeadlineClock
        self.authorizationResolver = authorizationResolver
        self.sharingEventSink = sharingEventSink
        self.onListenerStopped = onListenerStopped

        template = try Self.loadPageTemplate()

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params, on: port)
        listener?.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleListenerState(state)
            }
        }
        listener?.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.acceptHTTPRequest(on: connection)
            }
        }
    }

    deinit {
        startupTimeoutTask?.cancel()
        startupWaiter?.resume(returning: .failed(error: LifecycleError.listenerCancelled))
        for pending in pendingHTTPRequests.values {
            pending.deadlineTask.cancel()
            pending.connection.cancel()
        }
        for activeConnection in activeConnections.values {
            activeConnection.sessionHub.removeClient(activeConnection.connection)
            activeConnection.connection.cancel()
        }
        activeConnections.removeAll()
        listener?.cancel()
        listener = nil
    }

    package func startListener(timeout: TimeInterval = 1.5) async -> ListenerStartResult {
        guard listener != nil else {
            return .failed(error: LifecycleError.listenerCancelled)
        }

        guard startupWaiter == nil else {
            return .failed(error: LifecycleError.listenerCancelled)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                completeStartupWaiter(result: .failed(error: LifecycleError.listenerCancelled))
                startupWaiter = continuation
                didNotifyListenerStopped = false

                let timeoutDuration = Duration.seconds(max(timeout, 0))
                startupTimeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeoutDuration)
                    } catch {
                        return
                    }
                    self?.completeStartupWaiter(result: .timedOut)
                }
                listener?.start(queue: networkQueue)
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopListener(reason: .startupCancelled)
            }
        }
    }

    package func disconnectAllStreamClients() {
        for key in Array(activeConnections.keys) {
            disconnectActiveConnection(forKey: key, cancelConnection: true)
        }
    }

    package var activeStreamClientCount: Int {
        activeConnections.count
    }

    package func streamClientCount(for target: ShareTarget) -> Int {
        activeConnections.values.filter { $0.target == target }.count
    }

    package func disconnectStreamClients(for targets: Set<ShareTarget>) {
        guard !targets.isEmpty else { return }
        let keysToDisconnect = activeConnections.compactMap { key, connection in
            targets.contains(connection.target) ? key : nil
        }
        for key in keysToDisconnect {
            disconnectActiveConnection(forKey: key, cancelConnection: true)
        }
    }

    package func stopListener(reason: WebServiceServerStopReason = .requested) {
        notifyListenerStoppedIfNeeded(reason: reason)
        completeStartupWaiter(result: .failed(error: LifecycleError.listenerCancelled))
        teardownListener()
    }

    private func teardownListener() {
        for pending in pendingHTTPRequests.values {
            pending.deadlineTask.cancel()
            pending.connection.cancel()
        }
        pendingHTTPRequests.removeAll()
        disconnectAllStreamClients()
        listener?.cancel()
        listener = nil
    }

    private func connectionKey(for connection: NWConnection) -> ObjectIdentifier {
        ObjectIdentifier(connection)
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            AppLog.web.info("Web listener ready.")
            guard let boundPort = listener?.port?.rawValue else {
                completeStartupWaiter(result: .failed(error: LifecycleError.listenerMissingBoundPort))
                return
            }
            completeStartupWaiter(result: .ready(boundPort: boundPort))
        case .failed(let error):
            AppErrorMapper.logFailure("Web listener failed", error: error, logger: AppLog.web)
            completeStartupWaiter(result: .failed(error: error))
            notifyListenerStoppedIfNeeded(reason: .listenerFailed)
            teardownListener()
        case .cancelled:
            AppLog.web.info("Web listener cancelled.")
            completeStartupWaiter(result: .failed(error: LifecycleError.listenerCancelled))
            notifyListenerStoppedIfNeeded(reason: .listenerCancelled)
            teardownListener()
        default:
            break
        }
    }

    private func notifyListenerStoppedIfNeeded(reason: WebServiceServerStopReason) {
        guard !didNotifyListenerStopped else { return }
        didNotifyListenerStopped = true
        onListenerStopped?(reason)
    }

    private func completeStartupWaiter(result: ListenerStartResult) {
        guard let startupWaiter else { return }
        self.startupWaiter = nil
        startupTimeoutTask?.cancel()
        startupTimeoutTask = nil
        startupWaiter.resume(returning: result)
    }

    func handleConnectionState(_ state: NWConnection.State, for connection: NWConnection) {
        switch state {
        case .failed(let error):
            Self.logConnectionIssue("Connection failed", error: error)
            removeSignalClient(connection, cancelConnection: true)
        case .cancelled:
            let endpoint = Self.endpointDescription(for: connection)
            AppLog.web.debug("Connection cancelled [\(endpoint, privacy: .private(mask: .hash))].")
            removeSignalClient(connection, cancelConnection: false)
        default:
            break
        }
    }

    private func removeSignalClient(_ connection: NWConnection, cancelConnection: Bool) {
        finishHTTPRequest(on: connection)
        let key = connectionKey(for: connection)
        disconnectActiveConnection(forKey: key, cancelConnection: cancelConnection, fallbackConnection: connection)
    }

    private func disconnectActiveConnection(
        forKey key: ObjectIdentifier,
        cancelConnection: Bool,
        fallbackConnection: NWConnection? = nil
    ) {
        signalDecodersByConnectionKey.removeValue(forKey: key)
        let connection = activeConnections[key]?.connection ?? fallbackConnection
        if let active = activeConnections.removeValue(forKey: key) {
            active.sessionHub.removeClient(active.connection)
        }
        if cancelConnection {
            connection?.cancel()
        }
    }

    private struct DisplayPageResponse {
        let html: String
        let contentSecurityPolicy: String
    }

    private func displayPage(
        for target: ShareTarget,
        accessCapability: ShareAccessCapability
    ) -> DisplayPageResponse {
        let scriptNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let html = template.render(
            signal: target.signalPath(accessCapability: accessCapability),
            bootstrap: makeDisplayPageBootstrapJSON(), nonce: scriptNonce
        )
        return DisplayPageResponse(
            html: html,
            contentSecurityPolicy: "default-src 'none'; script-src 'nonce-\(scriptNonce)'; style-src 'unsafe-inline'; connect-src 'self' ws:; media-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
        )
    }

    private func makeDisplayPageBootstrapJSON() -> String {
        WebRTCIceServerProvider.browserBootstrapJSON()
            .replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "<", with: "\\u003C")
            .replacingOccurrences(of: ">", with: "\\u003E")
    }

    func processRequest(_ content: Data?, on connection: NWConnection) {
        let endpoint = Self.endpointDescription(for: connection)
        guard let content else {
            AppLog.web.debug(
                "Received empty request content from \(endpoint, privacy: .private(mask: .hash)); closing connection."
            )
            connection.cancel()
            return
        }
        guard let request = parseHTTPRequest(from: content) else {
            sendResponseAndClose(
                requestHandler.responseData(for: .badRequest),
                on: connection,
                failureContext: "Send bad request response"
            )
            return
        }

        let decision = requestHandler.decision(
            forMethod: request.method,
            path: request.path,
            authorizationResolver: { [weak self] target, capability in
                self?.authorizationResolver(target, capability)
            }
        )

        switch decision {
        case .showDisplayPage(let session, let capability):
            let page = displayPage(
                for: session.target,
                accessCapability: capability
            )
            sendResponseAndClose(
                requestHandler.responseData(
                    for: decision,
                    htmlBody: page.html,
                    contentSecurityPolicy: page.contentSecurityPolicy
                ),
                on: connection,
                failureContext: "Send display page response"
            )
        case .openSignalSocket(let session, let capability):
            guard isValidWebSocketUpgrade(request.headers) else {
                sendResponseAndClose(
                    requestHandler.responseData(for: .badRequest),
                    on: connection,
                    failureContext: "Reject invalid websocket upgrade"
                )
                return
            }
            openSignalSocket(
                on: connection,
                session: session,
                capability: capability,
                headers: request.headers
            )
        case .badRequest, .methodNotAllowed, .notFound:
            sendResponseAndClose(
                requestHandler.responseData(for: decision),
                on: connection,
                failureContext: "Send HTTP error response"
            )
        }
    }

    private func sendResponseAndClose(
        _ response: Data,
        on connection: NWConnection,
        failureContext: String
    ) {
        connection.send(content: response, completion: .contentProcessed { error in
            Task { @MainActor in
                if let error {
                    AppErrorMapper.logFailure(failureContext, error: error, logger: AppLog.web)
                }
                connection.cancel()
            }
        })
    }

    private func openSignalSocket(
        on connection: NWConnection,
        session: AuthorizedShareSession,
        capability: ShareAccessCapability,
        headers: [String: String]
    ) {
        let target = session.target
        let endpoint = Self.endpointDescription(for: connection)
        AppLog.web.info(
            "WebServer: [\(endpoint, privacy: .private(mask: .hash))] initiating signaling WebSocket upgrade for target: \(String(describing: target))."
        )
        guard let acceptValue = makeWebSocketAcceptValue(headers: headers) else {
            sendResponseAndClose(
                requestHandler.responseData(for: .badRequest),
                on: connection,
                failureContext: "Reject invalid websocket key"
            )
            return
        }
        let hub = session.sessionHub

        let wsKeyLength = headers["sec-websocket-key"]?.count ?? 0
        AppLog.web.debug(
            "WebServer: [\(endpoint, privacy: .private(mask: .hash))] WebSocket headers validated (keyLength=\(wsKeyLength), acceptLength=\(acceptValue.count))."
        )

        let responseString = "HTTP/1.1 101 Switching Protocols\r\n" +
                             "Upgrade: websocket\r\n" +
                             "Connection: Upgrade\r\n" +
                             "Sec-WebSocket-Accept: \(acceptValue)\r\n" +
                             "\r\n"
        AppLog.web.debug(
            "WebServer: [\(endpoint, privacy: .private(mask: .hash))] sending WebSocket upgrade response."
        )
        let response = Data(responseString.utf8)
        connection.send(content: response, completion: .contentProcessed { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                if let error {
                    AppLog.web.error(
                        "WebServer: [\(endpoint, privacy: .private(mask: .hash))] WebSocket upgrade response failed: \(String(describing: error))."
                    )
                    AppErrorMapper.logFailure("Send websocket upgrade response", error: error, logger: AppLog.web)
                    connection.cancel()
                    return
                }
                guard self.pendingHTTPRequests[ObjectIdentifier(connection)] != nil,
                      let currentSession = self.authorizationResolver(target, capability),
                      currentSession.sessionHub === hub else {
                    connection.cancel()
                    return
                }
                AppLog.web.info(
                    "WebServer: [\(endpoint, privacy: .private(mask: .hash))] WebSocket upgrade succeeded."
                )
                let sharingEventSink = self.sharingEventSink
                let addResult = hub.addClient(
                    connection,
                    target: target,
                    makeClientID: { UUID().uuidString },
                    eventSink: { event in
                        sharingEventSink(event)
                    }
                )
                guard case .accepted(let clientID) = addResult else {
                    if case .rejected(let reason) = addResult {
                        hub.sendRejection(reason: reason, to: connection)
                    }
                    connection.cancel()
                    return
                }
                let key = self.connectionKey(for: connection)
                self.finishHTTPRequest(on: connection)
                self.activeConnections[key] = ActiveConnection(
                    target: target,
                    clientID: clientID,
                    connection: connection,
                    sessionHub: hub
                )
                self.signalDecodersByConnectionKey[key] = WebSocketFrameDecoder(
                    maxFramePayloadBytes: Self.maxSignalBufferBytes,
                    maxContinuationPayloadBytes: Self.maxSignalBufferBytes,
                    requiresMaskedFrames: true
                )
                self.startSignalReceiveLoop(
                    on: connection,
                    target: target,
                    sessionHub: hub
                )
            }
        })
    }

    nonisolated private func startSignalReceiveLoop(
        on connection: NWConnection,
        target: ShareTarget,
        sessionHub: any SignalSessionHub
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            if let error = error {
                AppLog.web.warning("WebServer: WebSocket receive error: \(error)")
                connection.cancel()
                return
            }
            if isComplete {
                AppLog.web.info("WebServer: WebSocket client closed connection")
                connection.cancel()
                return
            }
            guard let self else { return }

            Task { @MainActor [weak self] in
                guard let self else { return }
                let key = self.connectionKey(for: connection)
                guard let decoder = self.signalDecodersByConnectionKey[key] else {
                    self.removeSignalClient(connection, cancelConnection: true)
                    return
                }

                let decoded = decoder.ingest(content)
                if decoder.remainder.count > Self.maxSignalBufferBytes {
                    AppLog.web.warning(
                        "WebServer: Closing signaling connection due to oversized buffered signal data."
                    )
                    self.sendCloseAndRemoveSignalClient(connection, code: 1009)
                    return
                }

                if let decodeError = decoded.errors.first {
                    let closeCode = Self.closeCode(for: decodeError)
                    AppLog.web.warning(
                        "WebServer: Closing signaling connection due to websocket protocol violation: \(String(describing: decodeError), privacy: .public)"
                    )
                    self.sendCloseAndRemoveSignalClient(connection, code: closeCode)
                    return
                }

                for frame in decoded.frames {
                    switch frame {
                    case .text(let text):
                        sessionHub.receiveSignalText(text, from: connection)
                    case .ping(let payload):
                        connection.send(
                            content: encodeWebSocketPongFrame(payload),
                            completion: .contentProcessed { error in
                                if let error {
                                    Task { @MainActor in
                                        Self.logConnectionIssue("Send websocket pong frame", error: error)
                                    }
                                }
                            }
                        )
                    case .close:
                        self.sendCloseAndRemoveSignalClient(connection, code: 1000)
                    case .binary:
                        let errorFrame = encodeWebSocketTextFrame(
                            #"{"type":"error","reason":"binary_signal_not_allowed"}"#
                        )
                        connection.send(content: errorFrame, completion: .contentProcessed { [weak self] _ in
                            Task { @MainActor [weak self] in
                                self?.sendCloseAndRemoveSignalClient(connection, code: 1003)
                            }
                        })
                    case .pong:
                        break
                    }
                }

                guard self.activeConnections[key] != nil else {
                    return
                }
                self.startSignalReceiveLoop(
                    on: connection,
                    target: target,
                    sessionHub: sessionHub
                )
            }
        }
    }

    nonisolated private static func closeCode(for decodeError: WebSocketFrameDecodeError) -> UInt16 {
        switch decodeError {
        case .framePayloadTooLarge, .continuationPayloadTooLarge, .oversizedControlFramePayload:
            return 1009
        case .invalidUTF8Text:
            return 1007
        default:
            return 1002
        }
    }

    private func sendCloseAndRemoveSignalClient(_ connection: NWConnection, code: UInt16) {
        connection.send(
            content: encodeWebSocketCloseFrame(code: code),
            completion: .contentProcessed { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.removeSignalClient(connection, cancelConnection: true)
                }
            }
        )

        // Ensure teardown still completes when NWConnection send completion is delayed or dropped.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.removeSignalClient(connection, cancelConnection: true)
        }
    }

    private func isValidWebSocketUpgrade(_ headers: [String: String]) -> Bool {
        guard let connection = headers["connection"]?.lowercased(),
              connection.contains("upgrade"),
              headers["upgrade"]?.lowercased() == "websocket",
              headers["sec-websocket-version"] == "13",
              headers["sec-websocket-key"] != nil,
              let host = headers["host"],
              let origin = headers["origin"],
              origin.caseInsensitiveCompare("http://\(host)") == .orderedSame else {
            return false
        }
        return true
    }

    private func makeWebSocketAcceptValue(headers: [String: String]) -> String? {
        guard let key = headers["sec-websocket-key"] else { return nil }
        let value = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(value.utf8))
        return Data(digest).base64EncodedString()
    }

}
