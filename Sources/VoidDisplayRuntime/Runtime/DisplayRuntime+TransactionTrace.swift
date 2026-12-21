import Foundation

@MainActor
extension DisplayRuntime {
    func makeInitialTrace(
        for context: ActiveVirtualDisplayTransactionContext
    ) -> DisplayRuntimeTransactionTrace {
        makeInitialTrace(
            transactionID: context.transactionID,
            kind: context.kind,
            source: context.source,
            targetConfigID: context.configID
        )
    }

    func makeInitialTrace(
        transactionID: DisplayRuntimeTransactionID,
        kind: DisplayRuntimeTransactionKind,
        source: DisplayRuntimeTransactionSource,
        targetConfigID: UUID? = nil
    ) -> DisplayRuntimeTransactionTrace {
        DisplayRuntimeTransactionTrace(
            id: transactionID,
            kind: kind,
            source: source,
            status: .active,
            phases: [.init(phase: .queued)],
            affectedSurfaces: [],
            preSnapshotEvidence: nil,
            postSnapshotEvidence: nil,
            pauseIntents: [],
            restoreIntents: [],
            restoreResults: [],
            failure: nil,
            compensation: .notRequired,
            coalescedRequestCount: 0,
            targetConfigID: targetConfigID
        )
    }

    func appendPhase(
        _ phase: DisplayRuntimeTransactionPhase,
        transactionID: DisplayRuntimeTransactionID,
        note: String? = nil
    ) async {
        updateTrace(transactionID) { trace in
            trace.replacing(phases: trace.phases + [.init(phase: phase, note: note)])
        }
        await recordTransactionPhaseEvent(phase, transactionID: transactionID)
        await observabilityRecorder?.refreshSnapshot(reason: .displayRuntimeTransactionChanged)
    }

    func incrementCoalescedRequestCount(transactionID: DisplayRuntimeTransactionID) {
        updateTrace(transactionID) { trace in
            trace.replacing(
                phases: trace.phases + [.init(phase: .queued, note: "coalesced_duplicate_request")],
                coalescedRequestCount: trace.coalescedRequestCount + 1
            )
        }
    }

