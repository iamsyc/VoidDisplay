import VoidDisplayTestingSupport
import VoidDisplayCapabilities
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport
@testable import VoidDisplayFoundation
import CoreGraphics
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct VirtualDisplayRuntimeTrackerTests {
    @Test func lateExitAfterRecreatingOneOfTwoIdenticalOutputsPreservesBoth() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let a = makeConfig(serial: 14)
        let b = makeConfig(serial: 15)
        let first = try await tracker.createRuntimeDisplay(from: a)
        let staleExit = try #require(driver.latestTerminationHandler)
        let peer = try await tracker.createRuntimeDisplay(from: b)
        tracker.clearRuntimeTracking(configId: a.id, keepGeneration: true)
        let replacement = try await tracker.createRuntimeDisplay(from: a)
        staleExit()
        #expect(a.id != b.id && a.serialNum != b.serialNum && a.modes == b.modes)
        #expect(first.generation != replacement.generation && first.displayID != replacement.displayID)
        #expect(tracker.runningConfigIDs() == [a.id, b.id])
        #expect(tracker.runtimeGeneration(for: a.id) == replacement.generation)
        #expect(tracker.runtimeDisplayID(for: a.id) == replacement.displayID)
        #expect(tracker.runtimeGeneration(for: b.id) == peer.generation)
        #expect(tracker.runtimeDisplayID(for: b.id) == peer.displayID)
        #expect(tracker.activeConfig(for: a.id) == a && tracker.activeConfig(for: b.id) == b)
    }

    @Test func automaticDensityUsesDescriptorPixelsAndStrictThreshold() throws {
        var config = makeConfig(serial: 11)
        config.rendering = .init(colorMode: .displayP3, automaticHiDPI: true)
        config.modes = [.init(width: 1200, height: 800, refreshRate: 60, enableHiDPI: false)]
        for (w, h, expected) in [(384, 256, false), (381, 254, false), (378, 252, true)] {
            config.physicalWidth = w
            config.physicalHeight = h
            #expect(config.effectiveModes[0].enableHiDPI == expected)
            #expect(config.maxPixelDimensions.width == 2400)
            #expect(config.maxPixelDimensions.height == 1600)
        }
        config.modes.append(.init(width: 5120, height: 2880, refreshRate: 60, enableHiDPI: true))
        #expect(config.maxPixelDimensions.width == 5120)
        #expect(config.effectiveModes.map(\.enableHiDPI) == [true, false])
        #expect(config.modes.map(\.enableHiDPI) == [false, true])
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(VirtualDisplayConfig.self, from: data) == config)
    }

    @Test func liveEditUsesActiveDescriptorAndKeepsIdentity() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        var config = makeConfig(serial: 99)
        config.rendering.colorMode = .hdr
        let record = try await tracker.createRuntimeDisplay(from: config)
        let handle = try #require(driver.lastHandle)
        config.modes[0].refreshRate = 30
        let updated = try await tracker.updateModesIfPossible(from: config)
        #expect(updated)
        #expect(handle.descriptor.modes[0].refreshRate == 30)
        #expect(tracker.runtimeGeneration(for: config.id) == record.generation)
        #expect(tracker.runtimeDisplayID(for: config.id) == record.displayID)
        config.rendering.colorMode = .displayP3
        let changedColor = try await tracker.updateModesIfPossible(from: config)
        #expect(!changedColor)
        #expect(tracker.isHDRDisplay(record.displayID))
        config.rendering.colorMode = .hdr
        config.modes[0].enableHiDPI = true
        let enlarged = try await tracker.updateModesIfPossible(from: config)
        #expect(!enlarged)
        #expect(driver.createCallCount == 1)
    }

    @Test func verificationFailureIsPropagatedWithoutStartingAnotherHost() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        var config = makeConfig(serial: 23)
        _ = try await tracker.createRuntimeDisplay(from: config)
        let handle = try #require(driver.lastHandle)
        handle.beforeUpdate = { throw VirtualDisplayOperationError.creationFailed }
        config.modes[0].refreshRate = 30
        await #expect(throws: VirtualDisplayOperationError.self) {
            try await tracker.updateModesIfPossible(from: config)
        }
        #expect(driver.createCallCount == 1)
        #expect(handle.descriptor.modes[0].refreshRate == 60)
    }

    @Test(arguments: [false, true])
    func modeBoundsAgreeAcrossCreationPersistenceAndRuntime(reverse: Bool) async throws {
        let scenarios: [([VirtualDisplayConfig.ModeConfig], UInt32, UInt32)] = [
            ([.init(width: 5120, height: 2880, refreshRate: 60, enableHiDPI: false),
              .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)], 5120, 2880),
            ([.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false),
              .init(width: 1080, height: 1920, refreshRate: 60, enableHiDPI: false)], 1920, 1920),
            ([.init(width: 3000, height: 1000, refreshRate: 60, enableHiDPI: false),
              .init(width: 1000, height: 2000, refreshRate: 60, enableHiDPI: true)], 3000, 4000),
            ([.init(width: 4096, height: 4096, refreshRate: 60, enableHiDPI: true)], 8192, 8192)
        ]
        let files = TestPersistence()
        defer { withExtendedLifetime(files) {} }
        let context = files.context
        let root = context.appSupportRootURL
        let store = VirtualDisplayStore(persistenceContext: context, storeURL: root.appendingPathComponent("displays.json"))
        for (modes, width, height) in scenarios {
            var config = makeConfig(serial: 97)
            config.modes = reverse ? Array(modes.reversed()) : modes
            let creationBounds = DisplayModePolicy.maxPixelDimensions(for: config.resolutionModes)
            #expect(creationBounds == .resolved(width: width, height: height))
            #expect(config.maxPixelDimensions.width == width)
            #expect(config.maxPixelDimensions.height == height)
            try store.save(.init(configs: [config]))
            let loaded = try #require(store.load().configs.first)
            #expect(loaded == config)
            guard case .resolved(let creationWidth, let creationHeight) = creationBounds else { continue }
            for useCreationDimensions in [false, true] {
                let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
                let tracker = makeTracker(runtimeDriver: driver)
                _ = try await tracker.createRuntimeDisplay(
                    from: loaded, maxPixels: useCreationDimensions ? (creationWidth, creationHeight) : nil
                )
                #expect(driver.createdDescriptors.first?.maximumPixelDimensions == .init(width: width, height: height))
            }
        }
    }

    @Test func pendingCreationReservesSerialNumber() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 91)
        let gate = TestEventGate("create")
        defer { gate.cancel() }
        driver.beforeReturning = { try await gate.pauseIgnoringCancellation() }
        let task = Task { try await gate.observing { try await tracker.createRuntimeDisplay(from: config) } }
        try await gate.waitForEntry()
        #expect(tracker.activeSerialNumbers.contains(91))
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await tracker.createRuntimeDisplay(from: makeConfig(serial: 91))
        }
        #expect(driver.createCallCount == 1)
        #expect(gate.release())
        _ = try await task.value
    }

    @Test func clearingPendingCreationRejectsLateReadyHandle() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 92)
        let gate = TestEventGate("create")
        defer { gate.cancel() }
        driver.beforeReturning = { try await gate.pauseIgnoringCancellation() }
        let task = Task { try await gate.observing { try await tracker.createRuntimeDisplay(from: config) } }
        try await gate.waitForEntry()
        tracker.clearRuntimeTracking(configId: config.id, keepGeneration: false)
        #expect(gate.release())
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!tracker.hasActiveRuntimeDisplay(configId: config.id))
        #expect(!tracker.isVirtualDisplayRunning(configId: config.id))
        #expect(tracker.runtimeGeneration(for: config.id) == nil)
        #expect(tracker.activeSerialNumbers.isEmpty)
    }

    @Test func cancellingPendingCreationKeepsGenerationUntilTerminationArrives() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 94)
        let gate = TestEventGate("create")
        defer { gate.cancel() }
        driver.beforeReturning = { try await gate.pauseIgnoringCancellation() }
        let task = Task { try await gate.observing { try await tracker.createRuntimeDisplay(from: config) } }
        try await gate.waitForEntry()
        let generation = tracker.runtimeGeneration(for: config.id)
        tracker.clearRuntimeTracking(configId: config.id, keepGeneration: true)
        #expect(gate.release())
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(generation != nil)
        #expect(tracker.runtimeGeneration(for: config.id) == generation)
        driver.triggerTermination(for: config.id)
        #expect(tracker.runtimeGeneration(for: config.id) == nil)
    }

    @Test func resetWhileCreatingCannotOverwriteReplacementRuntime() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 95)
        let gate = TestEventGate("create")
        defer { gate.cancel() }
        driver.beforeReturning = { try await gate.pauseIgnoringCancellation() }
        let oldTask = Task { try await gate.observing { try await tracker.createRuntimeDisplay(from: config) } }
        try await gate.waitForEntry()
        tracker.resetAll()
        driver.beforeReturning = nil
        let replacement = try await tracker.createRuntimeDisplay(from: config)
        #expect(gate.release())
        await #expect(throws: CancellationError.self) { _ = try await oldTask.value }
        #expect(tracker.runtimeGeneration(for: config.id) == replacement.generation)
        #expect(tracker.runtimeDisplayID(for: config.id) == replacement.displayID)
        #expect(tracker.isVirtualDisplayRunning(configId: config.id))
    }

    @Test func configRemovedDuringCreateReleasesReadyRuntime() async {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 96)
        var available = true
        driver.beforeReturning = { available = false }
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await tracker.createRuntimeDisplayWithRetries(from: config, terminationConfirmed: true) { available }
        }
        #expect(!tracker.hasActiveRuntimeDisplay(configId: config.id))
        #expect(tracker.runningConfigIDs().isEmpty)
    }

    @Test func terminationBeforeReadyCannotCommitDeadRuntime() async {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 93)
        driver.beforeReturning = { [weak driver] in driver?.triggerTermination(for: config.id) }
        await #expect(throws: VirtualDisplayOperationError.self) {
            _ = try await tracker.createRuntimeDisplay(from: config)
        }
        #expect(!tracker.hasActiveRuntimeDisplay(configId: config.id))
        #expect(tracker.runtimeGeneration(for: config.id) == nil)
    }

    @Test
    func createRuntimeDisplayUsesDriverAndReturnsRecord() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(
            scriptedResults: [.success(serialNum: 22, displayID: 920)]
        )
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 22)

        let record = try await tracker.createRuntimeDisplay(from: config)

        #expect(record.configId == config.id)
        #expect(record.serialNum == 22)
        #expect(record.displayID == 920)
        #expect(record.generation == 1)
        #expect(tracker.isVirtualDisplayRunning(configId: config.id))
        #expect(tracker.runtimeGeneration(for: config.id) == 1)
        #expect(tracker.runtimeDisplayID(for: config.id) == 920)
        #expect(tracker.activeSerialNumbers == [22])
        #expect(driver.createdDescriptors == [
            VirtualDisplayRuntimeDescriptor(
                name: "Managed 22",
                serialNumber: 22,
                physicalSize: CGSize(width: 300, height: 200),
                maximumPixelDimensions: .init(width: 1920, height: 1080),
                modes: [.init(width: 1920, height: 1080, refreshRate: 60, isHiDPI: false)]
            )
        ])
    }

    @Test
    func createRuntimeDisplayWithRetriesRetriesCreationFailedThenSucceeds() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(
            scriptedResults: [
                .failure(VirtualDisplayOperationError.creationFailed),
                .success(serialNum: 33, displayID: 933)
            ]
        )
        let clock = TestVirtualDisplayClock()
        let tracker = makeTracker(runtimeDriver: driver, clock: clock)
        let config = makeConfig(serial: 33)

        let record = try await tracker.createRuntimeDisplayWithRetries(
            from: config,
            terminationConfirmed: false,
            configIsAvailable: { true }
        )

        #expect(record.displayID == 933)
        #expect(driver.createCallCount == 2)
        #expect(clock.now() == 0.2)
    }

    @Test(arguments: [false, true])
    func hostExitBeforeCreationCompletesStillRetries(returnsReady: Bool) async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(scriptedResults: [])
        let clock = TestVirtualDisplayClock()
        let tracker = makeTracker(runtimeDriver: driver, clock: clock)
        let config = makeConfig(serial: 96)
        driver.beforeReturning = { [weak driver] in
            guard let driver, driver.createCallCount == 1 else { return }
            driver.triggerTermination(for: config.id)
            // The production driver preserves explicit cancellation when its pipe closes.
            try Task.checkCancellation()
            if !returnsReady { throw VirtualDisplayOperationError.creationFailed }
        }

        let record = try await tracker.createRuntimeDisplayWithRetries(
            from: config, terminationConfirmed: true, configIsAvailable: { true }
        )

        #expect(driver.createCallCount == 2)
        #expect(tracker.runtimeDisplayID(for: config.id) == record.displayID)
        #expect(tracker.isVirtualDisplayRunning(configId: config.id))
        #expect(clock.now() == 0.15)
    }

    @Test
    func createRuntimeDisplayWithRetriesDoesNotRetryNonCreationFailure() async {
        let driver = FakeVirtualDisplayRuntimeDriver(
            scriptedResults: [
                .failure(VirtualDisplayOperationError.invalidConfiguration("bad-mode"))
            ]
        )
        let clock = TestVirtualDisplayClock()
        let tracker = makeTracker(runtimeDriver: driver, clock: clock)
        let config = makeConfig(serial: 44)

        do {
            let record = try await tracker.createRuntimeDisplayWithRetries(
                from: config,
                terminationConfirmed: false,
                configIsAvailable: { true }
            )
            Issue.record("Expected invalidConfiguration error, got \(record).")
        } catch let error as VirtualDisplayOperationError {
            guard case .invalidConfiguration = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        #expect(driver.createCallCount == 1)
        #expect(clock.now() == 0)
    }

    @Test
    func terminationCallbackClearsRuntimeState() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(
            scriptedResults: [.success(serialNum: 55, displayID: 955)]
        )
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 55)
        _ = try await tracker.createRuntimeDisplay(from: config)

        driver.triggerTermination(for: config.id)

        #expect(tracker.isVirtualDisplayRunning(configId: config.id) == false)
        #expect(tracker.runtimeGeneration(for: config.id) == nil)
        #expect(tracker.runtimeDisplayID(for: config.id) == nil)
    }

    @Test
    func staleTerminationCallbackIsIgnoredWhenGenerationAdvanced() async throws {
        let driver = FakeVirtualDisplayRuntimeDriver(
            scriptedResults: [.success(serialNum: 66, displayID: 966)]
        )
        let tracker = makeTracker(runtimeDriver: driver)
        let config = makeConfig(serial: 66)
        _ = try await tracker.createRuntimeDisplay(from: config)
        tracker.clearRuntimeTracking(configId: config.id, keepGeneration: true)
        tracker.markConfigRunning(configId: config.id, generation: 2, runtimeDisplayID: 777)

        driver.triggerTermination(for: config.id)

        #expect(tracker.isVirtualDisplayRunning(configId: config.id))
        #expect(tracker.runtimeGeneration(for: config.id) == 2)
        #expect(tracker.runtimeDisplayID(for: config.id) == 777)
    }

    @Test
    func markConfigRunningStoresGenerationAndHint() {
        let tracker = makeTracker()
        let configID = UUID()

        tracker.markConfigRunning(configId: configID, generation: 9, runtimeDisplayID: 501)

        #expect(tracker.isVirtualDisplayRunning(configId: configID))
        #expect(tracker.runtimeGeneration(for: configID) == 9)
        #expect(tracker.runtimeDisplayID(for: configID) == 501)
        #expect(tracker.runningConfigIDs().count == 1)
    }

    @Test
    func rollbackEnableRuntimeStateClearsRunningButKeepsGeneration() {
        let tracker = makeTracker()
        let configID = UUID()
        tracker.markConfigRunning(configId: configID, generation: 15, runtimeDisplayID: 700)

        tracker.rollbackEnableRuntimeState(configId: configID)

        #expect(tracker.isVirtualDisplayRunning(configId: configID) == false)
        #expect(tracker.runtimeGeneration(for: configID) == 15)
        #expect(tracker.runtimeDisplayID(for: configID) == nil)
    }

    @Test
    func clearRuntimeTrackingCanDropGeneration() {
        let tracker = makeTracker()
        let configID = UUID()
        tracker.markConfigRunning(configId: configID, generation: 3, runtimeDisplayID: 800)

        tracker.clearRuntimeTracking(configId: configID, keepGeneration: false)

        #expect(tracker.isVirtualDisplayRunning(configId: configID) == false)
        #expect(tracker.runtimeGeneration(for: configID) == nil)
        #expect(tracker.runtimeDisplayID(for: configID) == nil)
    }

    @Test
    func runtimeDisplayIDForSerialUsesConfigHintLookupWhenNoRuntimeObject() {
        let tracker = makeTracker()
        let config = makeConfig(serial: 22)
        tracker.markConfigRunning(configId: config.id, generation: 2, runtimeDisplayID: 920)

        let runtimeID = tracker.runtimeDisplayIDForSerial(22, configs: [config])

        #expect(runtimeID == 920)
    }

    @Test
    func runtimeSerialNumFallsBackWhenNoActiveRuntimeObject() {
        let tracker = makeTracker()

        let serial = tracker.runtimeSerialNum(for: UUID(), fallback: 77)

        #expect(serial == 77)
    }

    @Test
    func waitForManagedDisplayOfflineUsesTeardownCoordinator() async {
        let tracker = makeTracker(onlineChecker: { _ in false })

        let offline = await tracker.waitForManagedDisplayOffline(serialNum: 10, timeout: 0.1)

        #expect(offline)
    }

    @Test
    func resetAllClearsAllBookkeepingState() {
        let tracker = makeTracker()
        let configID = UUID()
        tracker.markConfigRunning(configId: configID, generation: 20, runtimeDisplayID: 333)

        tracker.resetAll()

        #expect(tracker.runningConfigIDs().count == 0)
        #expect(tracker.runtimeGeneration(for: configID) == nil)
        #expect(tracker.runtimeDisplayID(for: configID) == nil)
        #expect(tracker.activeSerialNumbers.isEmpty)
    }
}

