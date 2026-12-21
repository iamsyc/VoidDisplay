@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplayTestingSupport
import Foundation
import Testing
import VoidDisplayTestingSupport

@MainActor
struct DisplayTeardownCoordinatorTests {

    @Test func waitForManagedDisplayOfflineReturnsTrueImmediatelyWhenAlreadyOffline() async {
        let clock = TestVirtualDisplayClock()
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { _ in false },
            isReconfigurationMonitorAvailable: true,
            clock: clock
        )

        let result = await coordinator.waitForManagedDisplayOffline(
            serialNum: 42,
            timeout: 0.2
        )

        #expect(result)
    }

    @Test func waitForTeardownSettlementTerminationObservedEarlyDoesNotPretendOffline() async throws {
        let configID = UUID()
        let generation: UInt64 = 11
        let timer = ManualTestClock()
        let clock = TestVirtualDisplayClock(manual: timer)
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { _ in true },
            isReconfigurationMonitorAvailable: true,
            clock: clock
        )
        coordinator.setRuntimeGenerationProvider { id in
            id == configID ? generation : nil
        }

        var completed = false
        let task = Task { @MainActor in
            defer { completed = true }
            return await coordinator.waitForTeardownSettlement(
                configId: configID,
                expectedGeneration: generation,
                serialNum: 99,
                terminationTimeout: 2.0,
                offlineTimeout: 2.0
            )
        }

        defer {
            task.cancel()
            coordinator.cancelAllTerminationWaiters()
            coordinator.cancelAllOfflineWaiters()
        }
        try #require(await waitUntil { completed || timer.pendingSleepCount == 2 })
        try #require(!completed)
        coordinator.observeTermination(configId: configID, generation: generation)
        try #require(await waitUntil { completed || timer.pendingSleepCount == 1 })
        try #require(!completed)
        timer.advance(by: .seconds(2))

        try #require(await waitUntil { completed }, "Settlement did not finish after the offline deadline, pending sleeps: \(timer.pendingSleepCount)")
        let settlement = await task.value
        #expect(settlement.terminationObserved)
        #expect(settlement.offlineConfirmed == false)
        #expect(timer.pendingSleepCount == 0)
    }

    @Test func waitForTeardownSettlementOfflineConfirmedEarlyReturnsWithoutTermination() async throws {
        let configID = UUID()
        let generation: UInt64 = 21
        let serial: UInt32 = 123
        var onlineSerials: Set<UInt32> = [serial]
        let timer = ManualTestClock()
        let clock = TestVirtualDisplayClock(manual: timer)
        let coordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { queriedSerial in
                onlineSerials.contains(queriedSerial)
            },
            isReconfigurationMonitorAvailable: true,
            clock: clock
        )
        coordinator.setRuntimeGenerationProvider { id in
            id == configID ? generation : nil
        }

        var completed = false
        let task = Task { @MainActor in
            defer { completed = true }
            return await coordinator.waitForTeardownSettlement(
                configId: configID,
                expectedGeneration: generation,
                serialNum: serial,
                terminationTimeout: 2.0,
                offlineTimeout: 2.0
            )
        }

        defer {
            task.cancel()
            coordinator.cancelAllTerminationWaiters()
            coordinator.cancelAllOfflineWaiters()
        }
        try #require(await waitUntil { completed || timer.pendingSleepCount == 2 })
        try #require(!completed)
        onlineSerials.remove(serial)
        coordinator.completeOfflineWaitersIfPossible()

        try #require(await waitUntil { completed }, "Offline callback did not finish settlement, pending sleeps: \(timer.pendingSleepCount)")
        let settlement = await task.value
        #expect(settlement.terminationObserved == false)
        #expect(settlement.offlineConfirmed)
        #expect(timer.pendingSleepCount == 0)
    }
}
