import Foundation

@MainActor
extension DisplayRuntime {
    /// An enhancement can replace the capture source while the connected panel owns the same leases.
    /// Neither an in-place mode switch nor saving a reconnect preference replaces a source.
    func beginEnhancementSessions(
        _ change: DisplayRuntimeChange, id: DisplayRuntimeTransactionID, isReverting: Bool
    ) async -> DisplayRuntimeConsumerTransitionBatch? {
        let connection: UUID
        switch change {
        case .mode, .remember: return nil
        case .enhance(let target, _, _), .disableEnhancement(let target), .reconnect(let target):
            connection = target
        }
        let identity = DisplaySurfaceIdentity.physicalConnection(connection)
        let snapshot = makeSnapshot()
        guard let displayID = snapshot.surfaces.captureSource(for: identity) else { return nil }
        let affected = DisplayRuntimeAffectedSurface(
            identity: identity, configID: nil, preDisplayID: displayID, serialNumber: nil, reason: .externalConnection
        )
        let leases = currentUnreleasedLeases(for: identity)
        if !isReverting {
            let pause = DisplayRuntimeSessionPauseIntent(
                surfaceIdentity: identity, displayID: displayID,
                pauseSharing: leases.contains { $0.kind == .lanWebView },
                pausePreview: leases.contains { $0.kind == .preview }
            )
            updateTrace(id) { $0.replacing(affectedSurfaces: [affected], pauseIntents: leases.isEmpty ? [] : [pause]) }
        }
        if !leases.isEmpty { await appendPhase(.quiescingSessions, transactionID: id) }
        return await beginConsumerTransition(affectedSurfaces: [affected])
    }

    func completeEnhancementSessions(
        _ batch: DisplayRuntimeConsumerTransitionBatch?, id: DisplayRuntimeTransactionID
    ) async -> [String] {
        guard let batch else { return [] }
        if !batch.transitions.isEmpty { await appendPhase(.restoringSessions, transactionID: id) }
        let results = await completeConsumerTransition(batch, snapshot: makeSnapshot(), topologyResult: nil)
        updateTrace(id) { $0.replacing(restoreResults: $0.restoreResults + results) }
        return results.compactMap {
            $0.status == .failed || $0.status == .invalidated ? $0.kind.rawValue : nil
        }
    }
}
