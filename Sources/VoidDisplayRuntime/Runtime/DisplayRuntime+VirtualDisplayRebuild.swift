import Foundation

@MainActor
extension DisplayRuntime {
    @discardableResult
    package func rebuildVirtualDisplay(
        configID: UUID,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        let host = currentVirtualDisplaySnapshot().hostIdentity(configID)
        return try await enqueueVirtualDisplayTransaction(
            kind: .virtualDisplayRebuild,
            configID: configID,
            source: source,
            host: host
        ) { context in
            let request = DisplayRuntimeVirtualDisplayRebuildRequest(
                transactionID: context.transactionID,
                configID: context.configID,
                source: context.source
            )
            return try await self.executeVirtualDisplayRebuildTransaction(request, host: host)
        }
    }

    private func executeVirtualDisplayRebuildTransaction(
        _ request: DisplayRuntimeVirtualDisplayRebuildRequest,
        host: DisplayRuntimeHostIdentity?
    ) async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        do {
            try Task.checkCancellation()
        } catch {
            _ = await finalizeTransaction(
                transactionID: request.transactionID,
                status: .cancelled,
                phase: .cancelled,
                failure: .init(
                    phase: .cancelled,
                    reason: "cancelled_before_virtual_display_command",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false
            )
            throw error
        }

        await appendPhase(.preparing, transactionID: request.transactionID)
        await refreshCatalogTopologyForTransaction()
        let preSnapshot = makeSnapshot()
        let preEvidence = DisplayRuntimeTransactionSnapshotEvidence(snapshot: preSnapshot)
        updateTrace(request.transactionID) { trace in
            trace.replacing(preSnapshotEvidence: preEvidence)
        }

        guard preSnapshot.virtualDisplay.configs.contains(where: { $0.id == request.configID }) else {
            return await finalizeTransaction(
                transactionID: request.transactionID,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .preparing,
                    reason: "config_not_found",
                    recoverability: .unrecoverable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: preSnapshot
            )
        }

        guard let virtualDisplayCommander else {
            return await finalizeTransaction(
                transactionID: request.transactionID, status: .failed, phase: .failed,
                failure: .init(phase: .preparing, reason: "virtual_display_commander_unavailable", recoverability: .retryable),
                virtualDisplayCommandSucceeded: false, postSnapshot: preSnapshot
            )
        }
        guard preSnapshot.virtualDisplay.hostIdentity(request.configID) == host else {
            return await rejectChangedPlan(
                id: request.transactionID, kind: .virtualDisplayRebuild, offeredPlan: .replaceHost, snapshot: preSnapshot
            )
        }
        let affectedSurfaces = makeAffectedSurfaces(configID: request.configID, snapshot: preSnapshot)
        updateTrace(request.transactionID) {
            $0.replacing(affectedSurfaces: affectedSurfaces, updatePlan: .replaceHost)
        }
        let previous = host == nil ? nil : virtualDisplayCommander.activeConfig(request.configID)
        let previousMode = preSnapshot.virtualDisplay.liveHost(request.configID)?.currentMode
        let pauseIntents = makePauseIntents(
            affectedSurfaces: affectedSurfaces,
            snapshot: preSnapshot
        )
        updateTrace(request.transactionID) { $0.replacing(pauseIntents: pauseIntents) }

        await appendPhase(.quiescingSessions, transactionID: request.transactionID)
        let consumerTransition = await beginConsumerTransition(
            affectedSurfaces: affectedSurfaces
        )
        guard !consumerTransition.hasQuiesceFailure else {
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: request.transactionID
            )
            return await finalizeTransaction(
                transactionID: request.transactionID,
                status: consumerCompensation.status == .degraded ? .recoveryFailed : .failed,
                phase: .failed,
                failure: .init(
                    phase: .quiescingSessions,
                    reason: "consumer_session_quiesce_failed",
                    recoverability: consumerCompensation.status == .degraded ? .degraded : .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                compensation: consumerCompensation
            )
        }

        await appendPhase(.executingVirtualDisplayCommand, transactionID: request.transactionID)
        guard !isTerminating else {
            let compensation = await compensateConsumerTransitionFailure(consumerTransition, transactionID: request.transactionID)
            return await finalizeTransaction(
                transactionID: request.transactionID,
                status: compensation.status == .degraded ? .recoveryFailed : .cancelled,
                phase: compensation.status == .degraded ? .failed : .cancelled,
                failure: nil, virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot(), compensation: compensation
            )
        }
        do {
            guard currentVirtualDisplaySnapshot().hostIdentity(request.configID) == host else {
                throw DisplayRuntimeUpdatePlanChanged()
            }
            _ = try await virtualDisplayCommander.rebuildVirtualDisplay(configID: request.configID)
        } catch {
            let stale = error is DisplayRuntimeUpdatePlanChanged
            let recovery = await recoverHost(
                stale ? nil : previous, mode: previousMode, commander: virtualDisplayCommander,
                transactionID: request.transactionID
            )
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: request.transactionID
            )
            let postSnapshot = makeSnapshot()
            let compensation = mergingCompensation(recovery, with: consumerCompensation)
            let result = await finalizeTransaction(
                transactionID: request.transactionID,
                status: compensation.status == .degraded ? .recoveryFailed : .failed,
                phase: .failed,
                failure: transactionFailure(
                    phase: .executingVirtualDisplayCommand,
                    reason: stale ? "update_plan_changed" : "virtual_display_command_failed",
                    error: error,
                    recoverability: compensation.status == .degraded ? .degraded : .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: postSnapshot,
                compensation: compensation,
                virtualDisplayCommandOutcome: .failed
            )
            if result.status == .recoveryFailed { return result }
            throw error
        }

        let primary = await restorePreferredPrimary(after: request.configID, transactionID: request.transactionID)
        await appendPhase(.waitingForTopology, transactionID: request.transactionID)
        let topologyResult = await waitForPostCommandTopology(
            kind: .virtualDisplayRebuild,
            affectedSurfaces: affectedSurfaces
        )
        let postConvergenceSnapshot = makeSnapshot()
        let restoreIntents = makeSessionRestoreIntents(
            pauseIntents: pauseIntents,
            topologyResult: topologyResult,
            preSnapshot: preSnapshot,
            postSnapshot: postConvergenceSnapshot
        )
        updateTrace(request.transactionID) { trace in
            trace.replacing(restoreIntents: restoreIntents)
        }
        if !restoreIntents.isEmpty {
            await appendPhase(.restoringSessions, transactionID: request.transactionID)
        }
        let restoreResults = await completeConsumerTransition(
            consumerTransition,
            snapshot: postConvergenceSnapshot,
            topologyResult: topologyResult,
            releasedSurfaceReasons: [:]
        )
        updateTrace(request.transactionID) { trace in
            trace.replacing(restoreResults: restoreResults)
        }
        let finalPostSnapshot = makeSnapshot()
        let recovery = commandRecovery(
            after: topologyResult, restoreResults: restoreResults,
            restoreIntentCount: consumerTransition.restoreIntentCount, primary: primary
        )
        return await finalizeTransaction(
            transactionID: request.transactionID,
            status: recovery.status,
            phase: .completed,
            failure: nil,
            virtualDisplayCommandSucceeded: true,
            postSnapshot: finalPostSnapshot,
            topologyStabilityResult: topologyResult,
            compensation: recovery.compensation
        )
    }
}
