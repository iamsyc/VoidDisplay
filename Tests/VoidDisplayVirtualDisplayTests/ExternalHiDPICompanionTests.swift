import VoidDisplayCapabilities
import CoreGraphics
import Foundation
import os
import Testing
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplay

@MainActor
struct ExternalHiDPICompanionTests {
    private let scales = ExternalHiDPILogicalScale.recommendedScales

    @Test func profilesSurviveReopeningAndReset() throws {
        let fixture = Fixture()
        let first = ExternalDisplayEnhancementProfile(fingerprint: "A", isEnabled: true, preferredScale: scales[0], rememberOnReconnect: true)
        var updated = first
        updated.preferredScale = scales[1]
        try fixture.repository.upsert(first)
        try fixture.repository.upsert(updated)
        let reopened = fixture.reopen()
        #expect(reopened.allProfiles() == [updated])
        #expect(reopened.profile(for: "A") == updated)
        try reopened.reset()
        try reopened.reset()
        #expect(reopened.allProfiles().isEmpty)
        #expect(fixture.reopen().allProfiles().isEmpty)
    }

    @Test func enableReplaceScaleAndDisableManageOnlyCompanionHosts() async throws {
        let f = Fixture()
        let display = physical(40)
        let coordinator = f.coordinator
        try await coordinator.enableEnhancement(for: display, scale: scales[0])
        let first = try #require(coordinator.activeCompanionByPhysicalDisplayID[40])
        weak let firstHost = f.driver.lastHandle
        #expect(firstHost != nil)
        #expect(coordinator.activeCompanionDisplayIDs == [first.displayID])
        #expect(first.serialNumber == 900_001) // The fixture has a pre-existing user config at 900_000.
        let descriptor = try #require(f.driver.descriptors.first)
        #expect(descriptor.maximumPixelDimensions == .init(width: 3840, height: 2160))
        #expect(descriptor.modes == [.init(width: 1920, height: 1080, refreshRate: 60, isHiDPI: true)])
        #expect(f.mirror.calls == [.mirror(40, first.displayID)])
        try await coordinator.enableEnhancement(for: display, scale: scales[0])
        #expect(f.driver.descriptors.count == 1)

        try await coordinator.switchLogicalScale(for: display, scale: scales[1])
        let second = try #require(coordinator.activeCompanionByPhysicalDisplayID[40])
        #expect(second.displayID != first.displayID)
        #expect(firstHost == nil)
        #expect(coordinator.activeCompanionDisplayIDs == [second.displayID])
        #expect(f.repository.profile(for: "panel")?.preferredScale == scales[1])
        f.driver.terminations[0]()
        #expect(coordinator.activeCompanionDisplayIDs == [second.displayID])
        await coordinator.disableEnhancement(for: 40, fingerprint: "panel")
        #expect(coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.lastHandle == nil)
        #expect(f.mirror.calls == [.mirror(40, first.displayID), .mirror(40, second.displayID), .clear(40)])
        #expect(f.reopen().profile(for: "panel")?.isEnabled == false)
        await coordinator.reconcileConnectedPhysicalDisplays([display])
        #expect(f.driver.descriptors.count == 2)
    }

    @Test func reconnectUsesFingerprintWithNewDisplayIDAndHonorsOptOut() async throws {
        let f = Fixture()
        let coordinator = f.coordinator
        let original = physical(40)
        await coordinator.reconcileConnectedPhysicalDisplays([original])
        try await coordinator.enableEnhancement(for: original, scale: scales[2])
        await coordinator.reconcileConnectedPhysicalDisplays([])
        #expect(f.driver.lastHandle == nil)
        #expect(f.repository.profile(for: "panel")?.isEnabled == true)
        let reconnected = physical(45)
        await coordinator.reconcileConnectedPhysicalDisplays([reconnected])
        await coordinator.reconcileConnectedPhysicalDisplays([reconnected])
        #expect(f.driver.descriptors.count == 2)
        #expect(coordinator.activeCompanionByPhysicalDisplayID[45]?.scale == scales[2])
        coordinator.setRememberOnReconnect(false, for: "panel")
        await coordinator.reconcileConnectedPhysicalDisplays([])
        await coordinator.reconcileConnectedPhysicalDisplays([original])
        #expect(coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.descriptors.count == 2)
        #expect(f.reopen().profile(for: "panel")?.rememberOnReconnect == false)
    }