extension VirtualDisplayRuntimeTrackerTests {
    func makeTracker(
        runtimeDriver: (any VirtualDisplayRuntimeDriving)? = nil,
        clock: TestVirtualDisplayClock? = nil,
        onlineChecker: @escaping (UInt32) -> Bool = { _ in false }
    ) -> VirtualDisplayRuntimeTracker {
        let teardownCoordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: onlineChecker,
            isReconfigurationMonitorAvailable: false
        )
        return VirtualDisplayRuntimeTracker(
            teardownCoordinator: teardownCoordinator,
            runtimeDriver: runtimeDriver ?? FakeVirtualDisplayRuntimeDriver(scriptedResults: []),
            clock: clock
        )
    }

    func makeConfig(serial: UInt32) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            id: UUID(),
            displayName: "Managed \(serial)",
            serialNum: serial,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: true
        )
    }
}

@MainActor
final class FakeVirtualDisplayRuntimeDriver: VirtualDisplayRuntimeDriving {
    enum CreateResult {
        case success(serialNum: UInt32, displayID: CGDirectDisplayID)
        case failure(Error)
    }

    private let scriptedResults: [CreateResult]
    private var nextIndex = 0
    var beforeReturning: (() async throws -> Void)?
    private(set) var latestTerminationHandler: (@MainActor () -> Void)?

    private(set) weak var lastHandle: TestVirtualDisplayHandle?
    private(set) var createCallCount = 0
    private(set) var createdDescriptors: [VirtualDisplayRuntimeDescriptor] = []

    init(scriptedResults: [CreateResult]) {
        self.scriptedResults = scriptedResults
    }

    func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor,
        onTermination: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling {
        createCallCount += 1
        createdDescriptors.append(descriptor)
        latestTerminationHandler = onTermination
        try await beforeReturning?()
        let result: CreateResult
        if scriptedResults.indices.contains(nextIndex) {
            result = scriptedResults[nextIndex]
        } else {
            result = .success(
                serialNum: descriptor.serialNumber,
                displayID: CGDirectDisplayID(10_000 + createCallCount)
            )
        }
        nextIndex += 1
        switch result {
        case .success(let serialNum, let displayID):
            let handle = TestVirtualDisplayHandle(descriptor: descriptor, serialNum: serialNum, displayID: displayID)
            lastHandle = handle
            return handle
        case .failure(let error):
            throw error
        }
    }

    func triggerTermination(for _: UUID) {
        latestTerminationHandler?()
    }
}
