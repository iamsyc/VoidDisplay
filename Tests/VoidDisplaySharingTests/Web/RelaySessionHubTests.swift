@testable import VoidDisplayFoundation
@testable import VoidDisplaySharing
@testable import VoidDisplayTestingSupport
import CoreVideo
import Foundation
import Synchronization
import Testing

private final class RelayTestSocketConnection: SignalSocketConnection, Sendable {
    private struct State {
        var sentFrames: [Data] = []
        var cancelCallCount = 0
    }

    private let state = Mutex(State())

    nonisolated func sendSocketFrame(_ content: Data, completion: @escaping @Sendable (Error?) -> Void) {
        state.withLock { $0.sentFrames.append(content) }
        completion(nil)
    }

    nonisolated func cancelSocket() {
        state.withLock { $0.cancelCallCount += 1 }
    }

    var cancelCallCount: Int {
        state.withLock { $0.cancelCallCount }
    }

    func decodedTextPayloads() -> [String] {
        state.withLock { $0.sentFrames }.compactMap { frame in
            let decoder = WebSocketFrameDecoder(
                maxFramePayloadBytes: Int.max,
                maxContinuationPayloadBytes: Int.max
            )
            let output = decoder.ingest(frame)
            guard let first = output.frames.first,
                  case .text(let text) = first else {
                return nil
            }
            return text
        }
    }
}

private final class FakeRelayClient: RelayHTTPClienting, Sendable {
    private struct State {
        var publisherOffers: [(roomID: String, sdp: String)] = []
        var viewerOffers: [(roomID: String, clientID: String, sdp: String)] = []
        var publisherCandidates: [(roomID: String, publisherID: String, candidate: String)] = []
        var viewerCandidates: [(roomID: String, clientID: String, candidate: String)] = []
        var removedViewers: [(roomID: String, clientID: String)] = []
        var stoppedPublishers: [(roomID: String, publisherID: String)] = []
    }

    private let state = Mutex(State())
    private let onViewerOffer: (@Sendable (String) async throws -> Void)?
    private let onViewerCandidate: (@Sendable () async throws -> Void)?

    init(
        onViewerOffer: (@Sendable (String) async throws -> Void)? = nil,
        onViewerCandidate: (@Sendable () async throws -> Void)? = nil
    ) {
        self.onViewerOffer = onViewerOffer
        self.onViewerCandidate = onViewerCandidate
    }

    nonisolated func publisherOffer(roomID: String, sdp: String) async throws -> RelayPublisherOfferResponse {
        state.withLock { $0.publisherOffers.append((roomID, sdp)) }
        return RelayPublisherOfferResponse(sdp: "relay-publisher-answer", publisherID: "publisher-1")
    }

    nonisolated func publisherCandidate(
        roomID: String,
        publisherID: String,
        candidate: String,
        sdpMid _: String?,
        sdpMLineIndex _: Int32
    ) async throws {
        state.withLock { $0.publisherCandidates.append((roomID, publisherID, candidate)) }
    }

    nonisolated func viewerOffer(roomID: String, clientID: String, sdp: String) async throws -> RelayViewerOfferResponse {
        state.withLock { $0.viewerOffers.append((roomID, clientID, sdp)) }
        try await onViewerOffer?(clientID)
        return RelayViewerOfferResponse(sdp: "relay-viewer-answer-\(clientID)", codec: .h265)
    }

    nonisolated func viewerCandidate(
        roomID: String,
        clientID: String,
        candidate: String,
        sdpMid _: String?,
        sdpMLineIndex _: Int32
    ) async throws {
        state.withLock { $0.viewerCandidates.append((roomID, clientID, candidate)) }
        try await onViewerCandidate?()
    }

    nonisolated func removeViewer(roomID: String, clientID: String) async {
        state.withLock { $0.removedViewers.append((roomID, clientID)) }
    }

    nonisolated func stopPublisher(roomID: String, publisherID: String) async {
        state.withLock { $0.stoppedPublishers.append((roomID, publisherID)) }
    }

