import Foundation

@MainActor
extension DisplayRuntime {
    /// A saved configuration may have pending edits. Recover only the affected live descriptor.
    func recoverHost(
        _ previous: DisplayRuntimeVirtualDisplayConfigEditDTO?,
        mode: DisplayRuntimeVirtualDisplayMode?,
        commander: any DisplayRuntimeVirtualDisplayCommanding,
        transactionID: DisplayRuntimeTransactionID
    ) async -> DisplayRuntimeCompensationResult {
        guard let previous else { return .notRequired }
        let id = previous.id
        func matches() -> Bool {
            guard let live = currentVirtualDisplaySnapshot().liveHost(id) else { return false }
            return commander.activeConfig(id) == previous && mode?.matchesReadback(live.currentMode) != false
        }
        let restored: Bool
        if matches() {
            restored = true
        } else {
            do {
                try await commander.restoreVirtualDisplayRuntime(previous, mode: mode)
                restored = matches()
            } catch {
                restored = false
            }
        }
        let host = DisplayRuntimeCompensationResult(
            status: restored ? .completed : .degraded,
            restoredSharingCount: 0, restoredPreviewCount: 0,
            failedRestoreCount: restored ? 0 : 1, unrestoredHostIDs: restored ? [] : [id],
            virtualDisplayCommandOutcome: restored ? .succeeded : .failed,
            failureReason: restored ? nil : "host_recovery_failed"
        )
        guard restored else { return host }
        let primary = await restorePreferredPrimary(after: id, transactionID: transactionID)
        return mergingCompensation(host, with: primary)
    }
}