    func finalizeTransaction(
        transactionID: DisplayRuntimeTransactionID,
        kind: DisplayRuntimeTransactionKind = .virtualDisplayRebuild,
        status requestedStatus: DisplayRuntimeTransactionStatus,
        phase requestedPhase: DisplayRuntimeTransactionPhase,
        failure originalFailure: DisplayRuntimeTransactionFailure?,
        virtualDisplayCommandSucceeded: Bool,
        postSnapshot: DisplayRuntimeSnapshot? = nil,
        topologyStabilityResult: DisplayRuntimeTopologyStabilityResult? = nil,
        compensation: DisplayRuntimeCompensationResult? = nil,
        persistenceOutcome: DisplayRuntimePersistenceOutcome? = nil,
        virtualDisplayCommandOutcome: DisplayRuntimeVirtualDisplayCommandOutcome? = nil,
        runtimeTrackingClearOutcome: DisplayRuntimeVirtualDisplayRuntimeTrackingClearOutcome? = nil
    ) async -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        // A failed or cancelled operation can leave the primary or a consumer unrestored.
        // Topology uncertainty alone, without a failed restore, is not a compensation failure.
        let recoveryFailed = (requestedStatus == .failed || requestedStatus == .cancelled)
            && compensation?.status == .degraded && (compensation?.failedRestoreCount ?? 0) > 0
        let status: DisplayRuntimeTransactionStatus = recoveryFailed ? .recoveryFailed : requestedStatus
        let phase: DisplayRuntimeTransactionPhase = recoveryFailed ? .failed : requestedPhase
        let failure: DisplayRuntimeTransactionFailure? = recoveryFailed ? .init(
            phase: originalFailure?.phase ?? .restoringSessions,
            reason: originalFailure?.reason ?? compensation?.failureReason ?? "session_restore_failed",
            underlyingDomain: originalFailure?.underlyingDomain,
            underlyingCode: originalFailure?.underlyingCode,
            recoverability: .degraded
        ) : originalFailure
        let isRunning = activeTransactionTracesByID[transactionID]?.targetConfigID.flatMap { id in
            postSnapshot?.virtualDisplay.runningConfigIDs.contains(id)
        }
        let postEvidence = postSnapshot.map(DisplayRuntimeTransactionSnapshotEvidence.init(snapshot:))
        updateTrace(transactionID) { trace in
            trace.replacing(
                status: status,
                phases: trace.phases + [.init(phase: phase)],
                postSnapshotEvidence: postEvidence ?? trace.postSnapshotEvidence,
                topologyStabilityResult: topologyStabilityResult,
                failure: failure,
                compensation: compensation,
                persistenceOutcome: persistenceOutcome,
                virtualDisplayCommandOutcome: virtualDisplayCommandOutcome,
                runtimeTrackingClearOutcome: runtimeTrackingClearOutcome
            )
        }
        if let trace = activeTransactionTracesByID.removeValue(forKey: transactionID) {
            if status != .cancelled, failure?.reason != "edit_request_stale" {
                // Quiesce failures have already been accepted at the capture boundary.
                if let failure, failure.phase != .quiescingSessions {
                    recordFailure(code: failure.reason)
                }
                if let code = compensation?.failureReason, code != failure?.reason {
                    recordFailure(code: code)
                }
            }
            recentTransactionTraces.insert(trace, at: 0)
            if recentTransactionTraces.count > 20 {
                recentTransactionTraces = Array(recentTransactionTraces.prefix(20))
            }
        }
        // Recording the terminal event also refreshes diagnostics. Publish the terminal
        // trace and release its protection together, after readback and before either await.
        if activeSafetyNet?.id == transactionID.rawValue { publishSafetyNet(nil) }
        await recordTransactionPhaseEvent(phase, transactionID: transactionID)
        await observabilityRecorder?.refreshSnapshot(reason: .displayRuntimeTransactionChanged)
        return DisplayRuntimeVirtualDisplayRebuildTransactionResult(
            transactionID: transactionID,
            kind: kind,
            status: status,
            virtualDisplayCommandSucceeded: virtualDisplayCommandSucceeded,
            isRunning: isRunning
        )
    }

    func recordFailure(code: String) {
        latestFailure = DisplayRuntimeFailure(code: code, sequence: (latestFailure?.sequence ?? 0) + 1)
    }

    func setActiveTrace(_ trace: DisplayRuntimeTransactionTrace) {
        activeTransactionTracesByID[trace.id] = trace
    }

    func updateTrace(
        _ transactionID: DisplayRuntimeTransactionID,
        _ update: (DisplayRuntimeTransactionTrace) -> DisplayRuntimeTransactionTrace
    ) {
        guard let trace = activeTransactionTracesByID[transactionID] else { return }
        activeTransactionTracesByID[transactionID] = update(trace)
    }

    func transactionFailure(
        phase: DisplayRuntimeTransactionPhase,
        reason: String,
        error: Error,
        recoverability: DisplayRuntimeTransactionRecoverability
    ) -> DisplayRuntimeTransactionFailure {
        let nsError = error as NSError
        return DisplayRuntimeTransactionFailure(
            phase: phase,
            reason: reason,
            underlyingDomain: nsError.domain,
            underlyingCode: nsError.code,
            recoverability: recoverability
        )
    }

    private func recordTransactionPhaseEvent(
        _ phase: DisplayRuntimeTransactionPhase,
        transactionID: DisplayRuntimeTransactionID
    ) async {
        await observabilityRecorder?.record(
            DisplayRuntimeTransactionObservability.event(
                phase: phase,
                transactionID: transactionID
            )
        )
    }
}
