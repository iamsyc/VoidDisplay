@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
@testable import VoidDisplayFoundation
import Foundation
import Testing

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
        let gate = AsyncGate()
        let started = AsyncGate()
        let controller = VirtualDisplayController(
            virtualDisplayFacade: facade,
            runtimeExecutors: testVirtualDisplayRuntimeExecutors(facade: facade, setRunning: { id, enabled, _ in
                started.open()
                await gate.wait()
                if enabled { _ = try await facade.enableRuntimeDisplay(id) }
                else { _ = try await facade.disableRuntimeDisplayByConfig(id) }
            }),
            appliedBadgeDisplayDuration: .seconds(0.1)
        )
        let op = Task { try await controller.setVirtualDisplayRunning(configId: config.id, enabled: enable) }
        await started.wait()
        #expect(controller.runningConfigIds.contains(config.id) == !enable)
        gate.open()
        try await op.value
        #expect(controller.runningConfigIds.contains(config.id) == enable)
        #expect(facade.enableRuntimeDisplayConfigIDs == (enable ? [config.id] : []))
        #expect(facade.disableRuntimeDisplayByConfigIDs == (enable ? [] : [config.id]))
        #expect(controller.displayConfigs == [config])
        #expect(facade.setRestoreOnLoginCallCount == 0)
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

@MainActor
private final class AsyncGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}
