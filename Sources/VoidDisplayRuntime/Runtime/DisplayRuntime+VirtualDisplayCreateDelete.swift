import Foundation

@MainActor
extension DisplayRuntime {
    @discardableResult
    package func createVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayCreateRequest,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimeVirtualDisplayCreateTransactionResult {
        let effectiveRequest = DisplayRuntimeVirtualDisplayCreateRequest(
            transactionID: request.transactionID,
            displayName: request.displayName,
            serialNumber: request.serialNumber,
            physicalWidthMillimeters: request.physicalWidthMillimeters,
            physicalHeightMillimeters: request.physicalHeightMillimeters,
            maximumPixelWidth: request.maximumPixelWidth,
            maximumPixelHeight: request.maximumPixelHeight,
            modes: request.modes,
            rendering: request.rendering,
            enableImmediately: request.enableImmediately,
            restoreOnLogin: request.restoreOnLogin,
            source: source
        )
        let trace = makeInitialTrace(
            transactionID: effectiveRequest.transactionID,
            kind: .virtualDisplayCreate,
            source: source
        )
        return try await enqueueUncoalescedVirtualDisplayTransaction(trace: trace) {
            try await self.executeVirtualDisplayCreateTransaction(effectiveRequest)
        }
    }

    @discardableResult
    package func deleteVirtualDisplay(
        configID: UUID,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimeVirtualDisplayDeleteTransactionResult {
        let context = ActiveVirtualDisplayTransactionContext(
            transactionID: DisplayRuntimeTransactionID(),
            kind: .virtualDisplayDelete,
            configID: configID,
            source: source
        )
        return try await enqueueUncoalescedVirtualDisplayTransaction(trace: makeInitialTrace(for: context)) {
            try await self.executeVirtualDisplayDeleteTransaction(context)
        }
    }

    private func executeVirtualDisplayCreateTransaction(
        _ request: DisplayRuntimeVirtualDisplayCreateRequest
    ) async throws -> DisplayRuntimeVirtualDisplayCreateTransactionResult {
        do {
            try Task.checkCancellation()
        } catch {
            _ = await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayCreate,
                status: .cancelled,
                phase: .cancelled,
                failure: .init(
                    phase: .cancelled,
                    reason: "cancelled_before_virtual_display_command",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted
            )
            throw error
        }

        await appendPhase(.preparing, transactionID: request.transactionID)
        if request.enableImmediately { await refreshCatalogTopologyForTransaction() }
        let preSnapshot = makeSnapshot()
        updateTrace(request.transactionID) { trace in
            trace.replacing(
                preSnapshotEvidence: DisplayRuntimeTransactionSnapshotEvidence(snapshot: preSnapshot),
                createdConfigEvidence: request.redactedEvidence
            )
        }

        guard isValidCreateRequest(request) else {
            let terminal = await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayCreate,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .preparing,
                    reason: "invalid_create_request",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: preSnapshot,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted
            )
            return createTransactionResult(
                request: request,
                terminal: terminal,
                commandResult: nil,
                topologyResult: nil
            )
        }

        await appendPhase(.executingVirtualDisplayCommand, transactionID: request.transactionID)
        guard let virtualDisplayCommander else {
            let terminal = await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayCreate,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .executingVirtualDisplayCommand,
                    reason: "virtual_display_commander_unavailable",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted
            )
            return createTransactionResult(
                request: request,
                terminal: terminal,
                commandResult: nil,
                topologyResult: nil
            )
        }

