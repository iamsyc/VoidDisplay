@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplaySharingTestingSupport
import Foundation
@testable import VoidDisplayTestingSupport
import ScreenCaptureKit
import Darwin
import Testing

@MainActor
@Suite(.serialized)
struct WebServerSocketIntegrationTests {
    @Test func socketWriteAfterShutdownThrowsWithoutTerminatingProcess() async throws {
        let setup = try await startMainSignalServer(sessionHub: TestSignalSessionHub())
        defer { setup.server.stopListener() }
        let socket = try await connectLoopbackSocket(port: setup.port)
        defer { close(socket) }

        #expect(shutdown(socket, SHUT_WR) == 0)
        await #expect(throws: SocketIntegrationError.self) {
            try await sendAll(socket, data: Data([0]))
        }
    }

    private static let mainAliasShareID: UInt32 = 5
    private static let replacementMainAliasShareID: UInt32 = 6
    private static let mainDisplayPath = ShareTarget.main.displayPath(
        accessCapability: socketTestAccessCapability
    )
    private static let mainSignalPath = ShareTarget.main.signalPath(
        accessCapability: socketTestAccessCapability
    )
    private static let secondaryDisplayPath = ShareTarget.id(7).displayPath(
        accessCapability: socketTestAccessCapability
    )
    private static let secondarySignalPath = ShareTarget.id(7).signalPath(
        accessCapability: socketTestAccessCapability
    )

    @Test func incompleteHTTPRequestExpiresWithoutClientEOF() async throws {
        let clock = ManualTestClock()
        let setup = try await startServerOnRandomPort(
            requestDeadlineClock: clock,
            authorizationResolver: { _, _ in nil }
        )
        defer { setup.server.stopListener() }
        let socket = try await connectLoopbackSocket(port: setup.port)
        defer { close(socket) }
        try await sendAll(socket, data: Data("GET / HTTP/1.1\r\n".utf8))

        let armed = await waitUntil { clock.pendingSleepCount == 1 }
        try #require(armed)
        clock.advance(by: .seconds(5) - .milliseconds(1))
        #expect(clock.pendingSleepCount == 1)
        #expect(setup.server.pendingHTTPRequests.count == 1)
        clock.advance(by: .milliseconds(1))
        #expect(clock.pendingSleepCount == 0)
        let closed = try await waitForCloseOrEOF(from: socket, deadlineSeconds: 2)
        #expect(closed, "Incomplete headers must expire without a client closing its write side.")
        #expect(setup.server.pendingHTTPRequests.isEmpty)
    }

    @Test func pendingHTTPRequestLimitReleasesCapacityAfterDisconnect() async throws {
        let setup = try await startMainSignalServer(sessionHub: TestSignalSessionHub())
        defer { setup.server.stopListener() }
        var pendingSockets: [Int32] = []
        defer { pendingSockets.forEach { close($0) } }
        for _ in 0..<32 {
            pendingSockets.append(try await connectLoopbackSocket(port: setup.port))
        }
        let rejectedSocket = try await connectLoopbackSocket(port: setup.port)
        defer { close(rejectedSocket) }
        #expect(try await waitForSocketClose(rejectedSocket))

        close(pendingSockets.removeFirst())
        let capacityReleased = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            setup.server.pendingHTTPRequests.count == 31
        }
        try #require(capacityReleased)
        let socket = try await connectLoopbackSocket(port: setup.port)
        defer { close(socket) }
        try await sendAll(socket, data: Data("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8))
        let response = try await readUntilHeaderTerminator(from: socket, deadline: .now + .seconds(2))
        #expect(String(decoding: response, as: UTF8.self).contains("HTTP/1.1 404 Not Found"))
        setup.server.stopListener()
        let remainingSocket = try #require(pendingSockets.first)
        #expect(try await waitForSocketClose(remainingSocket))
    }

    @Test func stoppedListenerAllowsImmediateSamePortRestartAfterActiveWebSocketTraffic() async throws {
        let sessionHub = TestSignalSessionHub()
        let setup = try await startMainSignalServer(sessionHub: sessionHub)
        let firstServer = setup.server
        let portValue = setup.port

        let socket = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        defer { close(socket) }
        let connected = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            firstServer.activeStreamClientCount == 1 && sessionHub.activeClientCount == 1
        }
        #expect(connected)

        firstServer.stopListener()
        #expect(try await waitForSocketClose(socket))

        let rebound = try await startServerOnRandomPort(
            candidates: [portValue], authorizationResolver: { _, _ in nil }
        )
        defer { rebound.server.stopListener() }
        #expect(rebound.port == portValue)
        let probe = try await connectLoopbackSocket(port: rebound.port)
        close(probe)
    }

    @Test func socketRejectsPartialResponsesAtEOFAndDeadline() async throws {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        let partial = Data("HTTP/1.1 200 OK\r\n".utf8)
        try await sendAll(pair[1], data: partial)
        await #expect(throws: SocketIntegrationError.timeout) {
            try await readUntilHeaderTerminator(from: pair[0], deadline: .now + .milliseconds(30))
        }
        try await sendAll(pair[1], data: partial)
        try #require(shutdown(pair[1], SHUT_WR) == 0)
        await #expect(throws: SocketIntegrationError.receiveFailed) {
            try await readUntilHeaderTerminator(from: pair[0], deadline: .now + .seconds(1))
        }
    }

    @Test func occupiedCandidateIsSkippedAndReplacementReallyListens() async throws {
        let occupied = socket(AF_INET, SOCK_STREAM, 0)
        try #require(occupied >= 0)
        defer { close(occupied) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                return bind(occupied, raw, size) == 0 && listen(occupied, 1) == 0
                    && getsockname(occupied, raw, &size) == 0
            }
        }
        try #require(bound)
        let busy = UInt16(bigEndian: address.sin_port)
        let next = try #require(TestPortAllocator.availableCandidate())
        let setup = try await startServerOnRandomPort(
            candidates: [busy, next], authorizationResolver: { _, _ in nil }
        )
        defer { setup.server.stopListener() }
        try #require(setup.port == next && setup.port != busy)
        let response = try await sendRequestAndReadUntilClose(
            port: next, request: Data("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
        )
        #expect(response.starts(with: "HTTP/1.1 404 Not Found".utf8))
    }

    private func startSharingServiceOnRandomPort(_ service: SharingService) async throws -> UInt16 {
        // A busy port triggers the service's fixed-port restart backoff.
        // Check candidates first, then still handle a race at the real bind.
        for _ in 0..<16 {
            guard let port = TestPortAllocator.availableCandidate() else { break }
            let result = await service.startWebService(requestedPort: port)
            if result == .failed(.portInUse(port: port)) { continue }
            if let failure = result.failure { throw failure }
            try #require(result == .started(WebServiceBinding(requestedPort: port, boundPort: port)))
            return port
        }
        throw SocketIntegrationError.bindFailed
    }

    @Test func revokingOneShareOnLiveListenerLeavesSecondPageUsable() async throws {
        let files = TestPersistence()
        defer { withExtendedLifetime(files) {} }
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { display, _ in
                .started(DisplayShareSubscription(
                    displayID: display.displayID,
                    shareFrameConsumer: TestSignalSessionHub(),
                    cancelClosure: {},
                    prepareForSharingClosure: {},
                    releasePreparedShareClosure: {}
                ))
            }
        )
        coordinator.registerShareableDisplays([
            .init(displayID: 401, isMain: false, virtualSerial: 7),
            .init(displayID: 402, isMain: false, virtualSerial: 8)
        ])
        let service = SharingService(sharingCoordinator: coordinator)
        defer { service.stopWebService() }
        let port = try await startSharingServiceOnRandomPort(service)
        try #require(service.isWebServiceRunning && service.webServicePortValue == port)
        for id in [UInt32(401), 402] {
            let display = SharedMockSCDisplay.make(displayID: id, width: 1920, height: 1080)
            guard case .started = try await service.startSharing(display: display) else {
                Issue.record("Expected both shared sources to start.")
                return
            }
        }
        let first = try #require(coordinator.sharePagePath(for: 401))
        let second = try #require(coordinator.sharePagePath(for: 402))
        func signal(_ path: String) -> String { path.replacingOccurrences(of: "/display/", with: "/signal/") }
        var nonces: Set<String> = []
        func status(_ path: String) async throws -> Int? {
            let request = Data("GET \(path) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
            let response = try await sendRequestAndReadUntilClose(port: port, request: request)
            let parts = String(decoding: response.prefix(32), as: UTF8.self).split(separator: " ")
            guard parts.first == "HTTP/1.1" else { return nil }
            let code = parts.dropFirst().first.flatMap { Int($0) }
            if code == 200 {
                let start = try #require(response.range(of: Data("script-src 'nonce-".utf8))?.upperBound)
                let end = try #require(response[start...].firstIndex(of: UInt8(ascii: "'")))
                let nonce = String(decoding: response[start..<end], as: UTF8.self)
                #expect(!nonce.isEmpty)
                #expect(nonces.insert(nonce).inserted)
                #expect(response.containsUTF8("nonce=\"\(nonce)\""))
                #expect(response.containsUTF8(signal(path)))
                #expect(!response.containsUTF8(signal(path == first ? second : first)))
            }
            return code
        }
        try #require(try await status(first) == 200)
        try #require(try await status(second) == 200)
        let socketA = try await openWebSocket(path: signal(first), port: port)
        defer { close(socketA) }
        let socketB = try await openWebSocket(path: signal(second), port: port)
        defer { close(socketB) }
        for socket in [socketA, socketB] {
            try await sendAll(socket, data: makeMaskedTextFrame(#"{"type":"offer","sdp":"v=0"}"#))
        }
        try #require(await waitUntil { service.activeStreamClientCount == 2 })

        service.stopSharing(displayID: 401)
        try #require(try await waitForSocketClose(socketA))
        try #require(await waitUntil { service.activeStreamClientCount == 1 })
        #expect(try await status(first) == 404)
        #expect(try await status(second) == 200)
        #expect(coordinator.isSharing(displayID: 402))
        try await sendAll(socketB, data: makeMaskedCloseFrame())
        #expect(await waitUntil { service.activeStreamClientCount == 0 })
    }

    @Test func displayRouteEmbedsBootstrapJSON() async throws {
        setenv("VOIDDISPLAY_WEBRTC_ICE_SERVERS", "stun:127.0.0.1:3478,turn:127.0.0.1:3479", 1)
        defer { unsetenv("VOIDDISPLAY_WEBRTC_ICE_SERVERS") }

        let setup = try await startMainSignalServer(sessionHub: TestSignalSessionHub())
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        let request = Data("GET \(Self.mainDisplayPath) HTTP/1.1\r\nHost: 127.0.0.1:\(portValue)\r\n\r\n".utf8)
        let responseData = try await sendRequestAndReadUntilClose(port: portValue, request: request)

        let responseText = try #require(String(data: responseData, encoding: .utf8))
        #expect(responseData.containsUTF8("HTTP/1.1 200 OK"))
        #expect(responseData.containsUTF8("<title>Screen Share</title>"))
        #expect(responseData.containsUTF8(#"id="voiddisplay-bootstrap""#))
        #expect(responseData.containsUTF8(#""iceServers":[{"urls":["stun:127.0.0.1:3478","turn:127.0.0.1:3479"]}]"#))
        #expect(responseData.containsUTF8("/signal/\(Self.mainAliasShareID)/\(socketTestAccessCapability.rawValue)"))
        #expect(responseData.containsUTF8("Content-Security-Policy: default-src 'none'; script-src 'nonce-"))
        let nonceMarker = "nonce=\""
        let nonceStart = try #require(responseText.range(of: nonceMarker)?.upperBound)
        let nonceEnd = try #require(responseText[nonceStart...].firstIndex(of: "\""))
        let nonce = String(responseText[nonceStart..<nonceEnd])
        #expect(nonce.isEmpty == false)
        #expect(responseData.containsUTF8("script-src 'nonce-\(nonce)'"))
        #expect(responseData.containsUTF8("__SCRIPT_NONCE__") == false)
        #expect(responseData.containsUTF8("__SIGNAL_PATH__") == false)
        #expect(responseData.containsUTF8("__DISPLAY_PAGE_RUNTIME_SCRIPT__") == false)
        let functions = [
            "registerDisplayPageUI", "registerDisplayPageCodec", "registerDisplayPageStats",
            "registerDisplayPagePeer", "registerDisplayPageConnection", "startDisplayPageRuntime"
        ]
        var previous = responseData.startIndex
        for name in functions {
            let marker = Data("function \(name)".utf8)
            let first = try #require(responseData.range(of: marker), "Missing \(name)")
            #expect(previous < first.lowerBound, "Out of order: \(name)")
            previous = first.lowerBound
        }
        #expect(responseData.containsUTF8("Main Display") == false)
    }

    @Test func secondaryDisplayRouteAlsoUsesGenericPageTitle() async throws {
        let setup = try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                guard target == .id(7), capability == socketTestAccessCapability else { return nil }
                return AuthorizedShareSession(id: 7, sessionHub: TestSignalSessionHub())
            }
        )
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        let request = Data("GET \(Self.secondaryDisplayPath) HTTP/1.1\r\nHost: 127.0.0.1:\(portValue)\r\n\r\n".utf8)
        let responseData = try await sendRequestAndReadUntilClose(port: portValue, request: request)

        try #require(String(data: responseData, encoding: .utf8) != nil)
        #expect(responseData.containsUTF8("HTTP/1.1 200 OK"))
        #expect(responseData.containsUTF8("<title>Screen Share</title>"))
        #expect(responseData.containsUTF8(Self.secondarySignalPath))
        #expect(responseData.containsUTF8("Display 7") == false)
    }

    @Test func legacyAndInvalidCapabilityRoutesAreRejectedWithoutLeakingTargetState() async throws {
        let setup = try await startMainSignalServer(sessionHub: TestSignalSessionHub())
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }
        let invalidCapability = String(
            repeating: "d",
            count: ShareAccessCapability.pathComponentLength
        )
        let paths = [
            "/display",
            "/display/\(Self.mainAliasShareID)",
            "/display/\(Self.mainAliasShareID)/\(invalidCapability)",
            "/signal",
            "/signal/\(Self.mainAliasShareID)",
            "/signal/\(Self.mainAliasShareID)/\(invalidCapability)"
        ]

        for path in paths {
            let request = Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(portValue)\r\n\r\n".utf8)
            let responseData = try await sendRequestAndReadUntilClose(port: portValue, request: request)
            let responseText = try #require(String(data: responseData, encoding: .utf8))
            #expect(responseText.contains("HTTP/1.1 404 Not Found"), "Unexpected response for \(path)")
        }
    }

    @Test func oversizedHTTPRequestHeaderClosesConnectionWithoutResponse() async throws {
        let setup = try await startMainSignalServer(sessionHub: TestSignalSessionHub())
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        var request = Data("GET / HTTP/1.1\r\nX-Fill: ".utf8)
        request.append(Data(repeating: 0x61, count: 33 * 1024))
        let responseData = try await sendRequestAndReadUntilClose(
            port: portValue,
            request: request,
            timeoutMilliseconds: 2_000
        )

        #expect(responseData.isEmpty)
        #expect(server.activeStreamClientCount == 0)
    }

    @Test func websocketUpgradeRequiresSameOriginAfterCapabilityValidation() async throws {
        let sessionHub = TestSignalSessionHub()
        let setup = try await startMainSignalServer(sessionHub: sessionHub)
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }
        let requests = [
            websocketUpgradeRequest(
                path: Self.mainSignalPath,
                port: portValue,
                includeOrigin: false
            ),
            websocketUpgradeRequest(
                path: Self.mainSignalPath,
                port: portValue,
                origin: "http://attacker.invalid"
            )
        ]

        for request in requests {
            let responseData = try await sendRequestAndReadUntilClose(port: portValue, request: request)
            let responseText = try #require(String(data: responseData, encoding: .utf8))
            #expect(responseText.contains("HTTP/1.1 400 Bad Request"))
        }
        #expect(server.activeStreamClientCount == 0)
        #expect(sessionHub.activeClientCount == 0)
    }

    @Test func websocketUpgradeRejectsCapabilityRevokedBeforeClientRegistration() async throws {
        let sessionHub = TestSignalSessionHub()
        var authorizationCallCount = 0
        let setup = try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                authorizationCallCount += 1
                guard authorizationCallCount == 1,
                      capability == socketTestAccessCapability,
                      Self.resolveMainAliasTarget(target) != nil else {
                    return nil
                }
                return AuthorizedShareSession(id: Self.mainAliasShareID, sessionHub: sessionHub)
            }
        )
        let server = setup.server
        defer { server.stopListener() }

        let socket = try await openWebSocket(path: Self.mainSignalPath, port: setup.port)
        defer { close(socket) }

        #expect(try await waitForSocketClose(socket))
        #expect(authorizationCallCount == 2)
        #expect(server.activeStreamClientCount == 0)
        #expect(sessionHub.activeClientCount == 0)
    }

    @Test func websocketUpgradeRejectsReplacementHubBeforeClientRegistration() async throws {
        let initialHub = TestSignalSessionHub()
        let replacementHub = TestSignalSessionHub()
        var authorizationCallCount = 0
        let setup = try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                authorizationCallCount += 1
                guard capability == socketTestAccessCapability,
                      Self.resolveMainAliasTarget(target) != nil else {
                    return nil
                }
                let hub = authorizationCallCount == 1 ? initialHub : replacementHub
                return AuthorizedShareSession(id: Self.mainAliasShareID, sessionHub: hub)
            }
        )
        let server = setup.server
        defer { server.stopListener() }

        let socket = try await openWebSocket(path: Self.mainSignalPath, port: setup.port)
        defer { close(socket) }

        #expect(try await waitForSocketClose(socket))
        #expect(authorizationCallCount == 2)
        #expect(server.activeStreamClientCount == 0)
        #expect(initialHub.activeClientCount == 0)
        #expect(replacementHub.activeClientCount == 0)
    }

    @Test func websocketUpgradeRegistersClientAfterSameHubReauthorization() async throws {
        let sessionHub = TestSignalSessionHub()
        var authorizationCallCount = 0
        var authorizedTargets: [ShareTarget] = []
        let setup = try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                authorizationCallCount += 1
                authorizedTargets.append(target)
                guard capability == socketTestAccessCapability,
                      Self.resolveMainAliasTarget(target) != nil else {
                    return nil
                }
                return AuthorizedShareSession(id: Self.mainAliasShareID, sessionHub: sessionHub)
            }
        )
        let server = setup.server
        defer { server.stopListener() }

        let socket = try await openWebSocket(path: Self.mainSignalPath, port: setup.port)
        defer { close(socket) }

        let registered = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            authorizationCallCount == 2 &&
                server.activeStreamClientCount == 1 &&
                sessionHub.activeClientCount == 1
        }
        #expect(registered)
        #expect(authorizedTargets == [.main, .id(Self.mainAliasShareID)])
    }

    @Test func oversizedIncompleteSignalFrameClosesConnection() async throws {
        let sessionHub = TestSignalSessionHub()
        let setup = try await startMainSignalServer(sessionHub: sessionHub)
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }
        let fd = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        defer { close(fd) }
        try #require(await waitUntil { sessionHub.activeClientCount == 1 })
        try await sendAll(fd, data: makeIncompleteMaskedFrameChunk(announcedPayloadLength: 900_000, partialPayloadBytes: 0))
        #expect(try await waitForSocketClose(fd))
    }

    @Test func clientCloseFrameLeavesNoGhostClientsInSharingSnapshot() async throws {
        let sessionHub = TestSignalSessionHub()
        let aggregator = SharingStateAggregator()
        let setup = try await startMainSignalServer(
            sessionHub: sessionHub,
            sharingEventSink: { event in
                Task { @MainActor in
                    aggregator.record(event)
                }
            }
        )
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        let fd = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        defer { close(fd) }
        try #require(await waitUntil {
            sessionHub.activeClientCount == 1 && aggregator.currentSnapshot.signalingConnections == 1
        })
        try await sendAll(fd, data: makeMaskedCloseFrame())
        #expect(try await waitForSocketClose(fd))

        let clientCleared = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            server.activeStreamClientCount == 0 &&
            sessionHub.activeClientCount == 0 &&
            aggregator.currentSnapshot.signalingConnections == 0 &&
            aggregator.currentSnapshot.streamingPeers == 0 &&
            aggregator.currentSnapshot.clientsByTarget[.id(Self.mainAliasShareID)]?.isEmpty ?? true
        }
        #expect(clientCleared)
    }

    @Test func sameTargetPeersAccumulateStreamingCounts() async throws {
        let aggregator = SharingStateAggregator()
        let sessionHub = TestSignalSessionHub()
        let setup = try await startMainSignalServer(
            sessionHub: sessionHub,
            sharingEventSink: { event in
                Task { @MainActor in
                    aggregator.record(event)
                }
            }
        )
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        let firstSocket = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        let secondSocket = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        defer {
            close(firstSocket)
            close(secondSocket)
        }

        try await sendAll(firstSocket, data: makeMaskedTextFrame(#"{"type":"offer","sdp":"v=0"}"#))
        try await sendAll(secondSocket, data: makeMaskedTextFrame(#"{"type":"offer","sdp":"v=0"}"#))

        let accumulated = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            let snapshot = aggregator.currentSnapshot
            return snapshot.signalingConnections == 2 &&
                snapshot.streamingPeers == 2 &&
                snapshot.signalingConnectionsByTarget[.id(Self.mainAliasShareID)] == 2 &&
                snapshot.streamingPeersByTarget[.id(Self.mainAliasShareID)] == 2
        }
        #expect(accumulated)

        try await sendAll(firstSocket, data: makeMaskedCloseFrame())
        try await sendAll(secondSocket, data: makeMaskedCloseFrame())
        #expect(try await waitForSocketClose(firstSocket))
        #expect(try await waitForSocketClose(secondSocket))

        let cleared = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            aggregator.currentSnapshot.signalingConnections == 0 &&
            aggregator.currentSnapshot.streamingPeers == 0
        }
        #expect(cleared)
    }

    @Test func existingAliasConnectionKeepsBoundHubAfterMainMappingChanges() async throws {
        let aggregator = SharingStateAggregator()
        let sessionHub = TestSignalSessionHub()
        let mainShareIDBox = MutableShareIDBox(Self.mainAliasShareID)
        let setup = try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                guard capability == socketTestAccessCapability else { return nil }
                let id: UInt32
                switch target {
                case .main:
                    id = mainShareIDBox.value
                case .id(let resolvedID) where resolvedID == Self.mainAliasShareID || resolvedID == Self.replacementMainAliasShareID:
                    guard resolvedID == mainShareIDBox.value else { return nil }
                    id = resolvedID
                default:
                    return nil
                }
                return AuthorizedShareSession(id: id, sessionHub: sessionHub)
            },
            sharingEventSink: { event in
                Task { @MainActor in
                    aggregator.record(event)
                }
            }
        )
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        let socket = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        defer { close(socket) }

        let connected = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            let snapshot = aggregator.currentSnapshot
            return snapshot.signalingConnectionsByTarget[.id(Self.mainAliasShareID)] == 1 &&
                sessionHub.activeClientCount == 1
        }
        #expect(connected)

        mainShareIDBox.setValue(Self.replacementMainAliasShareID)

        try await sendAll(socket, data: makeMaskedTextFrame(#"{"type":"offer","sdp":"v=0"}"#))

        let offerStillHandledByBoundHub = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            let snapshot = aggregator.currentSnapshot
            return snapshot.streamingPeersByTarget[.id(Self.mainAliasShareID)] == 1
        }
        #expect(offerStillHandledByBoundHub)

        try await sendAll(socket, data: makeMaskedCloseFrame())
        #expect(try await waitForSocketClose(socket))

        let cleared = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            let snapshot = aggregator.currentSnapshot
            return snapshot.signalingConnections == 0 &&
                snapshot.streamingPeers == 0 &&
                sessionHub.activeClientCount == 0
        }
        #expect(cleared)
    }

    @Test func targetedDisconnectRemovesOnlyMatchingConnections() async throws {
        let aggregator = SharingStateAggregator()
        let mainHub = TestSignalSessionHub()
        let secondaryHub = TestSignalSessionHub()
        let setup = try await startMainAndSecondarySignalServer(
            mainHub: mainHub,
            secondaryHub: secondaryHub,
            sharingEventSink: { event in
                Task { @MainActor in
                    aggregator.record(event)
                }
            }
        )
        let server = setup.server
        let portValue = setup.port
        defer { server.stopListener() }

        let mainSocket = try await openWebSocket(path: Self.mainSignalPath, port: portValue)
        let secondarySocket = try await openWebSocket(path: Self.secondarySignalPath, port: portValue)
        defer {
            close(mainSocket)
            close(secondarySocket)
        }

        try await sendAll(mainSocket, data: makeMaskedTextFrame(#"{"type":"offer","sdp":"v=0"}"#))
        try await sendAll(secondarySocket, data: makeMaskedTextFrame(#"{"type":"offer","sdp":"v=0"}"#))

        let connected = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            let snapshot = aggregator.currentSnapshot
            return snapshot.signalingConnections == 2 &&
                snapshot.streamingPeers == 2 &&
                mainHub.activeClientCount == 1 &&
                secondaryHub.activeClientCount == 1
        }
        #expect(connected)

        server.disconnectStreamClients(for: [.id(Self.mainAliasShareID)])

        let mainClosed = try await waitForSocketClose(mainSocket)
        #expect(mainClosed)

        let targetedDisconnectObserved = await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            let snapshot = aggregator.currentSnapshot
            return snapshot.signalingConnections == 1 &&
                snapshot.streamingPeers == 1 &&
                snapshot.signalingConnectionsByTarget[.id(Self.mainAliasShareID)] == nil &&
                snapshot.streamingPeersByTarget[.id(Self.mainAliasShareID)] == nil &&
                snapshot.signalingConnectionsByTarget[.id(7)] == 1 &&
                snapshot.streamingPeersByTarget[.id(7)] == 1 &&
                mainHub.activeClientCount == 0 &&
                secondaryHub.activeClientCount == 1 &&
                server.streamClientCount(for: .id(Self.mainAliasShareID)) == 0 &&
                server.streamClientCount(for: .id(7)) == 1
        }
        #expect(targetedDisconnectObserved)

        try await sendAll(secondarySocket, data: makeMaskedCloseFrame())
        #expect(try await waitForSocketClose(secondarySocket))
    }

    private func startMainSignalServer(
        sessionHub: TestSignalSessionHub,
        sharingEventSink: @escaping @Sendable (SharingSessionEvent) -> Void = { _ in }
    ) async throws -> (server: WebServer, port: UInt16) {
        try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                guard capability == socketTestAccessCapability,
                      Self.resolveMainAliasTarget(target) != nil else { return nil }
                return AuthorizedShareSession(id: Self.mainAliasShareID, sessionHub: sessionHub)
            },
            sharingEventSink: sharingEventSink
        )
    }

    private static func resolveMainAliasTarget(_ target: ShareTarget) -> ShareTarget? {
        switch target {
        case .main:
            .id(mainAliasShareID)
        case .id(let id) where id == mainAliasShareID:
            .id(id)
        default:
            nil
        }
    }

    private func startMainAndSecondarySignalServer(
        mainHub: TestSignalSessionHub,
        secondaryHub: TestSignalSessionHub,
        sharingEventSink: @escaping @Sendable (SharingSessionEvent) -> Void
    ) async throws -> (server: WebServer, port: UInt16) {
        try await startServerOnRandomPort(
            authorizationResolver: { target, capability in
                guard capability == socketTestAccessCapability else { return nil }
                switch target {
                case .main, .id(Self.mainAliasShareID):
                    return AuthorizedShareSession(id: Self.mainAliasShareID, sessionHub: mainHub)
                case .id(7):
                    return AuthorizedShareSession(id: 7, sessionHub: secondaryHub)
                default:
                    return nil
                }
            },
            sharingEventSink: sharingEventSink
        )
    }

    private func openWebSocket(path: String, port: UInt16) async throws -> Int32 {
        let deadline = ContinuousClock.now + .seconds(8)
        let fd = try await connectLoopbackSocket(port: port, deadline: deadline)
        do {
            try await sendAll(fd, data: websocketUpgradeRequest(path: path, port: port), deadline: deadline)
            let header = try await readUntilHeaderTerminator(from: fd, deadline: deadline)
            try #require(String(decoding: header, as: UTF8.self).hasPrefix("HTTP/1.1 101 Switching Protocols"))
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func waitForSocketClose(_ socketFD: Int32) async throws -> Bool {
        try await waitForCloseOrEOF(from: socketFD, deadlineSeconds: 5)
    }
}

@MainActor
private final class MutableShareIDBox {
    var value: UInt32

    init(_ value: UInt32) {
        self.value = value
    }

    func setValue(_ newValue: UInt32) {
        value = newValue
    }
}

private extension String {
    static func orThrowUTF8(_ data: Data) throws -> String {
        guard let value = String(data: data, encoding: .utf8) else {
            throw SocketIntegrationError.receiveFailed
        }
        return value
    }
}

private func makeIncompleteMaskedFrameChunk(
    announcedPayloadLength: UInt64,
    partialPayloadBytes: Int
) -> Data {
    var data = Data()
    data.append(0x81)
    data.append(0xFF)
    var payloadLength = announcedPayloadLength.bigEndian
    withUnsafeBytes(of: &payloadLength) { data.append(contentsOf: $0) }
    data.append(contentsOf: [0x11, 0x22, 0x33, 0x44])
    data.append(Data(repeating: 0x00, count: max(0, partialPayloadBytes)))
    return data
}

private func makeMaskedCloseFrame(code: UInt16 = 1000) -> Data {
    var payloadCode = code.bigEndian
    let payload = withUnsafeBytes(of: &payloadCode) { Data($0) }
    let mask: [UInt8] = [0x01, 0x23, 0x45, 0x67]
    var frame = Data([0x88, 0x80 | UInt8(payload.count)])
    frame.append(contentsOf: mask)
    for (index, byte) in payload.enumerated() {
        frame.append(byte ^ mask[index % 4])
    }
    return frame
}

private extension Data {
    func containsUTF8(_ value: String) -> Bool {
        range(of: Data(value.utf8)) != nil
    }
}