    @Test func unplugDuringHostCreationDiscardsStaleCompletion() async throws {
        let f = Fixture()
        let display = physical(12)
        let coordinator = f.coordinator
        f.driver.beforeReady = { [weak coordinator] in await coordinator?.reconcileConnectedPhysicalDisplays([]) }
        await #expect(throws: CancellationError.self) {
            try await coordinator.enableEnhancement(for: display, scale: scales[0])
        }
        #expect(f.driver.lastHandle == nil)
        #expect(f.mirror.calls.isEmpty)
        #expect(f.repository.allProfiles().isEmpty)
    }

    @Test func rejectedMirrorKeepsWorkingScaleAndProfile() async throws {
        let f = Fixture()
        let display = physical(41)
        try await f.coordinator.enableEnhancement(for: display, scale: scales[0])
        let original = f.coordinator.activeCompanionDisplayIDs
        f.mirror.accept.withLock { $0 = false }
        await #expect(throws: ExternalHiDPICompanionCoordinator.EnhancementError.self) {
            try await f.coordinator.switchLogicalScale(for: display, scale: scales[1])
        }
        #expect(f.coordinator.activeCompanionDisplayIDs == original)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
    }

    @Test func reorderPersistsPartialOrderAndRejectsInvalidIDs() throws {
        let store = FakeVirtualDisplayStore()
        let configs = (1...3).map { index in
            VirtualDisplayConfig(displayName: "V\(index)", serialNum: UInt32(index), physicalWidth: 600,
                                 physicalHeight: 340, modes: [])
        }
        store.nextLoadConfigs = configs
        let manager = VirtualDisplayConfigManager(configRepository: .init(store: store, reportFailure: nil))
        manager.loadPersistedConfigs()
        let ids = configs.map(\.id)
        #expect(try manager.reorderConfigs(orderedIDs: [ids[2], ids[1]]))
        let reordered = [configs[2], configs[1], configs[0]]
        #expect(store.savedConfigs == [reordered])
        #expect(manager.allConfigs() == reordered)
        #expect(try !manager.reorderConfigs(orderedIDs: reordered.map(\.id)))
        #expect(try !manager.reorderConfigs(orderedIDs: [UUID()]))
        #expect(try !manager.reorderConfigs(orderedIDs: [ids[0], ids[0]]))
        store.saveError = CocoaError(.fileWriteNoPermission)
        #expect(throws: (any Error).self) { try manager.reorderConfigs(orderedIDs: ids) }
        #expect(manager.allConfigs() == reordered)
        #expect(store.saveCallCount == 2)
    }

    @Test func createOnlyPersistsWithoutHostAndModeSwitchTargetsRunningConfig() async throws {
        let store = FakeVirtualDisplayStore()
        let driver = Driver()
        let mirror = Mirror()
        let service = VirtualDisplayOrchestrator(
            configRepository: .init(store: store, reportFailure: nil), displayReconfigurationMonitor: Monitor(),
            topologyInspector: SystemDisplayTopologyInspector(), topologyRepairer: SystemDisplayTopologyRepairer(),
            mirrorConfigurator: mirror, managedDisplayOnlineChecker: { _ in false },
            topologyStabilityTimeout: 0, topologyStabilityPollInterval: 0, runtimeDriver: driver
        )
        service.loadPersistedConfigs()
        let modes = [ResolutionSelection(width: 1440, height: 810, refreshRate: 60, enableHiDPI: true)]
        let saved = try await service.createDisplayCommand(name: "Offline", serialNum: 1, physicalSize: .init(width: 600, height: 340),
                                                           maxPixels: (2880, 1620), modes: modes, enableImmediately: false)
        let id = try #require(saved.createdConfigID)
        #expect(saved.persistenceOutcome == .saved)
        #expect(saved.runtimeCreationOutcome == .notAttempted)
        #expect(store.savedConfigs.last?.first?.desiredEnabled == false)
        #expect(service.snapshot.runningConfigIds.isEmpty)
        #expect(driver.descriptors.isEmpty)
        #expect(!service.switchActiveMode(for: id, modeIndex: 0))
        let live = try await service.createDisplayCommand(name: "Live", serialNum: 2, physicalSize: .init(width: 600, height: 340),
                                                          maxPixels: (2880, 1620), modes: modes)
        let liveID = try #require(live.createdConfigID)
        #expect(live.runtimeCreationOutcome == .succeeded)
        #expect(!service.switchActiveMode(for: liveID, modeIndex: 1))
        #expect(service.switchActiveMode(for: liveID, modeIndex: 0))
        #expect(service.setMainDisplay(displayID: 101))
        #expect(mirror.calls == [.mode(101, 1440, 810, 60, true), .main(101)])
        var draft = try #require(service.configForEditRebuild(liveID))
        draft.modes[0].refreshRate = 30
        try service.updateConfig(draft)
        #expect(service.switchActiveMode(for: liveID, modeIndex: 0))
        #expect(mirror.calls.last == .mode(101, 1440, 810, 60, true))
        try await service.applyVirtualDisplayEdit(configId: liveID)
        #expect(service.switchActiveMode(for: liveID, modeIndex: 0))
        #expect(mirror.calls.last == .mode(101, 1440, 810, 30, true))
        #expect(service.snapshot.managedDisplays.first?.descriptor?.modes.first?.refreshRate == 30)
        #expect(driver.descriptors.count == 1)
    }

    @Test func shiftedOriginsToMakeMainPreservesRelativeArrangement() {
        let displays: [(id: CGDirectDisplayID, bounds: CGRect)] = [
            (id: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982)),
            (id: 20, bounds: CGRect(x: 1512, y: 0, width: 1440, height: 900)),
            (id: 30, bounds: CGRect(x: -1920, y: 120, width: 1920, height: 1080))
        ]

        let shifted = SystemDisplayMirrorConfigurator.shiftedOriginsToMakeMain(
            targetDisplayID: 20,
            activeDisplayBounds: displays
        )
        #expect(shifted?.count == 3)
        #expect(shifted?[0].id == 1 && shifted?[0].x == -1512 && shifted?[0].y == 0)
        #expect(shifted?[1].id == 20 && shifted?[1].x == 0 && shifted?[1].y == 0)
        #expect(shifted?[2].id == 30 && shifted?[2].x == -3432 && shifted?[2].y == 120)

        #expect(
            SystemDisplayMirrorConfigurator.shiftedOriginsToMakeMain(
                targetDisplayID: 999,
                activeDisplayBounds: displays
            ) == nil
        )
    }

    private func physical(_ id: CGDirectDisplayID) -> PhysicalDisplaySnapshot {
        .init(displayID: id, displayName: "Panel", vendorNumber: 1, modelNumber: 2, serialNumber: 3, isBuiltIn: false,
              isMain: false, hardwareFormFactor: .externalMonitor, clarityKind: .enhanceableNonRetina,
              logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1,
              refreshRateMilliHertz: 60_000, physicalDiagonalInches: 24, mirrorsDisplayID: nil, stableFingerprint: "panel")
    }
}