        guard !isTerminating else {
            let terminal = await finalizeTransaction(
                transactionID: request.transactionID, kind: .virtualDisplayCreate, status: .cancelled, phase: .cancelled,
                failure: nil, virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot()
            )
            return createTransactionResult(request: request, terminal: terminal, commandResult: nil, topologyResult: nil)
        }
        let commandResult: DisplayRuntimeVirtualDisplayCreateCommandResult
        do {
            commandResult = try await virtualDisplayCommander.createVirtualDisplay(request: request)
        } catch let commandError as DisplayRuntimeVirtualDisplayCreateCommandError {
            recordCreateCommandFacts(commandError.result, transactionID: request.transactionID)
            _ = await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayCreate,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .executingVirtualDisplayCommand,
                    reason: commandError.reason,
                    recoverability: commandError.result.rollbackOutcome == .rollbackFailed ? .degraded : .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: commandError.result.persistenceOutcome,
                virtualDisplayCommandOutcome: .failed
            )
            throw commandError
        } catch {
            _ = await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayCreate,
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
                persistenceOutcome: .failed,
                virtualDisplayCommandOutcome: .failed
            )
            throw error
        }

        recordCreateCommandFacts(commandResult, transactionID: request.transactionID)
        guard let createdConfigID = commandResult.createdConfigID,
              commandResult.persistenceOutcome == .saved,
              commandResult.runtimeCreationOutcome == (request.enableImmediately ? .succeeded : .notAttempted)
        else {
            let terminal = await finalizeTransaction(
                transactionID: request.transactionID,
                kind: .virtualDisplayCreate,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .executingVirtualDisplayCommand,
                    reason: "virtual_display_command_failed",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                persistenceOutcome: commandResult.persistenceOutcome,
                virtualDisplayCommandOutcome: .failed
            )
            return createTransactionResult(
                request: request,
                terminal: terminal,
                commandResult: commandResult,
                topologyResult: nil
            )
        }

        let affectedSurfaces = [
            DisplayRuntimeAffectedSurface(
                identity: .managedVirtualDisplay(configID: createdConfigID),
                configID: createdConfigID,
                preDisplayID: nil,
                serialNumber: commandResult.serialNumber,
                reason: .requestedConfig
            )
        ]
        updateTrace(request.transactionID) { trace in
            trace.replacing(affectedSurfaces: affectedSurfaces)
        }

        let topologyResult: DisplayRuntimeTopologyStabilityResult?
        if request.enableImmediately {
            await appendPhase(.waitingForTopology, transactionID: request.transactionID)
            topologyResult = await waitForPostCommandTopology(kind: .virtualDisplayCreate, affectedSurfaces: affectedSurfaces)
        } else {
            topologyResult = nil
        }
        let finalStatus = topologyResult.map { transactionStatus(after: $0, restoreResults: []) } ?? .completed
        let postSnapshot = makeSnapshot()
        let saved = postSnapshot.virtualDisplay.configs.first { $0.id == createdConfigID }
        let created = saved?.restoreOnLogin == request.restoreOnLogin
            && postSnapshot.virtualDisplay.runningConfigIDs.contains(createdConfigID) == request.enableImmediately
        let terminal = await finalizeTransaction(
            transactionID: request.transactionID,
            kind: .virtualDisplayCreate,
            status: created ? finalStatus : .failed,
            phase: created ? .completed : .failed,
            failure: created ? nil : .init(
                phase: .executingVirtualDisplayCommand, reason: "create_state_mismatch", recoverability: .degraded
            ),
            virtualDisplayCommandSucceeded: created,
            postSnapshot: postSnapshot,
            topologyStabilityResult: topologyResult,
            compensation: topologyResult.map { compensationResult(after: $0, restoreResults: [], restoreIntentCount: 0) },
            persistenceOutcome: commandResult.persistenceOutcome,
            virtualDisplayCommandOutcome: commandResult.runtimeCreationOutcome
        )
        return createTransactionResult(
            request: request,
            terminal: terminal,
            commandResult: commandResult,
            topologyResult: topologyResult
        )
    }

    func executeVirtualDisplayDeleteTransaction(
        _ context: ActiveVirtualDisplayTransactionContext,
        approval: DisplayRuntimeRemovalConfirmation? = nil
    ) async throws -> DisplayRuntimeVirtualDisplayDeleteTransactionResult {
        do {
            try Task.checkCancellation()
        } catch {
            _ = await finalizeTransaction(
                transactionID: context.transactionID,
                kind: .virtualDisplayDelete,
                status: .cancelled,
                phase: .cancelled,
                failure: .init(
                    phase: .cancelled,
                    reason: "cancelled_before_virtual_display_command",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted
            )
            throw error
        }

        await appendPhase(.preparing, transactionID: context.transactionID)
        await refreshCatalogTopologyForTransaction()
        let preSnapshot = makeSnapshot()
        updateTrace(context.transactionID) { trace in
            trace.replacing(preSnapshotEvidence: DisplayRuntimeTransactionSnapshotEvidence(snapshot: preSnapshot))
        }

        if let blocked = await preflightRemoval(context, snapshot: preSnapshot, approval: approval) {
            return deleteTransactionResult(
                context: context, terminal: blocked, targetWasRunning: blocked.isRunning == true,
                persistenceOutcome: .notAttempted, virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted, topologyResult: nil
            )
        }
        guard preSnapshot.virtualDisplay.configs.contains(where: { $0.id == context.configID }) else {
            let terminal = await finalizeTransaction(
                transactionID: context.transactionID,
                kind: .virtualDisplayDelete,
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
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted
            )
            return deleteTransactionResult(
                context: context,
                terminal: terminal,
                targetWasRunning: false,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted,
                topologyResult: nil
            )
        }

        let affectedSurfaces = makeAffectedSurfaces(configID: context.configID, snapshot: preSnapshot)
        let targetPreDisplayID = affectedSurfaces.first(where: { $0.configID == context.configID })?.preDisplayID
        let targetWasRunning = preSnapshot.virtualDisplay.runningConfigIDs.contains(context.configID)
            || targetPreDisplayID != nil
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
            let terminal = await finalizeTransaction(
                transactionID: context.transactionID,
                kind: .virtualDisplayDelete,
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
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted
            )
            return deleteTransactionResult(
                context: context,
                terminal: terminal,
                targetWasRunning: targetWasRunning,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted,
                topologyResult: nil
            )
        }

        await appendPhase(.executingVirtualDisplayCommand, transactionID: context.transactionID)
        guard let virtualDisplayCommander else {
            let consumerCompensation = await compensateConsumerTransitionFailure(
                consumerTransition,
                transactionID: context.transactionID
            )
            let terminal = await finalizeTransaction(
                transactionID: context.transactionID,
                kind: .virtualDisplayDelete,
                status: .failed,
                phase: .failed,
                failure: .init(
                    phase: .executingVirtualDisplayCommand,
                    reason: "virtual_display_commander_unavailable",
                    recoverability: .retryable
                ),
                virtualDisplayCommandSucceeded: false,
                postSnapshot: makeSnapshot(),
                compensation: consumerCompensation,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted
            )
            return deleteTransactionResult(
                context: context,
                terminal: terminal,
                targetWasRunning: targetWasRunning,
                persistenceOutcome: .notAttempted,
                virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted,
                topologyResult: nil
            )
        }

        guard !isTerminating, canCommitRemoval(context, before: preSnapshot, approval: approval) else {
            let compensation = await compensateConsumerTransitionFailure(consumerTransition, transactionID: context.transactionID)
            let cancelled = await finalizeTransaction(
                transactionID: context.transactionID, kind: context.kind, status: .cancelled, phase: .cancelled,
                failure: nil, virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot(), compensation: compensation
            )
            return deleteTransactionResult(
                context: context, terminal: cancelled, targetWasRunning: targetWasRunning,
                persistenceOutcome: .notAttempted, virtualDisplayCommandOutcome: .notAttempted,
                runtimeTrackingClearOutcome: .notAttempted, topologyResult: nil
            )
        }
        let commandRequest = DisplayRuntimeVirtualDisplayDeleteCommandRequest(
            transactionID: context.transactionID,
            configID: context.configID,
            targetPreDisplayID: targetPreDisplayID,
            targetWasRunning: targetWasRunning
        )
        let commandResult: DisplayRuntimeVirtualDisplayDeleteCommandResult
        do {
            commandResult = try await virtualDisplayCommander.deleteVirtualDisplay(request: commandRequest)
        } catch {
            let compensation = await compensateConsumerTransitionFailure(
                consumerTransition, transactionID: context.transactionID
            )
            let commandError = error as? DisplayRuntimeVirtualDisplayDeleteCommandError
            let persistence = commandError?.result.persistenceOutcome ?? .failed
            let command = commandError?.result.virtualDisplayCommandOutcome ?? .failed
            let tracking = commandError?.result.runtimeTrackingClearOutcome ?? .notAttempted
            let failure: DisplayRuntimeTransactionFailure
            if let commandError {
                failure = .init(
                    phase: .executingVirtualDisplayCommand, reason: commandError.reason,
                    recoverability: commandError.reason == "config_not_found" ? .unrecoverable : .retryable
                )
            } else {
                failure = transactionFailure(
                    phase: .executingVirtualDisplayCommand, reason: "virtual_display_command_failed",
                    error: error, recoverability: .retryable
                )
            }
            let terminal = await finalizeTransaction(
                transactionID: context.transactionID, kind: .virtualDisplayDelete,
                status: .failed, phase: .failed, failure: failure,
                virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot(),
                compensation: compensation, persistenceOutcome: persistence,
                virtualDisplayCommandOutcome: command, runtimeTrackingClearOutcome: tracking
            )
            guard terminal.status == .recoveryFailed else { throw error }
            return deleteTransactionResult(
                context: context, terminal: terminal,
                targetWasRunning: commandError?.result.targetWasRunning ?? targetWasRunning,
                persistenceOutcome: persistence, virtualDisplayCommandOutcome: command,
                runtimeTrackingClearOutcome: tracking, topologyResult: nil
            )
        }

        recordDeleteCommandFacts(commandResult, transactionID: context.transactionID)
        let topologyResult: DisplayRuntimeTopologyStabilityResult?
        if targetWasRunning || commandResult.targetWasRunning {
            await appendPhase(.waitingForTopology, transactionID: context.transactionID)
            let result = await waitForPostCommandTopology(
                kind: .virtualDisplayDelete,
                affectedSurfaces: affectedSurfaces
            )
            topologyResult = result
        } else {
            topologyResult = nil
        }

        let postConvergenceSnapshot = makeSnapshot()
        let trackingCleared = commandResult.persistenceOutcome == .saved
            && commandResult.virtualDisplayCommandOutcome == .succeeded
            && commandResult.runtimeTrackingClearOutcome == .cleared
            && !postConvergenceSnapshot.virtualDisplay.configs.contains(where: { $0.id == context.configID })
            && !postConvergenceSnapshot.virtualDisplay.runningConfigIDs.contains(context.configID)
            && postConvergenceSnapshot.virtualDisplay.liveHost(context.configID) == nil
        let deleted = trackingCleared && (topologyResult == nil || topologyResult?.status == .stable)
        let restoreIntents: [DisplayRuntimeSessionRestoreIntent]
        if let topologyResult {
            restoreIntents = makeSessionRestoreIntents(
                pauseIntents: pauseIntents,
                topologyResult: topologyResult,
                preSnapshot: preSnapshot,
                postSnapshot: postConvergenceSnapshot
            )
        } else {
            restoreIntents = []
        }
        updateTrace(context.transactionID) { trace in
            trace.replacing(restoreIntents: restoreIntents)
        }
        if !restoreIntents.isEmpty {
            await appendPhase(.restoringSessions, transactionID: context.transactionID)
        }
        let targetIdentity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: context.configID)
        let restoreResults = await completeConsumerTransition(
            consumerTransition,
            snapshot: postConvergenceSnapshot,
            topologyResult: topologyResult,
            releasedSurfaceReasons: trackingCleared ? [targetIdentity: "target_deleted"] : [:]
        )
        updateTrace(context.transactionID) { trace in
            trace.replacing(restoreResults: restoreResults)
        }

        let finalStatus = topologyResult.map {
            transactionStatus(after: $0, restoreResults: restoreResults)
        } ?? .completed
        let terminal = await finalizeTransaction(
            transactionID: context.transactionID,
            kind: .virtualDisplayDelete,
            status: deleted ? finalStatus : .failed,
            phase: deleted ? .completed : .failed,
            failure: deleted ? nil : .init(
                phase: trackingCleared ? .waitingForTopology : .executingVirtualDisplayCommand,
                reason: trackingCleared ? "display_offline_unconfirmed" : "delete_state_mismatch",
                recoverability: .degraded
            ),
            virtualDisplayCommandSucceeded: deleted,
            postSnapshot: makeSnapshot(),
            topologyStabilityResult: topologyResult,
            compensation: topologyResult.map {
                compensationResult(
                    after: $0,
                    restoreResults: restoreResults,
                    restoreIntentCount: consumerTransition.restoreIntentCount
                )
            } ?? consumerCompensationResult(
                restoreResults: restoreResults,
                restoreIntentCount: consumerTransition.restoreIntentCount
            ),
            persistenceOutcome: commandResult.persistenceOutcome,
            virtualDisplayCommandOutcome: commandResult.virtualDisplayCommandOutcome,
            runtimeTrackingClearOutcome: commandResult.runtimeTrackingClearOutcome
        )
        return deleteTransactionResult(
            context: context,
            terminal: terminal,
            targetWasRunning: commandResult.targetWasRunning,
            persistenceOutcome: commandResult.persistenceOutcome,
            virtualDisplayCommandOutcome: commandResult.virtualDisplayCommandOutcome,
            runtimeTrackingClearOutcome: commandResult.runtimeTrackingClearOutcome,
            topologyResult: topologyResult
        )
    }

    private func isValidCreateRequest(_ request: DisplayRuntimeVirtualDisplayCreateRequest) -> Bool {
        !request.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && request.serialNumber > 0
            && request.physicalWidthMillimeters > 0
            && request.physicalHeightMillimeters > 0
            && request.maximumPixelWidth > 0
            && request.maximumPixelHeight > 0
            && !request.modes.isEmpty
    }

    private func recordCreateCommandFacts(
        _ result: DisplayRuntimeVirtualDisplayCreateCommandResult,
        transactionID: DisplayRuntimeTransactionID
    ) {
        updateTrace(transactionID) { trace in
            trace.replacing(
                persistenceOutcome: result.persistenceOutcome,
                virtualDisplayCommandOutcome: result.runtimeCreationOutcome,
                createdConfigID: result.createdConfigID,
                createdConfigEvidence: result.createdConfigEvidence,
                runtimeCreationOutcome: result.runtimeCreationOutcome,
                rollbackOutcome: result.rollbackOutcome
            )
        }
    }

    private func recordDeleteCommandFacts(
        _ result: DisplayRuntimeVirtualDisplayDeleteCommandResult,
        transactionID: DisplayRuntimeTransactionID
    ) {
        updateTrace(transactionID) { trace in
            trace.replacing(
                persistenceOutcome: result.persistenceOutcome,
                virtualDisplayCommandOutcome: result.virtualDisplayCommandOutcome,
                runtimeTrackingClearOutcome: result.runtimeTrackingClearOutcome
            )
        }
    }

    private func createTransactionResult(
        request: DisplayRuntimeVirtualDisplayCreateRequest,
        terminal: DisplayRuntimeVirtualDisplayRebuildTransactionResult,
        commandResult: DisplayRuntimeVirtualDisplayCreateCommandResult?,
        topologyResult: DisplayRuntimeTopologyStabilityResult?
    ) -> DisplayRuntimeVirtualDisplayCreateTransactionResult {
        DisplayRuntimeVirtualDisplayCreateTransactionResult(
            transactionID: terminal.transactionID,
            status: terminal.status,
            createdConfigID: commandResult?.createdConfigID,
            serialNumber: commandResult?.serialNumber ?? request.serialNumber,
            persistenceOutcome: commandResult?.persistenceOutcome ?? .notAttempted,
            runtimeCreationOutcome: commandResult?.runtimeCreationOutcome ?? .notAttempted,
            rollbackOutcome: commandResult?.rollbackOutcome ?? .notAttempted,
            topologyStabilityResult: topologyResult,
            hasRecoveryFailures: terminal.hasRecoveryFailures
        )
    }

    private func deleteTransactionResult(
        context: ActiveVirtualDisplayTransactionContext,
        terminal: DisplayRuntimeVirtualDisplayRebuildTransactionResult,
        targetWasRunning: Bool,
        persistenceOutcome: DisplayRuntimePersistenceOutcome,
        virtualDisplayCommandOutcome: DisplayRuntimeVirtualDisplayCommandOutcome,
        runtimeTrackingClearOutcome: DisplayRuntimeVirtualDisplayRuntimeTrackingClearOutcome,
        topologyResult: DisplayRuntimeTopologyStabilityResult?
    ) -> DisplayRuntimeVirtualDisplayDeleteTransactionResult {
        DisplayRuntimeVirtualDisplayDeleteTransactionResult(
            transactionID: terminal.transactionID,
            status: terminal.status,
            configID: context.configID,
            targetWasRunning: targetWasRunning,
            persistenceOutcome: persistenceOutcome,
            virtualDisplayCommandOutcome: virtualDisplayCommandOutcome,
            runtimeTrackingClearOutcome: runtimeTrackingClearOutcome,
            topologyStabilityResult: topologyResult,
            hasRecoveryFailures: terminal.hasRecoveryFailures
        )
    }
}
