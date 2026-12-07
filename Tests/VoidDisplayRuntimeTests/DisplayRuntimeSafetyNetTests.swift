import Foundation
import Testing
@testable import VoidDisplayRuntime

@MainActor
struct DisplayRuntimeSafetyNetTests {
    @Test func confirmKeepsOnceAndClearsStateBeforeCallback() async throws {
        let runtime = DisplayRuntime()
        var keeps = 0
        runtime.beginSafetyNet(title: "Mode", onKeep: {
            #expect(runtime.activeSafetyNet == nil)
            keeps += 1
        }, onRevert: { _ in Issue.record("Confirmed change reverted") })
        let state = try #require(runtime.activeSafetyNet)
        #expect(state.title == "Mode")
        #expect(state.remainingSeconds == 15)
        #expect(state.totalSeconds == 15)
        let task = try #require(runtime.safetyNetTask)
        runtime.confirmSafetyNet()
        runtime.confirmSafetyNet()
        await task.value
        #expect(keeps == 1)
        #expect(task.isCancelled)
    }

    @Test func manualRevertRunsOnceAndReportsNoTimeout() async {
        let runtime = DisplayRuntime()
        var reverts: [Bool] = []
        runtime.beginSafetyNet(title: "Mirror", onKeep: { Issue.record("Reverted change kept") }) { timedOut in
            #expect(runtime.activeSafetyNet == nil)
            reverts.append(timedOut)
        }
        await runtime.revertSafetyNet()
        await runtime.revertSafetyNet()
        #expect(reverts == [false])
    }

    @Test func replacementCancelsOldTimerAndNewTimerRevertsOnTimeout() async throws {
        let runtime = DisplayRuntime()
        var reverts: [Bool] = []
        runtime.beginSafetyNet(title: "First") { _ in Issue.record("Replaced timer fired") }
        let previous = try #require(runtime.safetyNetTask)
        let firstID = try #require(runtime.activeSafetyNet?.id)
        runtime.beginSafetyNet(title: "Second", durationSeconds: 3, tickNanoseconds: 1_000_000) { timedOut in
            #expect(runtime.activeSafetyNet == nil)
            #expect(!Task.isCancelled)
            reverts.append(timedOut)
        }
        #expect(runtime.activeSafetyNet?.id != firstID)
        #expect(runtime.activeSafetyNet?.remainingSeconds == 3)
        let current = try #require(runtime.safetyNetTask)
        await previous.value
        await current.value
        #expect(previous.isCancelled)
        #expect(reverts == [true])
        #expect(runtime.safetyNetTask == nil)
    }

    @Test func headlessLockoutCountsOnlyRunningUserDisplays() {
        let user = UUID()
        let companion = UUID()
        let catalog = FakeCatalogProvider()
        let virtual = FakeVirtualDisplayProvider(snapshot: .empty)
        let runtime = DisplayRuntime(catalogProvider: catalog, virtualDisplayProvider: virtual)
        #expect(!runtime.requiresHeadlessLockoutConfirmation(for: user))
        virtual.setSnapshot(.init(
            runningConfigIDs: [user, companion], configStoreHasLoadFailure: false, configStoreHasDiagnostics: false,
            managedDisplays: [
                .init(configID: user, serialNumber: 1, displayID: 80, isLiveRuntime: true),
                .init(configID: companion, serialNumber: 900_000, displayID: 81, isLiveRuntime: true, isCompanion: true)
            ], configs: [], restoreFailureConfigIDs: []
        ))
        catalog.setSnapshot(catalogSnapshot(displayIDs: [80, 81], mainDisplayID: 80))
        #expect(runtime.requiresHeadlessLockoutConfirmation(for: user))
        #expect(!runtime.requiresHeadlessLockoutConfirmation(for: companion))
        catalog.setSnapshot(catalogSnapshot(displayIDs: [80, 81, 82], mainDisplayID: 82))
        #expect(!runtime.requiresHeadlessLockoutConfirmation(for: user))
        catalog.setSnapshot(.empty)
        virtual.setSnapshot(virtualDisplaySnapshot(configs: [(user, 1, 80), (UUID(), 2, 83)]))
        #expect(!runtime.requiresHeadlessLockoutConfirmation(for: user))
    }
}