    func viewerOffers() -> [(roomID: String, clientID: String, sdp: String)] {
        state.withLock { $0.viewerOffers }
    }

    func viewerCandidates() -> [(roomID: String, clientID: String, candidate: String)] {
        state.withLock { $0.viewerCandidates }
    }

    func removedViewers() -> [(roomID: String, clientID: String)] {
        state.withLock { $0.removedViewers }
    }

    func stoppedPublishers() -> [(roomID: String, publisherID: String)] {
        state.withLock { $0.stoppedPublishers }
    }
}

private final class FakePublisherSession: RelayPublisherSessioning, Sendable {
    private struct State {
        var frames: [UInt64] = []
        var startCallCount = 0
        var closeCallCount = 0
        var profiles: [WebRTCStreamingProfile] = []
        var activeCodecs: [Set<WebRTCVideoCodec>] = []
    }

    private let state = Mutex(State())
    private let onStart: (@Sendable () async throws -> Void)?
    private let onUpdate: (@Sendable (WebRTCStreamingProfile) -> Void)?

    init(
        onStart: (@Sendable () async throws -> Void)? = nil,
        onUpdate: (@Sendable (WebRTCStreamingProfile) -> Void)? = nil
    ) {
        self.onStart = onStart
        self.onUpdate = onUpdate
    }

    nonisolated func start() async throws {
        try await onStart?()
        state.withLock { $0.startCallCount += 1 }
    }

    nonisolated func updateEncodingProfile(_ profile: WebRTCStreamingProfile) {
        onUpdate?(profile)
        state.withLock { $0.profiles.append(profile) }
    }

    nonisolated func updateActiveCodecs(_ activeCodecs: Set<WebRTCVideoCodec>) {
        state.withLock { $0.activeCodecs.append(activeCodecs) }
    }

    nonisolated func submitFrame(pixelBuffer _: CVPixelBuffer, ptsUs: UInt64) {
        state.withLock { $0.frames.append(ptsUs) }
    }

    var frameTimes: [UInt64] { state.withLock { $0.frames } }

    nonisolated func close() {
        state.withLock { $0.closeCallCount += 1 }
    }

    func startCallCount() -> Int {
        state.withLock { $0.startCallCount }
    }

    func closeCallCount() -> Int {
        state.withLock { $0.closeCallCount }
    }

    func profiles() -> [WebRTCStreamingProfile] {
        state.withLock { $0.profiles }
    }

    func activeCodecs() -> [Set<WebRTCVideoCodec>] {
        state.withLock { $0.activeCodecs }
    }
}

private final class PublisherFactoryRecorder: Sendable {
    private let state = Mutex([(roomID: String, profile: WebRTCStreamingProfile, publisher: FakePublisherSession)]())

    func make(
        roomID: String,
        relayClient _: any RelayHTTPClienting,
        profile: WebRTCStreamingProfile
    ) -> (any RelayPublisherSessioning)? {
        let publisher = FakePublisherSession()
        state.withLock { $0.append((roomID, profile, publisher)) }
        return publisher
    }

    func records() -> [(roomID: String, profile: WebRTCStreamingProfile, publisher: FakePublisherSession)] {
        state.withLock { $0 }
    }
}

private final class RelayHubBox: Sendable {
    private let state = Mutex<RelaySessionHub?>(nil)

    func set(_ hub: RelaySessionHub) {
        state.withLock { $0 = hub }
    }

    func activeClientCount() -> Int {
        state.withLock { $0 }?.activeClientCount ?? -1
    }

    func updatePerformanceMode(_ mode: CapturePerformanceMode) {
        state.withLock { $0 }?.updatePerformanceMode(mode)
    }

    func updateSourceVideoSpec(_ spec: SourceVideoSpec) {
        state.withLock { $0 }?.updateSourceVideoSpec(spec)
    }
}

private enum RelaySessionHubTestError: Error {
    case publisherStartFailed
}