@MainActor
private final class Fixture {
    let context = PersistenceContext.resolve(environment: [PersistenceContext.testIsolationIDEnvironmentKey: UUID().uuidString])
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("profiles.json")
    let driver = Driver()
    let mirror = Mirror()
    lazy var repository = reopen()
    lazy var coordinator = ExternalHiDPICompanionCoordinator(runtimeDriver: driver, mirrorConfigurator: mirror, repository: repository,
                                                             userSerials: { [900_000] })

    func reopen() -> ExternalDisplayEnhancementRepository {
        .init(persistenceContext: context, storeURL: url)
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

@MainActor
private final class Driver: VirtualDisplayRuntimeDriving {
    var descriptors: [VirtualDisplayRuntimeDescriptor] = []
    var terminations: [@MainActor () -> Void] = []
    weak var lastHandle: TestVirtualDisplayHandle?
    var beforeReady: (@MainActor () async -> Void)?

    func createRuntimeDisplay(descriptor: VirtualDisplayRuntimeDescriptor, onTermination: @escaping @MainActor () -> Void)
        async throws -> any VirtualDisplayRuntimeHandling {
        descriptors.append(descriptor)
        terminations.append(onTermination)
        let handle = TestVirtualDisplayHandle(descriptor: descriptor, serialNum: descriptor.serialNumber, displayID: 100 + UInt32(descriptors.count))
        lastHandle = handle
        await beforeReady?()
        return handle
    }
}

private final class Mirror: DisplayMirrorConfiguring {
    enum Call: Equatable, Sendable {
        case mirror(CGDirectDisplayID, CGDirectDisplayID)
        case clear(CGDirectDisplayID)
        case mode(CGDirectDisplayID, Int, Int, Double, Bool)
        case main(CGDirectDisplayID)
    }

    private let recorded = OSAllocatedUnfairLock(initialState: [Call]())
    let accept = OSAllocatedUnfairLock(initialState: true)
    var calls: [Call] { recorded.withLock { $0 } }

    private func record(_ call: Call) -> Bool {
        recorded.withLock { $0.append(call) }
        return accept.withLock { $0 }
    }

    func configureMirror(physicalDisplayID: CGDirectDisplayID, targetMasterDisplayID: CGDirectDisplayID) -> Bool {
        record(.mirror(physicalDisplayID, targetMasterDisplayID))
    }

    func clearMirror(displayID: CGDirectDisplayID) -> Bool { record(.clear(displayID)) }

    func switchDisplayMode(displayID: CGDirectDisplayID, width: Int, height: Int, refreshRate: Double, enableHiDPI: Bool) -> Bool {
        record(.mode(displayID, width, height, refreshRate, enableHiDPI))
    }

    func setMainDisplay(displayID: CGDirectDisplayID) -> Bool {
        record(.main(displayID))
    }
}

private final class Monitor: DisplayReconfigurationMonitoring {
    func start(handler: @escaping @MainActor () -> Void) -> Bool { true }
    func stop() {}
}
