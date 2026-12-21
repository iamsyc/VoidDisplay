@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
@testable import VoidDisplayFoundation
import Foundation
import Testing
import VoidDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct VirtualDisplayControllerLifecycleTests {
    @Test(arguments: [true, false])
    func deletionOnlyRemovesTargetOnSuccess(_ succeeds: Bool) async throws {
        let facade = MockVirtualDisplayFacade()
        let config = sampleConfig(serial: 2)
        let other = sampleConfig(serial: 3)
        facade.currentDisplayConfigs = [config, other]
        if !succeeds { facade.destroyDisplayError = VirtualDisplayOperationError.creationFailed }
        let controller = makeController(virtualDisplayFacade: facade)
        if succeeds {
            try await controller.deleteVirtualDisplay(configId: config.id)
        } else {
            let failure = await #expect(throws: VirtualDisplayDeleteCommandFailure.self) {
                try await controller.deleteVirtualDisplay(configId: config.id)
            }
            #expect(failure?.errorDescription?.isEmpty == false)
        }
        #expect(facade.destroyDisplayByConfigCallCount == 1)
        #expect(facade.destroyedConfigIDs == [config.id])
        #expect(controller.displayConfigs == (succeeds ? [other] : [config, other]))
    }

    @Test func pendingRemovalConfirmationDoesNotDeleteOrRecordACommandFailure() async {
        let facade = MockVirtualDisplayFacade()
        let config = sampleConfig(serial: 3)
        facade.currentDisplayConfigs = [config]
        let controller = VirtualDisplayController(
            virtualDisplayFacade: facade,
            runtimeExecutors: testVirtualDisplayRuntimeExecutors(facade: facade, delete: { _ in
                throw VirtualDisplayInterruption.awaitingConfirmation
            }),
            appliedBadgeDisplayDuration: .seconds(0.1)
        )
        await #expect(throws: VirtualDisplayInterruption.awaitingConfirmation) {
            try await controller.deleteVirtualDisplay(configId: config.id)
        }
        #expect(facade.destroyDisplayByConfigCallCount == 0)
        #expect(controller.displayConfigs == [config])
        #expect(controller.persistenceAlert == nil)
    }

    @Test func acknowledgeRestoreFailuresCallsControllerClear() {
        let facade = MockVirtualDisplayFacade()
        facade.currentRestoreFailures = [.init(id: UUID(), name: "VD", serialNum: 11, message: "Failed")]
        let controller = makeController(virtualDisplayFacade: facade)
        #expect(controller.restoreFailures == facade.currentRestoreFailures)
        controller.clearRestoreFailures()
        #expect(controller.restoreFailures.isEmpty)
        #expect(facade.clearRestoreFailuresCallCount == 1)
    }

    @Test(arguments: [true, false])
    func pendingCommandPublishesStateAfterReadbackAndPreservesPreference(_ enable: Bool) async throws {
        let facade = MockVirtualDisplayFacade()
        var config = sampleConfig(serial: 10)
        config.restoreOnLogin = !enable
        facade.currentDisplayConfigs = [config]
        if !enable { facade.currentRunningConfigIds = [config.id] }
        let gate = TestEventGate("set running")
        defer { gate.cancel() }
        let controller = VirtualDisplayController(
            virtualDisplayFacade: facade,
            runtimeExecutors: testVirtualDisplayRuntimeExecutors(facade: facade, setRunning: { id, enabled, _ in
                try await gate.pause()
                if enabled { _ = try await facade.enableRuntimeDisplay(id) }
                else { _ = try await facade.disableRuntimeDisplayByConfig(id) }
            }),
            appliedBadgeDisplayDuration: .seconds(0.1)
        )
        let op = Task {
            try await gate.observing { try await controller.setVirtualDisplayRunning(configId: config.id, enabled: enable) }
        }
        defer { op.cancel() }
        try await gate.waitForEntry()
        #expect(controller.runningConfigIds.contains(config.id) == !enable)
        #expect(gate.release())
        try await op.value
        #expect(gate.waiterCount == 0)
        #expect(controller.runningConfigIds.contains(config.id) == enable)
        #expect(facade.enableRuntimeDisplayConfigIDs == (enable ? [config.id] : []))
        #expect(facade.disableRuntimeDisplayByConfigIDs == (enable ? [] : [config.id]))
        #expect(controller.displayConfigs == [config])
        #expect(facade.setRestoreOnLoginCallCount == 0)
    }

    @Test func driverFailureBeforeEntryIsReportedWithoutAdvancingTheClock() async throws {
        let facade = MockVirtualDisplayFacade()
        let config = sampleConfig(serial: 11)
        facade.currentDisplayConfigs = [config]
        let clock = ManualTestClock()
        let gate = TestEventGate("enable", clock: clock)
        let controller = VirtualDisplayController(
            virtualDisplayFacade: facade,
            runtimeExecutors: testVirtualDisplayRuntimeExecutors(facade: facade, setRunning: { _, _, _ in
                throw VirtualDisplayOperationError.creationFailed
            }),
            appliedBadgeDisplayDuration: .seconds(0.1)
        )
        var returned = 0
        let task = Task {
            defer { returned += 1 }
            try await gate.observing { try await controller.setVirtualDisplayRunning(configId: config.id, enabled: true) }
        }
        let observer = Task {
            defer { returned += 1 }
            try await gate.waitForEntry()
        }
        defer { gate.cancel(); observer.cancel(); task.cancel() }
        try #require(await waitUntil { returned == 2 }, "Driver failure must wake the observer without advancing manual time")
        await #expect(throws: VirtualDisplayOperationError.self) { try await observer.value }
        await #expect(throws: VirtualDisplayOperationError.self) { try await task.value }
        #expect(gate.waiterCount == 0)
        #expect(clock.pendingSleepCount == 0)
    }

    @Test(arguments: [true, false])
    func failedCommandReportsTheErrorAndRetainsActualState(_ enable: Bool) async {
        let facade = MockVirtualDisplayFacade()
        let config = sampleConfig(serial: 12)
        facade.currentDisplayConfigs = [config]
        if !enable { facade.currentRunningConfigIds = [config.id] }
        facade.enableRuntimeDisplayError = VirtualDisplayOperationError.creationFailed
        facade.disableRuntimeDisplayByConfigError = VirtualDisplayOperationError.teardownTimedOut
        let controller = makeController(virtualDisplayFacade: facade)
        let failure = await #expect(throws: VirtualDisplayOperationError.self) {
            try await controller.setVirtualDisplayRunning(configId: config.id, enabled: enable)
        }
        let expected: VirtualDisplayOperationError = enable ? .creationFailed : .teardownTimedOut
        #expect(failure?.errorDescription == expected.errorDescription)
        #expect(controller.runningConfigIds.contains(config.id) == !enable)
        #expect(facade.enableRuntimeDisplayConfigIDs == (enable ? [config.id] : []))
        #expect(facade.disableRuntimeDisplayByConfigIDs == (enable ? [] : [config.id]))
        #expect(facade.setRestoreOnLoginCallCount == 0)
    }

    private func makeController(virtualDisplayFacade: MockVirtualDisplayFacade) -> VirtualDisplayController {
        VirtualDisplayController(
            virtualDisplayFacade: virtualDisplayFacade,
            runtimeExecutors: testVirtualDisplayRuntimeExecutors(facade: virtualDisplayFacade),
            appliedBadgeDisplayDuration: .seconds(0.1)
        )
    }

    private func sampleConfig(serial: UInt32) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            displayName: "Test \(serial)",
            serialNum: serial,
            physicalWidth: 600,
            physicalHeight: 340,
            modes: [
                .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)
            ],
            restoreOnLogin: false
        )
    }
}
