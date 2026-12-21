import Foundation

@MainActor
extension DisplayRuntime {
    @discardableResult
    package func applyDisplayChange(
        _ change: DisplayRuntimeChange,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimeChangeResult {
        let id = DisplayRuntimeTransactionID()
        let trace = makeInitialTrace(transactionID: id, kind: change.kind, source: source)
            .replacing(change: change)
        return try await enqueueUncoalescedVirtualDisplayTransaction(trace: trace) {
            self.activeChangeTarget = change.target
            defer {
                self.activeChangeTarget = nil
                self.changeInvalidated = false
            }
            await self.appendPhase(.preparing, transactionID: id)
            await self.refreshCatalogTopologyForTransaction()
            let before = self.makeSnapshot()
            self.updateTrace(id) { $0.replacing(preSnapshotEvidence: .init(snapshot: before)) }
            let outcome = await self.performChange(change, id: id, before: before)
            await self.recordChangeResult(outcome, change: change, id: id)
            return outcome
        }
    }

    private func performChange(
        _ change: DisplayRuntimeChange, id: DisplayRuntimeTransactionID, before: DisplayRuntimeSnapshot
    ) async -> DisplayRuntimeChangeResult {
        guard let virtualDisplayCommander else { return .init(status: .failed, reason: "commander_unavailable") }
        let previous: DisplayRuntimeVirtualDisplayMode?
        switch change {
        case .mode(let configID, let generation, let mode):
            guard let host = before.virtualDisplay.liveHost(configID), host.generation == generation,
                  host.activeModes.contains(mode), let current = host.currentMode else {
                return .init(status: .cancelled, reason: "stale_mode")
            }
            guard !mode.matchesReadback(current) else { return .init(status: .applied) }
            previous = current
        case .enhance, .disableEnhancement, .remember, .reconnect:
            guard before.surfaces.contains(where: {
                $0.kind == .physicalDisplay && $0.catalog?.connectionID == change.connectionID
                    && $0.catalog?.hardwareFormFactor != .virtualCanvas
            }) else { return .init(status: .cancelled, reason: "stale_connection") }
            previous = nil
        }
        let sessions = await beginEnhancementSessions(change, id: id, isReverting: false)
        let applied: DisplayRuntimeChangeResult
        if sessions?.hasQuiesceFailure == true {
            applied = .init(status: .failed, reason: "consumer_session_quiesce_failed")
        } else {
            await appendPhase(.executingVirtualDisplayCommand, transactionID: id)
            if isTerminating || changeInvalidated {
                applied = .init(status: .cancelled)
            } else {
                applied = await virtualDisplayCommander.applyDisplayChange(change, transactionID: id.rawValue)
            }
        }
        await refreshAfterChange()
        let unrestored = await completeEnhancementSessions(sessions, id: id)
        guard applied.status == .applied, change.requiresTrial else {
            return applied.includingSessionFailures(unrestored)
        }
        let verified = modeMatches(change) && !changeInvalidated && unrestored.isEmpty
        var keep = false
        if verified {
            keep = await awaitTrial(transactionID: id, target: change.target, kind: change.kind)
        } else {
            await appendPhase(.reverting, transactionID: id)
        }
        keep = keep && !isTerminating && !changeInvalidated && modeMatches(change)
        let rollback = keep ? nil : await beginEnhancementSessions(change, id: id, isReverting: true)
        let result = await virtualDisplayCommander.finishDisplayChange(transactionID: id.rawValue, keep: keep)
        await refreshAfterChange()
        let failedSessions = await completeEnhancementSessions(rollback, id: id)
        if !failedSessions.isEmpty { return result.includingSessionFailures(failedSessions) }
        if result.status == .restored {
            guard modeMatches(change, previous: previous) else {
                return .init(status: .recoveryFailed, reason: "restore_readback_mismatch", unrestored: ["mode"])
            }
            if !verified && !changeInvalidated {
                return .init(status: .failed, reason: unrestored.isEmpty ? "mode_readback_mismatch" : "session_restore_failed")
            }
        } else if result.status == .applied && (!keep || !modeMatches(change)) {
            return .init(status: .recoveryFailed, reason: "change_readback_mismatch", unrestored: ["display"])
        }
        return result
    }

    private func refreshAfterChange() async {
        let outcome = await refreshCatalogTopologyForTransaction()
        await handleRefreshOutcomeForConvergence(outcome)
    }

    private func modeMatches(
        _ change: DisplayRuntimeChange, previous: DisplayRuntimeVirtualDisplayMode? = nil
    ) -> Bool {
        guard case .mode(let configID, let generation, let mode) = change else { return true }
        let active = currentVirtualDisplaySnapshot().liveHost(configID)
        return active?.generation == generation && (previous ?? mode).matchesReadback(active?.currentMode)
    }

    private func recordChangeResult(
        _ outcome: DisplayRuntimeChangeResult, change: DisplayRuntimeChange, id: DisplayRuntimeTransactionID
    ) async {
        updateTrace(id) { $0.replacing(changeResult: outcome) }
        let failed = outcome.status == .failed || outcome.status == .recoveryFailed
        let sessions = activeTransactionTracesByID[id]?.restoreResults ?? []
        let compensation = DisplayRuntimeCompensationResult(
            status: outcome.status == .recoveryFailed ? .degraded : outcome.status == .restored ? .completed : .notRequired,
            restoredSharingCount: sessions.count { $0.kind == .sharing && $0.status == .restored },
            restoredPreviewCount: sessions.count { $0.kind == .preview && $0.status == .restored },
            failedRestoreCount: outcome.unrestored.count
        )
        _ = await finalizeTransaction(
            transactionID: id, kind: change.kind,
            status: outcome.status.transactionStatus,
            phase: failed ? .failed : outcome.status == .cancelled ? .cancelled : .completed,
            failure: failed ? .init(
                phase: outcome.status == .recoveryFailed ? .reverting : .executingVirtualDisplayCommand,
                reason: outcome.reason ?? "change_failed",
                recoverability: outcome.status == .recoveryFailed ? .degraded : .retryable
            ) : nil,
            virtualDisplayCommandSucceeded: outcome.status == .applied,
            postSnapshot: makeSnapshot(), compensation: compensation,
            virtualDisplayCommandOutcome: failed ? .failed : outcome.status == .cancelled ? .invalidated : .succeeded
        )
    }
}

private extension DisplayRuntimeChange {
    var connectionID: UUID? {
        guard case .physical(let connection) = target else { return nil }
        return connection
    }
}

private extension DisplayRuntimeChangeResult {
    func includingSessionFailures(_ failures: [String]) -> Self {
        guard !failures.isEmpty else { return self }
        return .init(status: .recoveryFailed, reason: reason ?? "session_restore_failed", unrestored: unrestored + failures)
    }
}
