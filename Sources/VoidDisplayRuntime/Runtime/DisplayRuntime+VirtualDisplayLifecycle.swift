import Foundation

@MainActor
extension DisplayRuntime {
    @discardableResult
    package func setVirtualDisplayRunning(
        configID: UUID,
        enabled: Bool,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        let kind: DisplayRuntimeTransactionKind = enabled ? .virtualDisplayEnable : .virtualDisplayDisable
        return try await enqueueVirtualDisplayTransaction(
            kind: kind,
            configID: configID,
            source: source
        ) { context in
            try await self.executeVirtualDisplayLifecycleTransaction(context)
        }
    }

    func executeVirtualDisplayLifecycleTransaction(
        _ context: ActiveVirtualDisplayTransactionContext,
        approval: DisplayRuntimeRemovalConfirmation? = nil
    ) async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        do {
            try Task.checkCancellation()
        } catch {
            _ = await finalizeTransaction(
                transactionID: context.transactionID,
                kind: context.kind,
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

        await appendPhase(.preparing, transactionID: context.transactionID)
        await refreshCatalogTopologyForTransaction()
        let preSnapshot = makeSnapshot()
        let preEvidence = DisplayRuntimeTransactionSnapshotEvidence(snapshot: preSnapshot)
        updateTrace(context.transactionID) { trace in
            trace.replacing(preSnapshotEvidence: preEvidence)
        }

        if let blocked = await preflightRemoval(context, snapshot: preSnapshot, approval: approval) {
            return blocked
        }
        guard preSnapshot.virtualDisplay.configs.contains(where: { $0.id == context.configID }) else {
            return await finalizeTransaction(
                transactionID: context.transactionID,
                kind: context.kind,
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

        let shouldRun = context.kind == .virtualDisplayEnable
        if preSnapshot.virtualDisplay.runningConfigIDs.contains(context.configID) == shouldRun {
            return await finalizeTransaction(
                transactionID: context.transactionID,
                kind: context.kind,
                status: .completed,
                phase: .completed,
                failure: nil,
                virtualDisplayCommandSucceeded: true,
                postSnapshot: preSnapshot,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        guard let virtualDisplayCommander else {
            return await finalizeTransaction(
                transactionID: context.transactionID,
                kind: context.kind,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .preparing,
                    reason: "virtual_display_commander_unavailable",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: preSnapshot
            )
        }

        let targetPreDisplayID = preSnapshot.surfaces
            .first(where: { $0.identity == .managedVirtualDisplay(configID: context.configID) })?
            .currentDisplayID
        let affectedSurfaces = makeAffectedSurfaces(configID: context.configID, snapshot: preSnapshot)
        let pauseIntents = makePauseIntents(
            affectedSurfaces: affectedSurfaces,
            snapshot: preSnapshot
        )
        updateTrace(context.transactionID) { trace in
            trace.replacing(
                affectedSurfaces: affectedSurfaces,
                pauseIntents: pauseIntents
            )
        }

        await appendPhase(.quiescingSessions, transactionID: context.transactionID)
        let consumerTransition = await beginConsumerTransition(
            affectedSurfaces: affectedSurfaces
        )
        guard !consumerTransition.hasQuiesceFailure else {
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: context.transactionID
            )
            return await finalizeTransaction(
                transactionID: context.transactionID,
                kind: context.kind,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .quiescingSessions,
                    reason: "consumer_session_quiesce_failed",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                compensation: consumerCompensation,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        await appendPhase(.executingVirtualDisplayCommand, transactionID: context.transactionID)
        guard !isTerminating, shouldRun || canCommitRemoval(context, before: preSnapshot, approval: approval) else {
            let compensation = await compensateConsumerTransitionFailure(consumerTransition, transactionID: context.transactionID)
            return await finalizeTransaction(
                transactionID: context.transactionID, kind: context.kind, status: .cancelled, phase: .cancelled,
                failure: nil, virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot(), compensation: compensation
            )
        }
        do {
            let request = DisplayRuntimeVirtualDisplayLifecycleCommandRequest(
                configID: context.configID,
                targetPreDisplayID: targetPreDisplayID
            )
            if shouldRun {
                _ = try await virtualDisplayCommander.enableVirtualDisplay(request: request)
            } else {
                _ = try await virtualDisplayCommander.disableVirtualDisplay(request: request)
            }
            updateTrace(context.transactionID) { trace in
                trace.replacing(virtualDisplayCommandOutcome: .succeeded)
            }
        } catch {
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: context.transactionID
            )
            let terminal = await finalizeTransaction(
                transactionID: context.transactionID,
                kind: context.kind,
                status: .failed,
                phase: .failed,
                failure: transactionFailure(
                    phase: .executingVirtualDisplayCommand,
                    reason: "virtual_display_command_failed",
                    error: error,
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                compensation: consumerCompensation,
                virtualDisplayCommandOutcome: .failed
            )
            guard terminal.status == .recoveryFailed else { throw error }
            return terminal
        }

        let primary: DisplayRuntimeCompensationResult = if shouldRun {
            await restorePreferredPrimary(after: context.configID, transactionID: context.transactionID)
        } else {
            .notRequired
        }
        await appendPhase(.waitingForTopology, transactionID: context.transactionID)
        let topologyResult = await waitForPostCommandTopology(
            kind: context.kind,
            affectedSurfaces: affectedSurfaces
        )
        let postConvergenceSnapshot = makeSnapshot()
        let restoreIntents = makeLifecycleSessionRestoreIntents(
            kind: context.kind,
            targetConfigID: context.configID,
            pauseIntents: pauseIntents,
            topologyResult: topologyResult,
            preSnapshot: preSnapshot,
            postSnapshot: postConvergenceSnapshot
        )
        updateTrace(context.transactionID) { trace in
            trace.replacing(restoreIntents: restoreIntents)
        }
        if !restoreIntents.isEmpty {
            await appendPhase(.restoringSessions, transactionID: context.transactionID)
        }
        let displays = postConvergenceSnapshot.virtualDisplay
        let trackingMatches = displays.runningConfigIDs.contains(context.configID) == shouldRun
            && (shouldRun || displays.liveHost(context.configID) == nil)
        let reachedTarget = trackingMatches && (shouldRun || topologyResult.status == .stable)
        let disabledTargetIdentity: DisplaySurfaceIdentity? = shouldRun || !trackingMatches
            ? nil
            : .managedVirtualDisplay(configID: context.configID)
        let releasedSurfaceReasons = disabledTargetIdentity.map { [$0: "target_disabled"] } ?? [:]
        let restoreResults = await completeConsumerTransition(
            consumerTransition,
            snapshot: postConvergenceSnapshot,
            topologyResult: topologyResult,
            releasedSurfaceReasons: releasedSurfaceReasons
        )
        updateTrace(context.transactionID) { trace in
            trace.replacing(restoreResults: restoreResults)
        }
        let finalPostSnapshot = makeSnapshot()
        let recovery = commandRecovery(
            after: topologyResult, restoreResults: restoreResults,
            restoreIntentCount: consumerTransition.restoreIntentCount, primary: primary
        )
        return await finalizeTransaction(
            transactionID: context.transactionID,
            kind: context.kind,
            status: reachedTarget ? recovery.status : .failed,
            phase: reachedTarget ? .completed : .failed,
            failure: reachedTarget ? nil : .init(
                phase: .waitingForTopology,
                reason: trackingMatches ? "display_offline_unconfirmed" : "runtime_state_mismatch",
                recoverability: trackingMatches ? .degraded : .retryable
            ),
            virtualDisplayCommandSucceeded: reachedTarget,
            postSnapshot: finalPostSnapshot,
            topologyStabilityResult: topologyResult,
            compensation: recovery.compensation
        )
    }
}
