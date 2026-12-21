@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplayTestingSupport
import Foundation
import Testing
import VoidDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct DisplayTeardownCoordinatorOfflineWaitTests {

    @Test
    func waitForOfflineFallsBackToPollingWhenMonitorUnavailable() async throws {
        let state = ManagedOnlineState(isOnline: true)
        let timer = ManualTestClock()
        let clock = TestVirtualDisplayClock(manual: timer)
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { _ in state.isOnline },
            isReconfigurationMonitorAvailable: false,
            clock: clock
        )

        var completed = false
        let task = Task {
            defer { completed = true }
            return await coordinator.waitForManagedDisplayOffline(serialNum: 42, timeout: 1.2)
        }
        defer { task.cancel() }
        try #require(await waitUntil { completed || timer.pendingSleepCount == 1 })
        try #require(!completed)
        state.isOnline = false
        timer.advance(by: .milliseconds(100))
        try #require(await waitUntil { completed }, "Offline poll did not finish after 100 ms of manual time, pending sleeps: \(timer.pendingSleepCount)")
        #expect(await task.value)
        #expect(timer.pendingSleepCount == 0)
    }

    @Test
    func waitForOfflineUsesFinalRecheckWhenCallbackDoesNotArrive() async throws {
        let state = ManagedOnlineState(isOnline: true)
        let timer = ManualTestClock()
        let clock = TestVirtualDisplayClock(manual: timer)
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { _ in state.isOnline },
            isReconfigurationMonitorAvailable: true,
            clock: clock
        )

        var completed = false
        let task = Task {
            defer { completed = true }
            return await coordinator.waitForManagedDisplayOffline(serialNum: 99, timeout: 0.2)
        }
        defer {
            task.cancel()
            coordinator.cancelAllOfflineWaiters()
        }
        try #require(await waitUntil { completed || timer.pendingSleepCount == 1 })
        try #require(!completed)
        state.isOnline = false
        timer.advance(by: .milliseconds(200))
        try #require(await waitUntil { completed }, "Final offline check did not finish at the manual deadline, pending sleeps: \(timer.pendingSleepCount)")
        #expect(await task.value)
        #expect(timer.pendingSleepCount == 0)
    }

    @Test
    func waitForOfflineReturnsFalseWhenStillOnlineAtTimeout() async {
        let state = ManagedOnlineState(isOnline: true)
        let clock = TestVirtualDisplayClock()
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { _ in state.isOnline },
            isReconfigurationMonitorAvailable: true,
            clock: clock
        )

        let result = await coordinator.waitForManagedDisplayOffline(
            serialNum: 7,
            timeout: 0.08
        )

        #expect(result == false)
    }
}

@MainActor
private final class ManagedOnlineState {
    var isOnline: Bool

    init(isOnline: Bool) {
        self.isOnline = isOnline
    }
}
