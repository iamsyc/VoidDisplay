import Foundation

@MainActor
extension DisplayRuntime {
    /// Waiting is part of the active transaction. Only a decision or expiration resumes its owner.
    func awaitTrial(
        transactionID: DisplayRuntimeTransactionID,
        target: DisplayRuntimePrimaryTarget,
        kind: DisplayRuntimeTransactionKind
    ) async -> Bool {
        await appendPhase(.awaitingTrial, transactionID: transactionID)
        guard !isTerminating, !changeInvalidated else { return false }
        let seconds = 15
        let deadline = trialClock.now().advanced(by: .seconds(seconds))
        let id = transactionID.rawValue
        let keep: Bool = await withCheckedContinuation { continuation in
            trialDeadline = deadline
            trialContinuation = continuation
            publishSafetyNet(.init(
                id: id, target: target, kind: kind, phase: .awaitingTrial,
                remainingSeconds: seconds, totalSeconds: seconds
            ))
            safetyNetTask = Task { [weak self, trialClock] in
                while let state = self?.activeSafetyNet, state.id == id, state.phase == .awaitingTrial {
                    let next = deadline.advanced(by: .seconds(1 - state.remainingSeconds))
                    do {
                        try await trialClock.sleepUntil(next)
                    } catch { return }
                    guard !Task.isCancelled else { return }
                    let delta = trialClock.now().duration(to: deadline)
                    if delta <= .zero {
                        self?.decideTrial(id: id, keep: false)
                        return
                    }
                    let parts = delta.components
                    var updated = state
                    updated.remainingSeconds = Int(parts.seconds) + (parts.attoseconds == 0 ? 0 : 1)
                    self?.publishSafetyNet(updated)
                }
            }
        }
        await appendPhase(keep ? .committing : .reverting, transactionID: transactionID)
        return keep
    }

    package func decideTrial(id: UUID, keep: Bool) {
        guard var state = activeSafetyNet, state.id == id, state.phase == .awaitingTrial,
              let deadline = trialDeadline, let continuation = trialContinuation else { return }
        let expired = trialClock.now() >= deadline
        let accept = keep && !expired && !isTerminating && !changeInvalidated
        trialContinuation = nil
        trialDeadline = nil
        safetyNetTask?.cancel()
        safetyNetTask = nil
        state.phase = accept ? .committing : .reverting
        if expired { state.remainingSeconds = 0 }
        publishSafetyNet(state)
        continuation.resume(returning: accept)
    }

    /// A disconnect must reach a suspended trial immediately, not wait at the tail of its own queue.
    package func invalidateConnection(_ connectionID: UUID) {
        guard activeChangeTarget == .physical(connectionID) else { return }
        changeInvalidated = true
        if let id = activeSafetyNet?.id { decideTrial(id: id, keep: false) }
    }

    package func prepareForTermination() async {
        isTerminating = true
        cancelStartupRestore()
        if let id = activeSafetyNet?.id { decideTrial(id: id, keep: false) }
        if let confirmation = pendingRemovalConfirmation {
            publishRemovalConfirmation(nil)
            await cancelRemoval(confirmation)
        }
        await virtualDisplayTransactionQueueTail?.value
    }
}