struct RelaySessionHubTests {
    @MainActor @Test func firstViewerStartsDemandAndLastViewerClearsDemand() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let demandEvents = Mutex<[Bool]>([])
        let hub = RelaySessionHub(
            onDemandChanged: { value in demandEvents.withLock { $0.append(value) } },
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let first = RelayTestSocketConnection()
        let second = RelayTestSocketConnection()

        #expect(isRelayAccepted(hub.addClient(first, target: .id(2), makeClientID: { "first" }, eventSink: { _ in })))
        #expect(isRelayAccepted(hub.addClient(second, target: .id(2), makeClientID: { "second" }, eventSink: { _ in })))
        hub.removeClient(first)
        hub.removeClient(second)

        #expect(demandEvents.withLock { $0 } == [true, false])
        #expect(await waitUntil { factory.records().first?.publisher.closeCallCount() == 1 })
    }

    @MainActor @Test(arguments: [false, true]) func viewerSignalIsForwardedToRelayAndAnswerReturnsToBrowser(isHDR: Bool) async throws {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        hub.updateSourceVideoSpec(SourceVideoSpec(width: 1920, height: 1080, framesPerSecond: 60, isHDR: isHDR))
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        let ready = try #require(socket.decodedTextPayloads().first(where: { $0.contains(#""type":"ready""#) }))
        #expect(ready.contains("\"isHDR\":\(isHDR)"))
        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)

        #expect(await waitUntil { client.viewerOffers().count == 1 })
        #expect(client.viewerOffers().first?.roomID == "2")
        #expect(client.viewerOffers().first?.clientID == "viewer-1")
        #expect(client.viewerOffers().first?.sdp == "viewer-offer")
        #expect(await waitUntil {
            socket.decodedTextPayloads().contains(where: { $0.contains(#""type":"answer""#) })
        })
        let answer = try #require(socket.decodedTextPayloads().first(where: { $0.contains(#""type":"answer""#) }))
        #expect(answer.contains(#""sdp":"relay-viewer-answer-viewer-1""#))
        #expect(answer.contains(#""sourceVideoSpec""#))
        #expect(answer.contains(#""width":1920"#))
        #expect(answer.contains(#""height":1080"#))
        #expect(answer.contains(#""framesPerSecond":60"#))
        #expect(answer.contains("\"isHDR\":\(isHDR)"))
        #expect(await waitUntil { factory.records().first?.publisher.activeCodecs().contains(Set([.h265])) == true })
    }

