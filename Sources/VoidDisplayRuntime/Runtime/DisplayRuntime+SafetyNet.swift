import Foundation

extension DisplayRuntime {
    package func beginSafetyNet(
        title: String,
        durationSeconds: Int = 15,
        tickNanoseconds: UInt64 = 1_000_000_000,
        onKeep: @escaping @MainActor () -> Void = {},
        onRevert: @escaping @MainActor (Bool) async -> Void
    ) {
        safetyNetTask?.cancel()
        let id = UUID()
        let duration = max(0, durationSeconds)
        var countdown = DisplayRuntimeSafetyNetState(id: id, title: title, remainingSeconds: duration, totalSeconds: duration)
        publishSafetyNet(countdown)
        safetyNetKeep = onKeep
        safetyNetRevert = onRevert
        safetyNetTask = Task { [weak self] in
            for remaining in (0..<duration).reversed() {
                do {
                    try await Task.sleep(nanoseconds: tickNanoseconds)
                } catch { return }
                guard self?.activeSafetyNet?.id == id else { return }
                countdown.remainingSeconds = remaining
                self?.publishSafetyNet(countdown)
            }
            guard let self, activeSafetyNet?.id == id else { return }
            // The timeout handler may suspend. Keep its task uncancelled.
            safetyNetTask = nil
            await finishRevert(timedOut: true)
        }
    }

    package func confirmSafetyNet() {
        let keep = safetyNetKeep
        clearSafetyNet()
        keep?()
    }

    package func revertSafetyNet() async {
        await finishRevert(timedOut: false)
    }

    private func finishRevert(timedOut: Bool) async {
        let revert = safetyNetRevert
        clearSafetyNet()
        await revert?(timedOut)
    }

    private func clearSafetyNet() {
        safetyNetTask?.cancel()
        safetyNetTask = nil
        publishSafetyNet(nil)
        safetyNetKeep = nil
        safetyNetRevert = nil
    }

    package func requiresHeadlessLockoutConfirmation(for configID: UUID) -> Bool {
        let snapshot = makeSnapshot()
        guard snapshot.isHeadlessEnvironment else { return false }
        let companions = snapshot.virtualDisplay.managedDisplays.filter(\.isCompanion).map(\.configID)
        return Set(snapshot.virtualDisplay.runningConfigIDs).subtracting(companions) == [configID]
    }
}
