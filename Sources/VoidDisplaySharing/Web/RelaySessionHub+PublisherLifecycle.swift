import CoreVideo
import Foundation
import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
import Synchronization

extension RelaySessionHub {
    nonisolated func ensurePublisher(roomID: String) {
        let shouldStart = state.withLock { state -> Bool in
            if state.clients.isEmpty || state.publisher != nil || state.publisherTask != nil {
                return false
            }
            let profile = state.streamingProfile
            state.publisherGeneration &+= 1
            let generation = state.publisherGeneration
            let task = Task { [weak self, relayClientProvider, publisherFactory] in
                do {
                    let relayClient = try await relayClientProvider()
                    guard let publisher = publisherFactory(roomID, relayClient, profile) else {
                        throw RelaySessionHubError.publisherUnavailable
                    }
                    do {
                        try await publisher.start()
                    } catch {
                        publisher.close()
                        throw error
                    }
                    guard let self else {
                        publisher.close()
                        return
                    }
                    self.storeStartedPublisher(publisher, roomID: roomID, generation: generation)
                } catch {
                    self?.handlePublisherStartupFailure(error, generation: generation)
                }
            }
            state.publisherTask = task
            return true
        }
        if shouldStart {
            AppLog.web.info("Starting relay publisher for room \(roomID, privacy: .private(mask: .hash)).")
        }
    }

    private nonisolated func storeStartedPublisher(
        _ publisher: any RelayPublisherSessioning,
        roomID: String,
        generation: UInt64
    ) {
        let decision = state.withLock {
            state -> (shouldClose: Bool, profile: WebRTCStreamingProfile?, activeCodecs: Set<WebRTCVideoCodec>) in
            guard state.publisherGeneration == generation else {
                return (true, nil, [])
            }
            state.publisherTask = nil
            guard !state.clients.isEmpty, state.roomID == roomID else {
                state.finishPublisherStartupWaiters(.failed)
                return (true, nil, [])
            }
            let profile = state.streamingProfile
            let activeCodecs = Self.activeCodecs(from: state.clients)
            state.publisher = publisher
            state.finishPublisherStartupWaiters(.ready)
            return (false, profile, activeCodecs)
        }
        if decision.shouldClose {
            publisher.close()
            return
        }
        if let profile = decision.profile {
            publisher.updateEncodingProfile(profile)
            publisher.updateActiveCodecs(decision.activeCodecs)
        }
        AppLog.web.info("Relay publisher started for room \(roomID, privacy: .private(mask: .hash)).")
    }

    private nonisolated func handlePublisherStartupFailure(_ error: any Error, generation: UInt64) {
        let keys = state.withLock { state -> [ObjectIdentifier] in
            guard state.publisherGeneration == generation else {
                return []
            }
            state.publisherTask = nil
            state.finishPublisherStartupWaiters(.failed)
            return Array(state.clients.keys)
        }
        guard !keys.isEmpty else { return }
        AppLog.web.error("Relay publisher startup failed: \(String(describing: error), privacy: .public)")
        for key in keys {
            send(message: SignalingOutboundMessage(type: .error, reason: "relay_publisher_unavailable"), to: key)
            removeClient(for: key, cancelConnection: true)
        }
    }

    nonisolated func waitForPublisherStartup(roomID: String) async -> PublisherStartupWaitResult {
        await waitForPublisherStartup(roomID: roomID, clock: publisherStartupClock)
    }

    private nonisolated func waitForPublisherStartup<C: Clock>(
        roomID: String,
        clock: C
    ) async -> PublisherStartupWaitResult where C.Duration == Duration {
        let deadline = clock.now.advanced(by: publisherStartupWaitTimeout)
        guard !Task.isCancelled else { return .failed }
        let id = UUID()
        let (stream, continuation) = AsyncStream<PublisherStartupWaitResult>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let (immediateResult, generation) = state.withLock { state -> (PublisherStartupWaitResult?, UInt64) in
            let generation = state.publisherGeneration
            guard state.roomID == roomID else { return (.failed, generation) }
            if state.publisher != nil { return (.ready, generation) }
            guard state.publisherTask != nil else { return (.failed, generation) }
            state.publisherStartupWaiters[id] = continuation
            return (nil, generation)
        }
        if let immediateResult { return immediateResult }

        let timeout = Task {
            do {
                try await clock.sleep(until: deadline, tolerance: nil)
                continuation.yield(.timedOut)
            } catch {
                // Completion cancels the deadline task.
            }
        }
        defer {
            timeout.cancel()
            _ = state.withLock { $0.publisherStartupWaiters.removeValue(forKey: id) }
            continuation.finish()
        }
        var iterator = stream.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else { return .failed }
        if case .ready = result {
            return state.withLock {
                $0.publisherGeneration == generation && $0.roomID == roomID && $0.publisher != nil ? .ready : .failed
            }
        }
        return result
    }

    nonisolated func isCurrentViewer(
        key: ObjectIdentifier,
        roomID: String,
        clientID: String,
        sessionEpoch: UInt64
    ) -> Bool {
        state.withLock { state -> Bool in
            guard let client = state.clients[key] else { return false }
            return client.clientID == clientID
                && client.sessionEpoch == sessionEpoch
                && Self.roomID(for: client.target) == roomID
        }
    }

    nonisolated func stopPublisherIfIdle(force: Bool) {
        let publisher = state.withLock { state -> (any RelayPublisherSessioning)? in
            guard force || state.clients.isEmpty else { return nil }
            state.publisherGeneration &+= 1
            let publisher = state.publisher
            state.publisher = nil
            state.publisherTask?.cancel()
            state.publisherTask = nil
            state.finishPublisherStartupWaiters(.failed)
            return publisher
        }
        publisher?.close()
    }
}

extension RelaySessionHub.State {
    nonisolated mutating func finishPublisherStartupWaiters(_ result: RelaySessionHub.PublisherStartupWaitResult) {
        for waiter in publisherStartupWaiters.values {
            waiter.yield(result)
            waiter.finish()
        }
        publisherStartupWaiters.removeAll()
    }
}