    @MainActor @Test func viewerOfferWaitsForPublisherStartupBeforeForwardingToRelay() async throws {
        let clock = ManualTestClock()
        let startGate = TestEventGate("publisher startup")
        defer { startGate.cancel() }
        let publisher = FakePublisherSession(onStart: {
            try await startGate.pauseIgnoringCancellation()
        })
        let client = FakeRelayClient()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: { _, _, _ in publisher },
            publisherStartupClock: clock
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))
        try await startGate.waitForEntry()

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)
        #expect(await waitUntil { clock.pendingSleepCount == 1 })
        #expect(client.viewerOffers().isEmpty)

        try #require(startGate.release())
        #expect(await waitUntil { hub.state.withLock { $0.publisher != nil } })

        #expect(await waitUntil { client.viewerOffers().count == 1 })
        #expect(client.viewerOffers().first?.sdp == "viewer-offer")
        #expect(await waitUntil { socket.decodedTextPayloads().contains(where: { $0.contains(#""type":"answer""#) }) })
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func cancellingOnePublisherWaiterDoesNotCancelTheSharedStartup() async throws {
        let clock = ManualTestClock()
        let startGate = TestEventGate("publisher startup")
        defer { startGate.cancel() }
        let publisher = FakePublisherSession(onStart: { try await startGate.pauseIgnoringCancellation() })
        let client = FakeRelayClient()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: { _, _, _ in publisher },
            publisherStartupClock: clock
        )
        let socket = RelayTestSocketConnection()
        try #require(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer" }, eventSink: { _ in })))

        try await startGate.waitForEntry()
        var cancelledReturned = false
        var remainingReturned = false
        let cancelled = Task {
            defer { cancelledReturned = true }
            return await hub.waitForPublisherStartup(roomID: "2")
        }
        let remaining = Task {
            defer { remainingReturned = true }
            return await hub.waitForPublisherStartup(roomID: "2")
        }
        defer {
            cancelled.cancel()
            remaining.cancel()
            hub.removeClient(socket)
        }
        try #require(await waitUntil { hub.state.withLock { $0.publisherStartupWaiters.count == 2 } })
        cancelled.cancel()
        try #require(await waitUntil { cancelledReturned }, "Cancelled publisher waiter did not return")
        guard case .failed = await cancelled.value else {
            Issue.record("Cancelled waiter did not return failure.")
            return
        }
        #expect(hub.state.withLock { $0.publisherStartupWaiters.count == 1 })
        #expect(!remainingReturned)

        try #require(startGate.release())
        try #require(await waitUntil { remainingReturned }, "Shared publisher did not resume the remaining waiter")
        guard case .ready = await remaining.value else {
            Issue.record("Another waiter did not receive the shared publisher's ready signal.")
            return
        }
        #expect(hub.state.withLock { $0.publisherStartupWaiters.isEmpty })
        #expect(await waitUntil { clock.pendingSleepCount == 0 })
    }

    @MainActor @Test func viewerOfferTimesOutWhenPublisherStartupDoesNotComplete() async throws {
        let clock = ManualTestClock()
        let startGate = TestEventGate("publisher startup")
        defer { startGate.cancel() }
        let publisher = FakePublisherSession(onStart: {
            try await startGate.pauseIgnoringCancellation()
        })
        let client = FakeRelayClient()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: { _, _, _ in publisher },
            publisherStartupWaitTimeout: .milliseconds(30),
            publisherStartupClock: clock
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))
        try await startGate.waitForEntry()

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)

        #expect(await waitUntil { clock.pendingSleepCount == 1 })
        clock.advance(by: .milliseconds(30))
        #expect(await waitUntil { socket.decodedTextPayloads().contains(where: { $0.contains(#""type":"codec_pending""#) }) })
        #expect(socket.decodedTextPayloads().contains(where: { $0.contains(#""reason":"publisher_codec_pending""#) }))
        #expect(client.viewerOffers().isEmpty)
        #expect(socket.cancelCallCount == 0)

        try #require(startGate.release())
        hub.removeClient(socket)
    }

    @MainActor @Test func staleViewerOfferCleansRelayViewerAndDoesNotSendAnswer() async throws {
        let offerGate = TestEventGate("viewer offer")
        defer { offerGate.cancel() }
        let client = FakeRelayClient(onViewerOffer: { id in
            if id == "viewer-1" { try await offerGate.pauseIgnoringCancellation() }
        })
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)
        try await offerGate.waitForEntry()
        #expect(client.viewerOffers().count == 1)
        hub.removeClient(socket)
        try #require(await waitUntil { client.removedViewers().count == 1 })

        let replacement = RelayTestSocketConnection()
        try #require(isRelayAccepted(hub.addClient(
            replacement, target: .id(2), makeClientID: { "viewer-2" }, eventSink: { _ in }
        )))
        defer { hub.removeClient(replacement) }
        hub.receiveSignalText(#"{"type":"offer","sdp":"replacement-offer"}"#, from: replacement)
        try #require(await waitUntil {
            replacement.decodedTextPayloads().contains { $0.contains("relay-viewer-answer-viewer-2") }
        })
        try #require(offerGate.release())

        try #require(await waitUntil { client.removedViewers().count == 2 })
        #expect(client.removedViewers().allSatisfy { $0.roomID == "2" && $0.clientID == "viewer-1" })
        #expect(!socket.decodedTextPayloads().contains { $0.contains(#""type":"answer""#) })
        #expect(replacement.cancelCallCount == 0)
        #expect(hub.activeClientCount == 1)
        let publishers = factory.records()
        try #require(publishers.count == 2 && publishers.allSatisfy { $0.roomID == "2" })
        var frame: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &frame) == kCVReturnSuccess)
        hub.submitFrame(pixelBuffer: try #require(frame), ptsUs: 200)
        #expect(publishers[0].publisher.closeCallCount() == 1)
        #expect(publishers[0].publisher.frameTimes.isEmpty)
        #expect(publishers[1].publisher.closeCallCount() == 0)
        #expect(publishers[1].publisher.frameTimes == [200])
    }

    @MainActor @Test func publisherCodecPendingSendsRetryMessageAndKeepsViewerConnected() async throws {
        let client = FakeRelayClient(onViewerOffer: { _ in
            throw RelayHTTPError.httpStatus(400, "publisher_codec_pending")
        })
        let factory = PublisherFactoryRecorder()
        let demandEvents = Mutex<[Bool]>([])
        let hub = RelaySessionHub(
            onDemandChanged: { value in demandEvents.withLock { $0.append(value) } },
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)

        #expect(await waitUntil { client.viewerOffers().count == 1 })
        #expect(await waitUntil { socket.decodedTextPayloads().contains(where: { $0.contains(#""type":"codec_pending""#) }) })
        #expect(await waitUntil { factory.records().count == 1 })
        #expect(socket.cancelCallCount == 0)
        #expect(hub.activeClientCount == 1)
        #expect(factory.records().first?.publisher.closeCallCount() == 0)
        #expect(demandEvents.withLock { $0 } == [true])
        let codecPending = try #require(socket.decodedTextPayloads().first(where: { $0.contains(#""type":"codec_pending""#) }))
        #expect(codecPending.contains(#""reason":"publisher_codec_pending""#))
        #expect(socket.decodedTextPayloads().contains(where: { $0.contains(#""type":"error""#) }) == false)
    }

    @MainActor @Test func viewerCodecRelayErrorForwardsSpecificReason() async throws {
        let client = FakeRelayClient(onViewerOffer: { _ in
            throw RelayHTTPError.httpStatus(400, "unsupported_video_codec_offered")
        })
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)

        #expect(await waitUntil { client.viewerOffers().count == 1 })
        #expect(await waitUntil { socket.cancelCallCount == 1 })
        let error = try #require(socket.decodedTextPayloads().first(where: { $0.contains(#""type":"error""#) }))
        #expect(error.contains(#""reason":"unsupported_video_codec_offered""#))
    }

    @MainActor @Test func tenViewersCreateOnePublisherSession() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        for index in 0..<10 {
            let socket = RelayTestSocketConnection()
            #expect(isRelayAccepted(hub.addClient(
                socket,
                target: .id(2),
                makeClientID: { "viewer-\(index)" },
                eventSink: { _ in }
            )))
        }

        #expect(await waitUntil { factory.records().count == 1 })
        #expect(factory.records().first?.roomID == "2")
        #expect(factory.records().first?.profile == WebRTCStreamingProfile(performanceMode: .automatic))
    }

    @MainActor @Test func clientAdmissionRejectsDuplicatesAndConnectionsBeyondLimit() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        var sockets: [RelayTestSocketConnection] = []
        for index in 0..<RelaySessionHub.maxClients {
            let socket = RelayTestSocketConnection()
            sockets.append(socket)
            #expect(hub.addClient(
                socket,
                target: .id(2),
                makeClientID: { "viewer-\(index)" },
                eventSink: { _ in }
            ) == .accepted(clientID: "viewer-\(index)"))
        }

        guard let duplicate = sockets.first else {
            Issue.record("Expected at least one admitted socket.")
            return
        }
        #expect(hub.addClient(
            duplicate,
            target: .id(2),
            makeClientID: { "duplicate" },
            eventSink: { _ in }
        ) == .rejected(reason: "duplicate_signal_client"))

        let overflow = RelayTestSocketConnection()
        #expect(hub.addClient(
            overflow,
            target: .id(2),
            makeClientID: { "overflow" },
            eventSink: { _ in }
        ) == .rejected(reason: "signal_client_limit_reached"))
        #expect(hub.activeClientCount == RelaySessionHub.maxClients)

        hub.disconnectAllClients()
        #expect(await waitUntil { sockets.allSatisfy { $0.cancelCallCount == 1 } })
    }

    @MainActor @Test func oversizedOfferIsRejectedBeforeRelayAllocation() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))
        let oversizedSDP = String(repeating: "s", count: RelaySessionHub.maxOfferSDPBytes + 1)

        hub.receiveSignalText(
            #"{"type":"offer","sdp":"\#(oversizedSDP)"}"#,
            from: socket
        )

        #expect(await waitUntil { socket.cancelCallCount == 1 })
        #expect(client.viewerOffers().isEmpty)
        #expect(socket.decodedTextPayloads().contains { payload in
            payload.contains(#""reason":"offer_size_limit_exceeded""#)
        })
    }

    @MainActor @Test func codecPendingRetryBudgetRejectsFourthOffer() async {
        let client = FakeRelayClient(onViewerOffer: { _ in
            throw RelayHTTPError.httpStatus(400, "publisher_codec_pending")
        })
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        for index in 1...RelaySessionHub.maxOffersPerClient {
            hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer-\#(index)"}"#, from: socket)
            #expect(await waitUntil { client.viewerOffers().count == index })
            #expect(await waitUntil {
                socket.decodedTextPayloads().filter { $0.contains(#""type":"codec_pending""#) }.count == index
            })
        }

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer-overflow"}"#, from: socket)

        #expect(await waitUntil { socket.cancelCallCount == 1 })
        #expect(client.viewerOffers().count == RelaySessionHub.maxOffersPerClient)
        #expect(socket.decodedTextPayloads().contains { payload in
            payload.contains(#""reason":"offer_limit_exceeded""#)
        })
    }

    @MainActor @Test func performanceModeChangeUpdatesOnlyPublisherProfile() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))
        #expect(await waitUntil { factory.records().count == 1 })

        hub.updatePerformanceMode(.powerEfficient)

        let publisher = factory.records().first?.publisher
        #expect(await waitUntil {
            publisher?.profiles().contains(WebRTCStreamingProfile(performanceMode: .powerEfficient)) == true
        })
        #expect(factory.records().count == 1)
    }

    @MainActor @Test func sourceSpecChangeUpdatesPublisherProfile() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))
        #expect(await waitUntil { factory.records().count == 1 })

        let sourceSpec = SourceVideoSpec(width: 2_560, height: 1_440, framesPerSecond: 120)
        hub.updateSourceVideoSpec(sourceSpec)

        let expectedProfile = WebRTCStreamingProfile(
            performanceMode: .automatic,
            sourceVideoSpec: sourceSpec
        )
        let publisher = factory.records().first?.publisher
        #expect(await waitUntil { publisher?.profiles().contains(expectedProfile) == true })
    }

    @MainActor @Test func publisherStartupRefreshesProfileOutsideStateLock() async {
        let client = FakeRelayClient()
        let hubBox = RelayHubBox()
        let publisher = FakePublisherSession(
            onStart: {
                hubBox.updatePerformanceMode(.powerEfficient)
            },
            onUpdate: { _ in
                _ = hubBox.activeClientCount()
            }
        )
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: { _, _, _ in publisher }
        )
        hubBox.set(hub)
        let socket = RelayTestSocketConnection()

        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        let powerEfficientProfile = WebRTCStreamingProfile(performanceMode: .powerEfficient)
        #expect(await waitUntil { publisher.profiles().contains(powerEfficientProfile) })
        #expect(publisher.startCallCount() == 1)
    }

    @MainActor @Test func stalePublisherStartupFailureDoesNotRemoveNewViewer() async throws {
        let client = FakeRelayClient()
        let firstStartGate = TestEventGate("initial publisher failure")
        defer { firstStartGate.cancel() }
        let firstPublisher = FakePublisherSession(onStart: {
            try await firstStartGate.pauseIgnoringCancellation()
            throw RelaySessionHubTestError.publisherStartFailed
        })
        let secondPublisher = FakePublisherSession()
        let factoryCalls = Mutex(0)
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: { _, _, _ in
                factoryCalls.withLock { calls -> any RelayPublisherSessioning in
                    calls += 1
                    return calls == 1 ? firstPublisher : secondPublisher
                }
            }
        )
        let staleSocket = RelayTestSocketConnection()
        let currentSocket = RelayTestSocketConnection()

        #expect(isRelayAccepted(hub.addClient(
            staleSocket,
            target: .id(2),
            makeClientID: { "stale-viewer" },
            eventSink: { _ in }
        )))
        try await firstStartGate.waitForEntry()
        hub.removeClient(staleSocket)
        #expect(isRelayAccepted(hub.addClient(
            currentSocket,
            target: .id(2),
            makeClientID: { "current-viewer" },
            eventSink: { _ in }
        )))
        #expect(await waitUntil { secondPublisher.startCallCount() == 1 })

        try #require(firstStartGate.release())

        #expect(await waitUntil { firstPublisher.closeCallCount() == 1 })
        #expect(await waitUntil { hub.activeClientCount == 1 })
        #expect(currentSocket.cancelCallCount == 0)
        #expect(staleSocket.cancelCallCount == 0)
    }

    @MainActor @Test func viewerIceCandidateIsForwardedToRelay() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)
        #expect(await waitUntil { socket.decodedTextPayloads().contains { $0.contains(#""type":"answer""#) } })

        hub.receiveSignalText(#"{"type":"ice_candidate","candidate":"candidate:1","sdpMid":"0","sdpMLineIndex":0}"#, from: socket)

        #expect(await waitUntil { client.viewerCandidates().count == 1 })
        #expect(client.viewerCandidates().first?.roomID == "2")
        #expect(client.viewerCandidates().first?.clientID == "viewer-1")
        #expect(client.viewerCandidates().first?.candidate == "candidate:1")
    }

    @MainActor @Test func staleViewerCandidateCleansRelayViewer() async throws {
        let candidateGate = TestEventGate("ICE candidate")
        defer { candidateGate.cancel() }
        let client = FakeRelayClient(onViewerCandidate: {
            try await candidateGate.pauseIgnoringCancellation()
        })
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)
        #expect(await waitUntil { socket.decodedTextPayloads().contains { $0.contains(#""type":"answer""#) } })

        hub.receiveSignalText(#"{"type":"ice_candidate","candidate":"candidate:1","sdpMid":"0","sdpMLineIndex":0}"#, from: socket)
        try await candidateGate.waitForEntry()
        #expect(client.viewerCandidates().count == 1)
        hub.removeClient(socket)
        try #require(candidateGate.release())

        #expect(await waitUntil { client.removedViewers().count >= 2 })
    }

    @MainActor @Test func preOfferCandidateIsBoundedAndDrainedAfterOfferEstablishes() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        hub.receiveSignalText(#"{"type":"ice_candidate","candidate":"candidate:queued","sdpMid":"0","sdpMLineIndex":0}"#, from: socket)
        #expect(hub.state.withLock { state in
            let viewer = state.clients[ObjectIdentifier(socket)]
            return viewer?.pendingViewerCandidates.count == 1 && viewer?.candidateDrainTask == nil
        })
        #expect(client.viewerCandidates().isEmpty)

        hub.receiveSignalText(#"{"type":"offer","sdp":"viewer-offer"}"#, from: socket)

        #expect(await waitUntil { client.viewerCandidates().count == 1 })
        #expect(client.viewerCandidates().first?.candidate == "candidate:queued")
    }

    @MainActor @Test func candidateCountBudgetRejectsUnboundedPreOfferQueue() async {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let hub = RelaySessionHub(
            relayClientProvider: { client },
            publisherFactory: factory.make
        )
        let socket = RelayTestSocketConnection()
        #expect(isRelayAccepted(hub.addClient(socket, target: .id(2), makeClientID: { "viewer-1" }, eventSink: { _ in })))

        for index in 0...RelaySessionHub.maxCandidatesPerClient {
            hub.receiveSignalText(
                #"{"type":"ice_candidate","candidate":"candidate:\#(index)","sdpMid":"0","sdpMLineIndex":0}"#,
                from: socket
            )
        }

        #expect(await waitUntil { socket.cancelCallCount == 1 })
        #expect(client.viewerCandidates().isEmpty)
        #expect(socket.decodedTextPayloads().contains { payload in
            payload.contains(#""reason":"candidate_budget_exceeded""#)
        })
    }

    @MainActor @Test func candidateValueAndIndexAreValidatedBeforeQueueing() async {
        let invalidCandidate = String(repeating: "c", count: RelaySessionHub.maxCandidateValueBytes + 1)
        let payloads = [
            #"{"type":"ice_candidate","candidate":"\#(invalidCandidate)","sdpMid":"0","sdpMLineIndex":0}"#,
            #"{"type":"ice_candidate","candidate":"candidate:1","sdpMid":"0","sdpMLineIndex":2147483648}"#
        ]

        for (index, payload) in payloads.enumerated() {
            let client = FakeRelayClient()
            let factory = PublisherFactoryRecorder()
            let hub = RelaySessionHub(
                relayClientProvider: { client },
                publisherFactory: factory.make
            )
            let socket = RelayTestSocketConnection()
            #expect(isRelayAccepted(hub.addClient(
                socket,
                target: .id(2),
                makeClientID: { "viewer-\(index)" },
                eventSink: { _ in }
            )))

            hub.receiveSignalText(payload, from: socket)

            #expect(await waitUntil { socket.cancelCallCount == 1 })
            #expect(client.viewerCandidates().isEmpty)
            #expect(socket.decodedTextPayloads().contains { message in
                message.contains(#""reason":"candidate_value_limit_exceeded""#)
            })
        }
    }

    @MainActor @Test func stabilityRepeatedClientChurnReleasesDemandAndPublishers() async throws {
        let client = FakeRelayClient()
        let factory = PublisherFactoryRecorder()
        let demandEvents = Mutex<[Bool]>([])
        let hub = RelaySessionHub(
            onDemandChanged: { value in demandEvents.withLock { $0.append(value) } },
            relayClientProvider: { client },
            publisherFactory: factory.make
        )

        for index in 0..<2 {
            let socket = RelayTestSocketConnection()
            #expect(isRelayAccepted(hub.addClient(
                socket,
                target: .id(2),
                makeClientID: { "stability-viewer-\(index)" },
                eventSink: { _ in }
            )))
            let publisher: FakePublisherSession
            do {
                defer { hub.removeClient(socket) }
                try #require(await waitUntil {
                    let records = factory.records()
                    guard records.count == index + 1 else { return false }
                    return !records[index].publisher.profiles().isEmpty
                })
                publisher = try #require(factory.records().dropFirst(index).first?.publisher)
            }

            #expect(await waitUntil {
                publisher.closeCallCount() == 1
            })
            #expect(hub.activeClientCount == 0)
        }

        let expectedDemandEvents = (0..<2).flatMap { _ in [true, false] }
        #expect(demandEvents.withLock { $0 } == expectedDemandEvents)
        #expect(hub.hasDemand == false)
        #expect(factory.records().allSatisfy { $0.publisher.closeCallCount() == 1 })
    }
}

private func isRelayAccepted(_ result: SignalSessionClientAddResult) -> Bool {
    if case .accepted = result {
        return true
    }
    return false
}
