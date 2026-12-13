import Foundation

@MainActor
extension DisplayRuntime {
    @discardableResult
    package func setPrimary(
        _ target: DisplayRuntimePrimaryTarget,
        source: DisplayRuntimeTransactionSource
    ) async throws -> DisplayRuntimePrimaryResult {
        let id = DisplayRuntimeTransactionID()
        let trace = makeInitialTrace(transactionID: id, kind: .setPrimary, source: source)
            .replacing(primaryTarget: target)
        return try await enqueueUncoalescedVirtualDisplayTransaction(trace: trace) {
            await self.appendPhase(.preparing, transactionID: id)
            await self.refreshCatalogTopologyForTransaction()
            let before = self.makeSnapshot()
            self.updateTrace(id) { $0.replacing(preSnapshotEvidence: .init(snapshot: before)) }
            await self.appendPhase(.settingPrimary, transactionID: id)
            let result: DisplayRuntimePrimaryResult
            // The driver resolves the current host or mirrored source and verifies its readback
            // before changing preferences. Neither a display number nor an array index crosses the queue.
            if !self.isTerminating, let commander = self.virtualDisplayCommander, self.makeSnapshot().canSelectPrimary(target) {
                result = commander.setPrimary(target)
                await self.refreshCatalogTopologyForTransaction()
            } else {
                result = .init(failure: .unavailable)
            }
            self.updateTrace(id) { $0.replacing(primaryResult: result) }
            let recoveryFailed = result.compensation == .degraded
            _ = await self.finalizeTransaction(
                transactionID: id, kind: .setPrimary,
                status: result.succeeded ? .completed : .failed,
                phase: result.succeeded ? .completed : .failed,
                failure: result.failure.map {
                    .init(phase: .settingPrimary, reason: "primary_\($0.rawValue)",
                          recoverability: recoveryFailed ? .degraded : .retryable)
                },
                virtualDisplayCommandSucceeded: result.succeeded,
                postSnapshot: self.makeSnapshot(),
                compensation: .init(
                    status: result.compensation, restoredSharingCount: 0, restoredPreviewCount: 0,
                    failedRestoreCount: recoveryFailed ? 1 : 0,
                    failureReason: recoveryFailed ? "primary_compensation_failed" : nil
                ),
                persistenceOutcome: result.persistence
            )
            return result
        }
    }

    /// Called while the enclosing lifecycle transaction owns the queue. Never enqueue behind it.
    func restorePreferredPrimary(
        after configID: UUID?, transactionID: DisplayRuntimeTransactionID
    ) async -> DisplayRuntimeCompensationResult {
        guard let displays = virtualDisplayProvider?.makeVirtualDisplaySnapshot(),
              let preference = displays.preferredPrimary,
              let virtualDisplayCommander else { return .notRequired }
        if let configID {
            guard preference == .independent(configID), displays.runningConfigIDs.contains(configID),
                  displays.liveHost(configID) != nil else { return .notRequired }
        }
        await appendPhase(.settingPrimary, transactionID: transactionID)
        let result: DisplayRuntimePrimaryResult
        if let attempted = virtualDisplayCommander.restorePreferredPrimary(after: configID) {
            result = attempted
        } else if case .independent(let id) = preference, displays.liveHost(id) != nil {
            // A live preferred host could not be resolved against the current topology.
            result = .init(failure: .unavailable)
        } else {
            // A disconnected panel or an intentionally stopped host remains a future preference.
            return .notRequired
        }
        updateTrace(transactionID) { $0.replacing(primaryResult: result) }
        await refreshCatalogTopologyForTransaction()
        // A successful rollback of the platform operation can still leave the wrong
        // display primary. The enclosing transaction must account for that separately.
        return .init(
            status: result.succeeded ? .completed : .degraded,
            restoredSharingCount: 0, restoredPreviewCount: 0,
            failedRestoreCount: result.succeeded ? 0 : 1,
            failureReason: result.failure.map { "primary_restore_\($0.rawValue)" }
        )
    }
}

extension DisplayRuntimeSnapshot {
    package func canSelectPrimary(_ target: DisplayRuntimePrimaryTarget) -> Bool {
        switch target {
        case .independent(let id):
            return virtualDisplay.managedDisplays.contains {
                $0.configID == id && $0.isLiveRuntime && !$0.isCompanion
            }
        case .physical(let connection):
            return surfaces.contains {
                $0.catalog?.connectionID == connection && isUsablePhysicalOutput($0)
            }
        }
    }
}
