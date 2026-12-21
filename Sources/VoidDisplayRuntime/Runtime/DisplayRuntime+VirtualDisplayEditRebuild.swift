import Foundation

@MainActor
extension DisplayRuntime {
    package func saveVirtualDisplayConfigAndRebuild(
        request: DisplayRuntimeVirtualDisplayEditRebuildRequest,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimeVirtualDisplayEditRebuildTransactionHandle {
        let effectiveRequest = DisplayRuntimeVirtualDisplayEditRebuildRequest(
            transactionID: request.transactionID,
            editedConfig: request.editedConfig,
            expectedConfigFingerprint: request.expectedConfigFingerprint,
            source: source
        )
        let context = ActiveVirtualDisplayTransactionContext(
            transactionID: effectiveRequest.transactionID,
            kind: .virtualDisplayEditRebuild,
            configID: effectiveRequest.editedConfig.id,
            source: source
        )
        let saveGate = DisplayRuntimeAsyncGate<DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult>()
        let host = currentVirtualDisplaySnapshot().hostIdentity(effectiveRequest.editedConfig.id)
        let offeredPlan = virtualDisplayCommander?.preflightUpdate(effectiveRequest)
        return await enqueueUncoalescedVirtualDisplayEditTransaction(
            context: context,
            saveGate: saveGate,
            execute: {
                await self.executeVirtualDisplayEditRebuildTransaction(
                    effectiveRequest,
                    host: host,
                    offeredPlan: offeredPlan,
                    saveGate: saveGate
                )
            }
        )
    }

    private func executeVirtualDisplayEditRebuildTransaction(
        _ request: DisplayRuntimeVirtualDisplayEditRebuildRequest,
        host: DisplayRuntimeHostIdentity?,
        offeredPlan: DisplayRuntimeVirtualDisplayUpdatePlan?,
        saveGate: DisplayRuntimeAsyncGate<DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult>
    ) async -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        do {
            try Task.checkCancellation()
        } catch {
            saveGate.fail(DisplayRuntimeVirtualDisplayEditRebuildFailure(reason: "cancelled_before_virtual_display_command"))
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: .cancelled,
                phase: .cancelled,
                failure: .init(
                    phase: .cancelled,
                    reason: "cancelled_before_virtual_display_command",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        await appendPhase(.preparing, transactionID: request.transactionID)
        await refreshCatalogTopologyForTransaction()
        let preSnapshot = makeSnapshot()
        let preEvidence = DisplayRuntimeTransactionSnapshotEvidence(snapshot: preSnapshot)
        let editedConfigEvidence = DisplayRuntimeVirtualDisplayConfigEvidence(config: request.editedConfig)
        guard let oldSnapshotConfig = preSnapshot.virtualDisplay.configs.first(where: { $0.id == request.editedConfig.id }) else {
            updateTrace(request.transactionID) { trace in
                trace.replacing(
                    preSnapshotEvidence: preEvidence,
                    editedConfigEvidence: editedConfigEvidence
                )
            }
            saveGate.fail(DisplayRuntimeVirtualDisplayEditRebuildFailure(reason: "config_not_found"))
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .preparing,
                    reason: "config_not_found",
                    recoverability: .unrecoverable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: preSnapshot,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }
        let oldConfigEvidence = DisplayRuntimeVirtualDisplayConfigEvidence(snapshotConfig: oldSnapshotConfig)
        updateTrace(request.transactionID) { trace in
            trace.replacing(
                preSnapshotEvidence: preEvidence,
                oldConfigEvidence: oldConfigEvidence,
                editedConfigEvidence: editedConfigEvidence
            )
        }

        await appendPhase(.persistingConfig, transactionID: request.transactionID)
        guard let virtualDisplayCommander else {
            saveGate.fail(DisplayRuntimeVirtualDisplayEditRebuildFailure(reason: "virtual_display_commander_unavailable"))
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .persistingConfig,
                    reason: "virtual_display_commander_unavailable",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        guard !isTerminating else {
            saveGate.fail(CancellationError())
            return await finalizeTransaction(
                transactionID: request.transactionID, kind: .virtualDisplayEditRebuild, status: .cancelled,
                phase: .cancelled, failure: nil, virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot()
            )
        }
        let plan = virtualDisplayCommander.preflightUpdate(request)
        guard plan == offeredPlan, preSnapshot.virtualDisplay.hostIdentity(request.editedConfig.id) == host else {
            saveGate.fail(DisplayRuntimeUpdatePlanChanged())
            return await rejectChangedPlan(
                id: request.transactionID, kind: .virtualDisplayEditRebuild, offeredPlan: offeredPlan, snapshot: preSnapshot
            )
        }
        let affectedSurfaces = makeAffectedSurfaces(configID: request.editedConfig.id, snapshot: preSnapshot)
        updateTrace(request.transactionID) { $0.replacing(affectedSurfaces: affectedSurfaces, updatePlan: plan) }
        let saveResult: DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult
        do {
            saveResult = try await virtualDisplayCommander.saveConfigForRebuild(request: request, plan: plan)
        } catch DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale {
            saveGate.fail(DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale)
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .persistingConfig,
                    reason: "edit_request_stale",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: .failed,
                virtualDisplayCommandOutcome: .notAttempted
            )
        } catch {
            saveGate.fail(DisplayRuntimeVirtualDisplayEditRebuildFailure(reason: "config_save_failed"))
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: .failed,
                phase: .failed,
                failure: transactionFailure(
                    phase: .persistingConfig,
                    reason: "config_save_failed",
                    error: error,
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: .failed,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        guard saveResult.persistenceOutcome == .saved else {
            saveGate.fail(DisplayRuntimeVirtualDisplayEditRebuildFailure(reason: "config_save_failed"))
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .persistingConfig,
                    reason: "config_save_failed",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: saveResult.persistenceOutcome,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        updateTrace(request.transactionID) { trace in
            trace.replacing(
                persistenceOutcome: saveResult.persistenceOutcome,
                savedConfigEvidence: saveResult.savedConfigEvidence
            )
        }
        saveGate.succeed(
            DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult(
                transactionID: request.transactionID,
                configID: request.editedConfig.id,
                persistenceOutcome: saveResult.persistenceOutcome,
                savedConfigEvidence: saveResult.savedConfigEvidence
            )
        )

        if plan == .unchanged {
            return await finalizeTransaction(
                transactionID: request.transactionID, kind: .virtualDisplayEditRebuild,
                status: .completed, phase: .completed, failure: nil,
                virtualDisplayCommandSucceeded: true, postSnapshot: makeSnapshot(),
                persistenceOutcome: saveResult.persistenceOutcome, virtualDisplayCommandOutcome: .notAttempted
            )
        }

        // Updating registered modes in place keeps the same source, generation and consumer leases.
        let interrupted = plan == .updateModes ? [] : affectedSurfaces
        let pauseIntents = makePauseIntents(affectedSurfaces: interrupted, snapshot: preSnapshot)
        updateTrace(request.transactionID) { $0.replacing(pauseIntents: pauseIntents) }
        if !interrupted.isEmpty {
            await appendPhase(.quiescingSessions, transactionID: request.transactionID)
        }
        let consumerTransition = await beginConsumerTransition(affectedSurfaces: interrupted)
        if !consumerTransition.hasQuiesceFailure {
            await appendPhase(.executingVirtualDisplayCommand, transactionID: request.transactionID)
        }
        guard !consumerTransition.hasQuiesceFailure, !isTerminating else {
            let persistenceCompensation = await compensateFailedEditRebuild(
                request: request,
                saved: saveResult,
                virtualDisplayCommander: virtualDisplayCommander,
                shouldRebuild: false
            )
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: request.transactionID
            )
            let compensation = mergingCompensation(
                persistenceCompensation,
                with: consumerCompensation
            )
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: compensation.status == .degraded ? .recoveryFailed : isTerminating ? .cancelled : .failed,
                phase: isTerminating && compensation.status != .degraded ? .cancelled : .failed,
                failure: isTerminating ? nil : .init(
                    phase: .quiescingSessions,
                    reason: "consumer_session_quiesce_failed",
                    recoverability: compensation.status == .degraded ? .degraded : .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                compensation: compensation,
                persistenceOutcome: saveResult.persistenceOutcome,
                virtualDisplayCommandOutcome: .notAttempted
            )
        }

        do {
            guard currentVirtualDisplaySnapshot().hostIdentity(request.editedConfig.id) == host,
                  virtualDisplayCommander.preflightUpdate(request) == plan else {
                throw DisplayRuntimeUpdatePlanChanged()
            }
            try await virtualDisplayCommander.applyVirtualDisplayEdit(
                configID: request.editedConfig.id, plan: plan, expectedConfigFingerprint: request.editedConfig.fingerprint
            )
            updateTrace(request.transactionID) { trace in
                trace.replacing(virtualDisplayCommandOutcome: .succeeded)
            }
        } catch DisplayRuntimeVirtualDisplayEditRebuildSaveCommandError.editRequestStale {
            // A later save owns the store. The rejected command did not change any host.
            let sessions = await compensateConsumerTransitionFailure(consumerTransition, transactionID: request.transactionID)
            return await finalizeTransaction(
                transactionID: request.transactionID, kind: .virtualDisplayEditRebuild,
                status: sessions.status == .degraded ? .recoveryFailed : .failed, phase: .failed,
                failure: .init(phase: .executingVirtualDisplayCommand, reason: "edit_request_stale", recoverability: .retryable),
                virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot(), compensation: sessions,
                persistenceOutcome: saveResult.persistenceOutcome, virtualDisplayCommandOutcome: .invalidated
            )
        } catch {
            let stale = error is DisplayRuntimeUpdatePlanChanged
            let active = currentVirtualDisplaySnapshot().liveHost(request.editedConfig.id)
            let before = preSnapshot.virtualDisplay.liveHost(request.editedConfig.id)
            let unchanged = plan == .updateModes && active == before
            var persistenceCompensation = await compensateFailedEditRebuild(
                request: request,
                saved: saveResult,
                virtualDisplayCommander: virtualDisplayCommander,
                shouldRebuild: !stale && !unchanged
            )
            if plan == .replaceHost, persistenceCompensation.virtualDisplayCommandOutcome == .succeeded {
                let primary = await restorePreferredPrimary(after: request.editedConfig.id, transactionID: request.transactionID)
                persistenceCompensation = mergingCompensation(persistenceCompensation, with: primary)
            }
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: request.transactionID
            )
            let compensation = mergingCompensation(
                persistenceCompensation,
                with: consumerCompensation
            )
            return await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayEditRebuild,
                status: compensation.status == .degraded ? .recoveryFailed : .failed,
                phase: .failed,
                failure: transactionFailure(
                    phase: .executingVirtualDisplayCommand,
                    reason: stale ? "update_plan_changed" : "virtual_display_command_failed",
                    error: error,
                    recoverability: compensation.status == .degraded ? .degraded : .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                compensation: compensation,
                persistenceOutcome: saveResult.persistenceOutcome,
                virtualDisplayCommandOutcome: .failed
            )
        }

        let targetID = request.editedConfig.id
        let activeIdentity = currentVirtualDisplaySnapshot().hostIdentity(targetID)
        let primary: DisplayRuntimeCompensationResult = if activeIdentity != nil && activeIdentity != host {
            await restorePreferredPrimary(after: targetID, transactionID: request.transactionID)
        } else {
            .notRequired
        }
        await appendPhase(.waitingForTopology, transactionID: request.transactionID)
        let topologyResult = await waitForPostCommandTopology(
            kind: .virtualDisplayEditRebuild,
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
        if let reverted = await resolveSavedEdit(
            request: request, saved: saveResult, commander: virtualDisplayCommander,
            host: activeIdentity, affectedSurfaces: interrupted,
            requiresTrial: preSnapshot.virtualDisplay.liveHost(targetID) != nil && postConvergenceSnapshot.isHeadlessEnvironment
        ) {
            return reverted
        }
        let finalPostSnapshot = makeSnapshot()
        let recovery = commandRecovery(
            after: topologyResult, restoreResults: restoreResults,
            restoreIntentCount: consumerTransition.restoreIntentCount, primary: primary
        )
        return await finalizeTransaction(
            transactionID: request.transactionID,
            kind: .virtualDisplayEditRebuild,
            status: recovery.status,
            phase: .completed,
            failure: nil,
            virtualDisplayCommandSucceeded: true,
            postSnapshot: finalPostSnapshot,
            topologyStabilityResult: topologyResult,
            compensation: recovery.compensation,
            persistenceOutcome: saveResult.persistenceOutcome,
            virtualDisplayCommandOutcome: .succeeded
        )
    }

    private func resolveSavedEdit(
        request: DisplayRuntimeVirtualDisplayEditRebuildRequest,
        saved: DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult,
        commander: any DisplayRuntimeVirtualDisplayCommanding,
        host: DisplayRuntimeHostIdentity?,
        affectedSurfaces: [DisplayRuntimeAffectedSurface],
        requiresTrial: Bool
    ) async -> DisplayRuntimeVirtualDisplayRebuildTransactionResult? {
        let id = request.transactionID
        let target = request.editedConfig.id
        var keep = !requiresTrial
        if requiresTrial {
            if let host, host.generation != nil, currentVirtualDisplaySnapshot().hostIdentity(target) == host {
                keep = await awaitTrial(transactionID: id, target: .independent(target), kind: .virtualDisplayEditRebuild)
                keep = keep && !isTerminating && currentVirtualDisplaySnapshot().hostIdentity(target) == host
            } else {
                await appendPhase(.reverting, transactionID: id)
            }
        }
        if keep {
            do {
                try commander.confirmConfigEdit(transactionID: id)
                return nil
            } catch {
                // A failed final write cannot turn an unconfirmed edit into a successful one.
                await appendPhase(.reverting, transactionID: id, note: "edit_commit_failed")
            }
        }

        // Use a fresh transition. Leases may have been released or attached while the user was trying the edit.
        let transition = await beginConsumerTransition(affectedSurfaces: affectedSurfaces)
        let current = currentVirtualDisplaySnapshot().hostIdentity(target)
        let restoreHost = current == host || current == nil
        var settings = await compensateFailedEditRebuild(
            request: request, saved: saved, virtualDisplayCommander: commander, shouldRebuild: restoreHost
        )
        if !affectedSurfaces.isEmpty, settings.virtualDisplayCommandOutcome == .succeeded {
            let primary = await restorePreferredPrimary(after: target, transactionID: id)
            settings = mergingCompensation(settings, with: primary)
        }
        let sessions = await compensateConsumerTransitionFailure(transition, transactionID: id)
        let compensation = mergingCompensation(settings, with: sessions)
        let after = makeSnapshot()
        let restored = after.virtualDisplay.liveHost(target)
        let verified = restoreHost && restored != nil && settings.virtualDisplayCommandOutcome == .succeeded
            && saved.previousModeForCompensation?.matchesReadback(restored?.currentMode) != false
            && compensation.status != .degraded
        let status: DisplayRuntimeTransactionStatus = !verified ? .recoveryFailed : keep ? .failed : .restored
        let failure: DisplayRuntimeTransactionFailure? = switch status {
        case .recoveryFailed:
            .init(phase: .reverting, reason: compensation.failureReason ?? "edit_recovery_readback_failed",
                  recoverability: .degraded)
        case .failed:
            .init(phase: .committing, reason: "edit_commit_failed", recoverability: .retryable)
        default: nil
        }
        return await finalizeTransaction(
            transactionID: id, kind: .virtualDisplayEditRebuild,
            status: status, phase: failure == nil ? .completed : .failed, failure: failure,
            virtualDisplayCommandSucceeded: false, postSnapshot: after, compensation: compensation,
            persistenceOutcome: saved.persistenceOutcome, virtualDisplayCommandOutcome: .succeeded
        )
    }

    private func compensateFailedEditRebuild(
        request: DisplayRuntimeVirtualDisplayEditRebuildRequest,
        saved: DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult,
        virtualDisplayCommander: any DisplayRuntimeVirtualDisplayCommanding,
        shouldRebuild: Bool
    ) async -> DisplayRuntimeCompensationResult {
        let target = request.editedConfig.id
        let host = currentVirtualDisplaySnapshot().hostIdentity(target)
        await appendPhase(
            .compensatingPersistence,
            transactionID: request.transactionID,
            note: "restore_old_config_after_failed_edit"
        )

        let persistence: DisplayRuntimePersistenceOutcome
        do {
            persistence = try await virtualDisplayCommander.restoreConfigAfterFailedEdit(
                request: .init(
                    transactionID: request.transactionID,
                    previousConfigForCompensation: saved.previousConfigForCompensation,
                    expectedConfigFingerprint: request.editedConfig.fingerprint
                )
            ).persistenceOutcome
        } catch {
            persistence = .rollbackFailed
        }

        // A save-only edit can leave the live host on a different descriptor. Its
        // recovery must not read the store, even when restoring the store failed.
        var runtime: DisplayRuntimeVirtualDisplayCommandOutcome = .notAttempted
        if shouldRebuild, let active = saved.previousRuntimeConfigForCompensation {
            do {
                if let current = currentVirtualDisplaySnapshot().hostIdentity(target), current != host {
                    throw DisplayRuntimeUpdatePlanChanged()
                }
                try await virtualDisplayCommander.restoreVirtualDisplayRuntime(
                    active, mode: saved.previousModeForCompensation
                )
                runtime = .succeeded
            } catch {
                runtime = .failed
            }
        }
        let persistenceFailed = persistence != .rolledBack && persistence != .saved
        let failedCount = (persistenceFailed ? 1 : 0) + (runtime == .failed ? 1 : 0)
        return .init(
            status: failedCount == 0 ? .completed : .degraded,
            restoredSharingCount: 0,
            restoredPreviewCount: 0,
            failedRestoreCount: failedCount,
            unrestoredHostIDs: runtime == .failed ? [request.editedConfig.id] : [],
            persistenceOutcome: persistence,
            virtualDisplayCommandOutcome: runtime,
            failureReason: persistenceFailed ? "persistence_compensation_failed"
                : runtime == .failed ? "compensation_rebuild_failed" : nil
        )
    }
}
