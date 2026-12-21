import Foundation

@MainActor
extension DisplayRuntime {
    /// A request is consumed once. The approved operation re-enters the queue, preserving its trace ID.
    @discardableResult
    package func resolveRemovalConfirmation(
        id: UUID, allow: Bool
    ) async throws -> DisplayRuntimeTransactionStatus? {
        let transactionID = DisplayRuntimeTransactionID(rawValue: id)
        guard let confirmation = pendingRemovalConfirmation, confirmation.id == id,
              let trace = activeTransactionTracesByID[transactionID] else { return nil }
        publishRemovalConfirmation(nil)
        guard allow, !isTerminating else {
            await cancelRemoval(confirmation)
            return .cancelled
        }
        let context = ActiveVirtualDisplayTransactionContext(
            transactionID: transactionID, kind: confirmation.kind, configID: confirmation.configID, source: trace.source
        )
        return try await enqueueUncoalescedVirtualDisplayTransaction(trace: trace.replacing(status: .active)) {
            if context.kind == .virtualDisplayDelete {
                return try await self.executeVirtualDisplayDeleteTransaction(context, approval: confirmation).status
            }
            return try await self.executeVirtualDisplayLifecycleTransaction(context, approval: confirmation).status
        }
    }

    func cancelRemoval(_ confirmation: DisplayRuntimeRemovalConfirmation) async {
        _ = await finalizeTransaction(
            transactionID: .init(rawValue: confirmation.id), kind: confirmation.kind,
            status: .cancelled, phase: .cancelled, failure: nil,
            virtualDisplayCommandSucceeded: false, postSnapshot: makeSnapshot()
        )
    }

    /// Return before saving or draining any sessions. Missing catalog data cannot establish a safe alternate output.
    func preflightRemoval(
        _ context: ActiveVirtualDisplayTransactionContext,
        snapshot: DisplayRuntimeSnapshot,
        approval: DisplayRuntimeRemovalConfirmation?
    ) async -> DisplayRuntimeVirtualDisplayRebuildTransactionResult? {
        guard context.kind == .virtualDisplayDisable || context.kind == .virtualDisplayDelete else { return nil }
        let target = snapshot.virtualDisplay.liveHost(context.configID)
        if let approval {
            if target?.generation == approval.generation, target?.displayID == approval.displayID { return nil }
            return await finalizeTransaction(
                transactionID: context.transactionID, kind: context.kind,
                status: .cancelled, phase: .cancelled, failure: nil,
                virtualDisplayCommandSucceeded: false, postSnapshot: snapshot
            )
        }
        guard snapshot.requiresRemovalConfirmation(configID: context.configID) else { return nil }
        guard let target, let generation = target.generation, !isTerminating, pendingRemovalConfirmation == nil else {
            return await finalizeTransaction(
                transactionID: context.transactionID, kind: context.kind,
                status: .cancelled, phase: .cancelled, failure: nil,
                virtualDisplayCommandSucceeded: false, postSnapshot: snapshot
            )
        }
        let request = DisplayRuntimeRemovalConfirmation(
            id: context.transactionID.rawValue, configID: context.configID, kind: context.kind,
            generation: generation, source: context.source, displayID: target.displayID
        )
        updateTrace(context.transactionID) { $0.replacing(status: .awaitingConfirmation) }
        publishRemovalConfirmation(request)
        await appendPhase(.awaitingConfirmation, transactionID: context.transactionID)
        return .init(
            transactionID: context.transactionID, kind: context.kind, status: .awaitingConfirmation,
            virtualDisplayCommandSucceeded: false, isRunning: true
        )
    }

    /// Consumer quiescence can suspend. Never act on a replacement host or a newly unsafe topology.
    func canCommitRemoval(
        _ context: ActiveVirtualDisplayTransactionContext,
        before: DisplayRuntimeSnapshot,
        approval: DisplayRuntimeRemovalConfirmation?
    ) -> Bool {
        let actual = makeSnapshot()
        let original = before.virtualDisplay.liveHost(context.configID)
        let current = actual.virtualDisplay.liveHost(context.configID)
        return current?.generation == original?.generation && current?.displayID == original?.displayID
            && (approval != nil || !actual.requiresRemovalConfirmation(configID: context.configID))
    }
}

extension DisplayRuntimeVirtualDisplaySnapshot {
    func liveHost(_ configID: UUID) -> DisplayRuntimeManagedVirtualDisplay? {
        managedDisplays.first { $0.configID == configID && $0.isLiveRuntime && !$0.isCompanion }
    }
}

extension DisplayRuntimeSnapshot {
    func requiresRemovalConfirmation(configID: UUID) -> Bool {
        guard isHeadlessEnvironment, virtualDisplay.runningConfigIDs.contains(configID),
              !virtualDisplay.managedDisplays.contains(where: { $0.configID == configID && $0.isCompanion })
        else { return false }
        guard let target = virtualDisplay.liveHost(configID) else { return true }

        // A retained host can outlive its output. Only count another online, independent
        // canvas whose mode was read back for that host's serial, regardless of capture access.
        return !surfaces.contains { surface in
            guard let host = surface.managedVirtualDisplay, host.configID != configID,
                  host.isRunning, host.isLiveRuntime, !host.isCompanion,
                  host.generation != nil, host.currentMode != nil,
                  let output = surface.catalog, output.displayID != target.displayID else { return false }
            return output.hardwareFormFactor == .virtualCanvas && output.connectionID != nil
                && output.isActive && output.mirrorsDisplayID == nil
        }
    }
}
