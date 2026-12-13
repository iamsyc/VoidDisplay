import Foundation

nonisolated struct DisplayRuntimeHostIdentity: Hashable, Sendable {
    let displayID: DisplayRuntimeDisplayID
    let generation: UInt64?
}

extension DisplayRuntimeVirtualDisplaySnapshot {
    func hostIdentity(_ configID: UUID) -> DisplayRuntimeHostIdentity? {
        liveHost(configID).map { .init(displayID: $0.displayID, generation: $0.generation) }
    }
}

@MainActor
extension DisplayRuntime {
    /// Require a new submission if the host or the proposed mode update changed in the queue.
    func rejectChangedPlan(
        id: DisplayRuntimeTransactionID, kind: DisplayRuntimeTransactionKind,
        offeredPlan: DisplayRuntimeVirtualDisplayUpdatePlan?, snapshot: DisplayRuntimeSnapshot
    ) async -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        updateTrace(id) {
            $0.replacing(updatePlan: offeredPlan)
        }
        return await finalizeTransaction(
            transactionID: id, kind: kind, status: .failed, phase: .failed,
            failure: .init(phase: .preparing, reason: "update_plan_changed", recoverability: .retryable),
            virtualDisplayCommandSucceeded: false, postSnapshot: snapshot,
            persistenceOutcome: .notAttempted, virtualDisplayCommandOutcome: .notAttempted
        )
    }

    func makeAffectedSurfaces(
        configID: UUID, snapshot: DisplayRuntimeSnapshot
    ) -> [DisplayRuntimeAffectedSurface] {
        let identity = DisplaySurfaceIdentity.managedVirtualDisplay(configID: configID)
        let surface = snapshot.surfaces.first { $0.identity == identity }
        return [.init(
            identity: identity,
            configID: configID,
            preDisplayID: surface?.currentDisplayID,
            serialNumber: surface?.managedVirtualDisplay?.serialNumber
                ?? snapshot.virtualDisplay.configs.first { $0.id == configID }?.serialNumber,
            reason: .requestedConfig
        )]
    }
}
