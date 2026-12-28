import VoidDisplayTestingSupport
import Foundation
import Testing
@testable import VoidDisplaySharing

@MainActor
struct SharingSessionStateExploration {
    private typealias Event = SharingSessionEvent

    @Test func sharingSessionStateExploration() throws {
        var order = [
            event(.offerReceived, 1), event(.peerConnected, 2), event(.peerDisconnected, 2),
            event(.closed, 3), event(.peerFailed, 4), event(.peerConnected, 1, epoch: 2, target: .id(7))
        ]
        var schedules = 0
        func visit(_ index: Int) throws {
            if index == order.count {
                try replay(order)
                schedules += 1
                return
            }
            for next in index..<order.count {
                order.swapAt(index, next)
                try visit(index + 1)
                order.swapAt(index, next)
            }
        }
        // In ordinary runs the offer arrives first. Permute all remaining
        // packets, including both orders of the tie and every position of epoch 2.
        try visit(StateExploration.exhaustive ? 0 : 1)
        #expect(schedules == (StateExploration.exhaustive ? 720 : 120))
        try checkCloseHistory()
    }

    private struct Mismatch: Error, CustomStringConvertible {
        let description: String
    }

    private func replay(_ schedule: [Event]) throws {
        let state = SharingStateAggregator()
        let peer = event(.peerConnected, 0, client: "peer")
        let initial = event(.signalingConnected, 0)
        state.record(peer)
        state.record(initial)
        var observed: SharingStateSnapshot?
        var deliveries = 0
        let subscription = state.subscribe {
            deliveries += 1
            observed = $0
        }
        defer { subscription.cancel() }

        // One permanent peer, one original connection and a new epoch of the same
        // client on another display. The first delivery wins ties, even on close.
        var original = initial
        var other: Event?
        var last = initial
        var notifications = 1
        for (step, input) in schedule.enumerated() {
            state.record(input)
            if input.sessionEpoch == 2 {
                other = input
                last = input
                notifications += 1
            } else if original.phase != .closed && original.sequence < input.sequence {
                original = input
                last = input
                notifications += 1
            }
            let live = original.phase != .closed
            let second = other == nil ? 0 : 1
            let mainSignals = live ? 2 : 1
            let mainPeers = original.phase == .peerConnected ? 2 : 1
            var clients: [ShareTarget: [String: SharingClientState]] = [.main: ["peer": clientState(peer)]]
            if live { clients[.main]?["viewer"] = clientState(original) }
            if let other { clients[.id(7)] = ["viewer": clientState(other)] }
            let expected = SharingStateSnapshot(
                signalingConnections: mainSignals + second, streamingPeers: mainPeers + second,
                signalingConnectionsByTarget: second == 0 ? [.main: mainSignals] : [.main: mainSignals, .id(7): 1],
                streamingPeersByTarget: second == 0 ? [.main: mainPeers] : [.main: mainPeers, .id(7): 1],
                clientsByTarget: clients, lastUpdatedAt: last.timestamp
            )
            guard state.currentSnapshot == expected, observed == expected, deliveries == notifications,
                  state.closedClientTombstoneCountForTesting == (live ? 0 : 1) else {
                let prefix = schedule.prefix(step + 1).map { "\($0.phase)@\($0.sessionEpoch):\($0.sequence)" }
                throw Mismatch(description: "events=\(prefix) expected=\(expected) actual=\(state.currentSnapshot) " +
                    "notifications=\(deliveries)/\(notifications)")
            }
        }
    }

    private func checkCloseHistory() throws {
        let state = SharingStateAggregator()
        var callbacks = 0
        let subscription = state.subscribe { _ in callbacks += 1 }
        try #require(callbacks == 1)
        subscription.cancel()
        let limit = SharingStateAggregator.closedClientTombstoneLimit
        try #require(limit == 512)
        for epoch in 1...limit { state.record(event(.closed, 1, epoch: UInt64(epoch))) }
        let full = state.currentSnapshot
        state.record(event(.peerConnected, 2))
        try #require(state.currentSnapshot == full && state.closedClientTombstoneCountForTesting == limit)
        state.record(event(.closed, 1, epoch: UInt64(limit + 1)))
        state.record(event(.peerConnected, 2, epoch: 2))
        try #require(state.currentSnapshot.streamingPeers == 0)
        state.record(event(.peerConnected, 2))
        try #require(state.currentSnapshot.streamingPeers == 1)
        try #require(state.closedClientTombstoneCountForTesting == limit)
        state.reset()
        try #require(state.currentSnapshot == .empty && state.closedClientTombstoneCountForTesting == 0)
        state.record(event(.peerConnected, 0))
        state.record(event(.peerConnected, 0, epoch: 2, target: .id(7)))
        #expect(state.currentSnapshot.streamingPeers == 2)
        #expect(callbacks == 1)
    }

    private func event(
        _ phase: SharingPeerPhase, _ sequence: UInt64, client: String = "viewer",
        epoch: UInt64 = 1, target: ShareTarget = .main
    ) -> Event {
        Event(
            target: target, clientID: client, sessionEpoch: epoch, sequence: sequence, phase: phase,
            source: phase == .closed || phase == .signalingConnected ? .webSocket : .peerConnection,
            timestamp: Date(timeIntervalSince1970: Double(epoch * 10 + sequence))
        )
    }

    private func clientState(_ event: Event) -> SharingClientState {
        .init(target: event.target, clientID: event.clientID, phase: event.phase,
              source: event.source, lastUpdatedAt: event.timestamp)
    }
}
