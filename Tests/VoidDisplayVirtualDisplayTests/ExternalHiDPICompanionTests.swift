import VoidDisplayTestingSupport
import VoidDisplayCapabilities
import CoreGraphics
import Foundation
import Testing
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
struct ExternalHiDPICompanionTests {
    private let scales = [
        ExternalHiDPILogicalScale(logicalWidth: 1920, logicalHeight: 1080),
        ExternalHiDPILogicalScale(logicalWidth: 1600, logicalHeight: 900),
        ExternalHiDPILogicalScale(logicalWidth: 1440, logicalHeight: 810)
    ]

    @Test func profilesSurviveReopeningAndReset() throws {
        let fixture = Fixture()
        let first = ExternalDisplayEnhancementProfile(fingerprint: "A", isEnabled: true, preferredScale: scales[0], rememberOnReconnect: true)
        var updated = first
        updated.preferredScale = scales[1]
        try fixture.repository.upsert(first, replacing: nil)
        try fixture.repository.upsert(updated, replacing: first)
        let reopened = fixture.reopen()
        #expect(reopened.allProfiles() == [updated])
        #expect(reopened.profile(for: "A") == updated)
        #expect(throws: (any Error).self) { try fixture.repository.upsert(first, replacing: first) }
        #expect(fixture.reopen().profile(for: "A") == updated)
        try reopened.reset()
        try reopened.reset()
        #expect(reopened.allProfiles().isEmpty)
        #expect(fixture.reopen().allProfiles().isEmpty)
    }

    @Test func enableReplaceScaleAndDisableManageOnlyCompanionHosts() async throws {
        let f = Fixture()
        let coordinator = f.coordinator
        let peer = f.mirror.read(1)
        let trialID = try await f.begin(scales[0])
        let first = try #require(coordinator.activeCompanionByPhysicalDisplayID[40])
        weak let firstHost = f.driver.lastHandle
        #expect(firstHost != nil)
        #expect(coordinator.activeCompanionDisplayIDs == [first.displayID])
        #expect(first.serialNumber == 900_001)
        let descriptor = try #require(f.driver.descriptors.first)
        #expect(descriptor.maximumPixelDimensions == .init(width: 3840, height: 2160))
        #expect(descriptor.modes == [.init(width: 1920, height: 1080, refreshRate: 60, isHiDPI: true)])
        #expect(f.mirror.read(40)?.mirrorsDisplayID == first.displayID)
        #expect(f.mirror.read(first.displayID)?.originX == 2000)
        #expect(f.reopen().allProfiles().isEmpty)
        #expect(await coordinator.finish(transactionID: trialID, keep: true).status == .applied)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
        try await f.confirm(scales[0])
        #expect(f.driver.descriptors.count == 1)

        let next = try await f.begin(scales[1])
        let second = try #require(coordinator.activeCompanionByPhysicalDisplayID[40])
        #expect(second.displayID != first.displayID)
        #expect(firstHost != nil)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
        #expect(await coordinator.finish(transactionID: next, keep: true).status == .applied)
        #expect(firstHost == nil)
        #expect(coordinator.activeCompanionDisplayIDs == [second.displayID])
        #expect(f.repository.profile(for: "panel")?.preferredScale == scales[1])
        f.driver.terminations[0]()
        #expect(coordinator.activeCompanionDisplayIDs == [second.displayID])
        let result = await coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
        #expect(result.status == .applied)
        #expect(coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.lastHandle == nil)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == nil)
        #expect(f.mirror.read(40)?.originX == 2000)
        #expect(f.mirror.read(1) == peer)
        #expect(f.reopen().profile(for: "panel")?.isEnabled == false)
        coordinator.synchronizeConnections()
        #expect(f.driver.descriptors.count == 2)
        #expect(f.reconnects.isEmpty)
    }

    @Test(arguments: [true, false])
    func externallyBrokenMirrorCanBeDisabledAndEnabledAgain(synchronize: Bool) async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        weak let oldHost = f.driver.lastHandle
        let calls = f.mirror.calls
        f.mirror.panel?.mirror = nil
        f.mirror.panel?.x = 2400
        if synchronize { f.coordinator.synchronizeConnections() }
        #expect(f.coordinator.activeCompanionByPhysicalDisplayID[40] == nil)
        #expect(f.coordinator.currentMode(for: f.connection) == nil)
        #expect(f.coordinator.originalPanel(for: f.connection) == nil)
        #expect(f.reconnects.isEmpty)
        #expect(f.reopen().profile(for: "panel")?.isEnabled == true)
        for _ in 0..<2 {
            let result = await f.coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
            #expect(result.status == .applied)
        }
        #expect(oldHost == nil)
        #expect(f.mirror.calls == calls)
        #expect(f.mirror.read(40)?.originX == 2400)
        #expect(f.reopen().profile(for: "panel")?.isEnabled == false)
        try await f.confirm(scales[1])
        #expect(f.coordinator.currentMode(for: f.connection)?.width == 1600)
        #expect(f.mirror.read(102)?.originX == 2400)
    }

    @Test(arguments: [true, false])
    func redirectedMirrorIsNeverRevertedOrCommittedByAnOldTrial(keep: Bool) async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let trial = try await f.begin(scales[1])
        let calls = f.mirror.calls
        f.mirror.panel?.mirror = 1
        if keep { f.coordinator.synchronizeConnections() }
        #expect(await f.coordinator.finish(transactionID: trial, keep: keep).status == .cancelled)
        #expect(f.disconnections == [f.connection])
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.lastHandle == nil)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
        let reconnect = await f.coordinator.apply(.reconnect(connectionID: f.connection), transactionID: UUID())
        #expect(reconnect.status == .cancelled)
        let disable = await f.coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
        #expect(disable.status == .applied)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == 1)
        #expect(f.mirror.calls == calls)
        #expect(f.reopen().profile(for: "panel")?.isEnabled == false)
    }

    @Test func externalMirrorChangeDuringHostCreationDoesNotTriggerRollbackWrites() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let calls = f.mirror.calls
        f.driver.beforeReady = { [weak f] in f?.mirror.panel?.mirror = 1 }
        let result = await f.coordinator.apply(
            .enhance(connectionID: f.connection, width: 1600, height: 900), transactionID: UUID()
        )
        #expect(result.status == .cancelled)
        #expect(f.mirror.calls == calls)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == 1)
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.lastHandle == nil)
    }

    @Test func transientReadbackDoesNotReleaseTheHostAndDriftCanBeRepairedOrDisabled() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        weak let original = f.driver.lastHandle
        f.mirror.panel?.mirror = nil
        f.mirror.panel?.active = false
        f.coordinator.synchronizeConnections()
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(original != nil)
        f.mirror.panel?.mirror = 101
        f.mirror.unreadable = true
        f.coordinator.synchronizeConnections()
        #expect(f.coordinator.currentMode(for: f.connection) == nil)
        #expect(f.coordinator.activeCompanionDisplayIDs == [101])
        f.mirror.unreadable = false
        #expect(f.coordinator.currentMode(for: f.connection)?.width == 1920)
        f.mirror.driftedHostID = 101
        #expect(f.coordinator.currentMode(for: f.connection) == nil)
        try await f.confirm(scales[0])
        #expect(original == nil)
        #expect(f.coordinator.activeCompanionDisplayIDs == [102])
        f.mirror.driftedHostID = 102
        #expect(f.coordinator.currentMode(for: f.connection) == nil)
        f.mirror.panel?.active = nil
        let disable = await f.coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
        #expect(disable.status == .applied)
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == nil)
        #expect(f.reopen().profile(for: "panel")?.isEnabled == false)
    }

    @Test func ambiguousReconnectAndLateTerminationCannotChangeOtherPanels() async throws {
        let f = Fixture()
        let main = f.mirror.read(1)
        try await f.confirm(scales[0])
        let prior = f.connection
        let oldTermination = try #require(f.driver.terminations.first)
        let optOut = EnhancementChange.remember(connectionID: prior, enabled: false)
        #expect(await f.coordinator.apply(optOut, transactionID: UUID()).status == .applied)
        let profile = try #require(f.reopen().profile(for: "panel"))
        #expect(!profile.rememberOnReconnect)
        f.panel = nil
        f.mirror.twin = .init(id: 41, x: 6000, unique: false)
        f.panel = .init(id: 40, unique: false)
        let other = try #require(f.mirror.read(41))
        #expect(other.preferenceKey == nil)
        #expect(f.mirror.read(40)?.preferenceKey == nil)
        #expect(f.reconnects.isEmpty)

        let denied = await f.coordinator.apply(.reconnect(connectionID: prior), transactionID: UUID())
        #expect(denied == .init(status: .cancelled, reason: "disconnected"))
        let sameID = await f.coordinator.apply(.reconnect(connectionID: f.connection), transactionID: UUID())
        #expect(sameID == .init(status: .cancelled, reason: "not_requested"))
        try await f.confirm(scales[1])
        let current = try #require(f.coordinator.activeCompanionByPhysicalDisplayID[40])
        let calls = f.mirror.calls
        oldTermination()
        f.coordinator.synchronizeConnections()
        #expect(f.driver.descriptors.count == 2)
        #expect(f.coordinator.activeCompanionDisplayIDs == [current.displayID])
        #expect(f.coordinator.activeCompanionByPhysicalDisplayID[41] == nil)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == current.displayID)
        #expect(f.mirror.read(41) == other)
        #expect(f.mirror.read(1) == main)
        #expect(f.mirror.calls == calls)
        #expect(f.reopen().profile(for: "panel") == profile)
        #expect(f.disconnections == [prior])
        #expect(f.reconnects.isEmpty)
    }

    @Test func acknowledgedMirrorWithoutReadbackCannotCommit() async throws {
        let f = Fixture()
        let original = f.mirror.read(40)
        let main = f.mirror.read(1)
        f.mirror.acknowledgeWithoutChangingLayout = true
        let result = await f.coordinator.apply(
            .enhance(connectionID: f.connection, width: 1920, height: 1080), transactionID: UUID()
        )
        #expect(result == .init(status: .failed, reason: "readback_mismatch"))
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.lastHandle == nil)
        #expect(f.mirror.read(40) == original)
        #expect(f.mirror.read(1) == main)
        #expect(f.reopen().allProfiles().isEmpty)
        f.mirror.acknowledgeWithoutChangingLayout = false
        try await f.confirm(scales[0])
        #expect(f.mirror.read(40)?.mirrorsDisplayID == 102)
        #expect(f.mirror.read(1) == main)
    }

    @Test func reconnectUsesFingerprintWithNewDisplayIDAndHonorsOptOut() async throws {
        let f = Fixture()
        let coordinator = f.coordinator
        let oldID = f.connection
        try await f.confirm(scales[2])
        f.panel = nil
        #expect(f.driver.lastHandle == nil)
        #expect(f.disconnections == [oldID])
        #expect(f.repository.profile(for: "panel")?.isEnabled == true)
        f.panel = .init(id: 45)
        coordinator.synchronizeConnections()
        #expect(f.reconnects == [f.connection])
        #expect(f.driver.descriptors.count == 1)
        let request = EnhancementChange.reconnect(connectionID: f.connection)
        #expect(await coordinator.apply(request, transactionID: UUID()).status == .applied)
        #expect(f.driver.descriptors.count == 2)
        #expect(coordinator.activeCompanionByPhysicalDisplayID[45]?.scale == scales[2])
        let optOut = EnhancementChange.remember(connectionID: f.connection, enabled: false)
        #expect(await coordinator.apply(optOut, transactionID: UUID()).status == .applied)
        f.panel = nil
        f.panel = .init(id: 40)
        #expect(coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.reconnects.count == 1)
        #expect(f.driver.descriptors.count == 2)
        #expect(f.reopen().profile(for: "panel")?.rememberOnReconnect == false)
    }

    @Test func unplugDuringHostCreationDiscardsStaleCompletionEvenWhenIDReused() async throws {
        let f = Fixture()
        let initial = f.connection
        f.driver.beforeReady = { [weak f] in f?.panel = .init(id: 40) }
        let result = await f.coordinator.apply(.enhance(connectionID: initial, width: 1920, height: 1080), transactionID: UUID())
        #expect(result.status == .cancelled)
        #expect(f.connection != initial)
        #expect(f.disconnections == [initial])
        #expect(f.driver.lastHandle == nil)
        #expect(f.mirror.calls.isEmpty)
        #expect(f.repository.allProfiles().isEmpty)
        f.driver.beforeReady = nil
        try await f.confirm(scales[0])
        f.driver.terminations[0]()
        #expect(f.mirror.read(40)?.mirrorsDisplayID == 102)
        #expect(f.coordinator.activeCompanionDisplayIDs == [102])
    }

    @Test func disconnectInvalidatesTrialAndDoesNotCommitOrChangeReplacement() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let trial = try await f.begin(scales[1])
        let calls = f.mirror.calls
        f.panel = .init(id: 40)
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(f.driver.lastHandle == nil)
        #expect(await f.coordinator.finish(transactionID: trial, keep: true).status == .cancelled)
        #expect(f.mirror.calls == calls)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
    }

    @Test func trialRestoresPreviousLiveScaleAndRejectsStaleDecision() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let original = f.coordinator.activeCompanionDisplayIDs
        let trial = try await f.begin(scales[1])
        #expect(await f.coordinator.finish(transactionID: UUID(), keep: true).status == .cancelled)
        #expect(await f.coordinator.finish(transactionID: trial, keep: false).status == .restored)
        #expect(await f.coordinator.finish(transactionID: trial, keep: true).status == .cancelled)
        #expect(f.coordinator.activeCompanionDisplayIDs == original)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == original.first)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
        #expect(f.driver.lastHandle == nil)
    }

    @Test func rejectedMirrorKeepsWorkingScaleAndProfile() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let original = f.coordinator.activeCompanionDisplayIDs
        f.mirror.accept = false
        let result = await f.coordinator.apply(.enhance(connectionID: f.connection, width: 1600, height: 900), transactionID: UUID())
        #expect(result == .init(status: .failed, reason: "mirror_rejected"))
        let disable = await f.coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
        #expect(disable == .init(status: .failed, reason: "detach_failed"))
        #expect(f.coordinator.activeCompanionDisplayIDs == original)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
        #expect(f.reopen().profile(for: "panel")?.isEnabled == true)
    }

    @Test func partialMirrorFailureCompensatesAndVerifiesBeforeReleasingCandidate() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let original = f.coordinator.activeCompanionDisplayIDs
        let peer = f.mirror.read(1)
        f.mirror.rejectAfterNextCommit = true
        let result = await f.coordinator.apply(.enhance(connectionID: f.connection, width: 1600, height: 900), transactionID: UUID())
        #expect(result == .init(status: .failed, reason: "mirror_rejected"))
        #expect(f.coordinator.activeCompanionDisplayIDs == original)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == original.first)
        #expect(f.mirror.read(1) == peer)
        #expect(f.driver.lastHandle == nil)
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
    }

    @Test func restoreOriginalMirrorOnUndoAndExplicitDisable() async throws {
        let f = Fixture()
        f.mirror.panel?.mirror = 1
        let trial = try await f.begin(scales[1])
        #expect(await f.coordinator.finish(transactionID: trial, keep: false).status == .restored)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == 1)
        try await f.confirm(scales[0])
        try await f.confirm(scales[1])
        let result = await f.coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
        #expect(result.status == .applied)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == 1)
        #expect(f.mirror.read(1)?.isMain == true)
    }

    @Test func ambiguousDuringTrialCannotOverwriteSavedPreference() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let trial = try await f.begin(scales[2])
        f.mirror.panel?.unique = false
        let result = await f.coordinator.finish(transactionID: trial, keep: true)
        #expect(result == .init(status: .failed, reason: "ambiguous_identity"))
        #expect(f.coordinator.activeCompanionByPhysicalDisplayID[40]?.scale == scales[0])
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
    }

    @Test func rejectedRestoreReportsLiveCandidateInsteadOfFalseSuccess() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let trial = try await f.begin(scales[1])
        f.mirror.accept = false
        let result = await f.coordinator.finish(transactionID: trial, keep: false)
        #expect(result.status == .recoveryFailed)
        #expect(result.unrestored.contains("companion"))
        #expect(result.unrestored.contains("layout"))
        #expect(f.coordinator.activeCompanionByPhysicalDisplayID[40]?.scale == scales[1])
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
    }

    @Test func corruptedProfileWriteRevertsMirrorAndRetainsOriginalBytes() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        let original = f.coordinator.activeCompanionDisplayIDs
        let trial = try await f.begin(scales[1])
        let foreign = Data("{\"version\":8,\"profiles\":{}}".utf8)
        try foreign.write(to: f.url)
        let result = await f.coordinator.finish(transactionID: trial, keep: true)
        #expect(result == .init(status: .failed, reason: "persistence_failed"))
        #expect(f.coordinator.activeCompanionDisplayIDs == original)
        #expect(f.repository.profile(for: "panel")?.preferredScale == scales[0])
        #expect(try Data(contentsOf: f.url) == foreign)
        let disable = await f.coordinator.apply(.disableEnhancement(connectionID: f.connection), transactionID: UUID())
        #expect(disable == .init(status: .failed, reason: "persistence_failed"))
        #expect(f.coordinator.activeCompanionDisplayIDs == original)
        #expect(f.mirror.read(40)?.mirrorsDisplayID == original.first)
    }

    @Test func ambiguousIdentityIsManualSessionOnly() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        f.panel = .init(id: 40, unique: false)
        #expect(f.reconnects.isEmpty)
        let change = EnhancementChange.remember(connectionID: f.connection, enabled: true)
        #expect(await f.coordinator.apply(change, transactionID: UUID()).status == .failed)
        try await f.confirm(scales[1])
        #expect(f.coordinator.activeCompanionByPhysicalDisplayID[40]?.scale == scales[1])
        #expect(f.reopen().profile(for: "panel")?.preferredScale == scales[0])
        #expect(f.reopen().allProfiles().count == 1)
    }

    @Test func neverRestoresPreviousMirrorToReusedID() async throws {
        let f = Fixture()
        f.mirror.panel?.mirror = 1
        let trial = try await f.begin(scales[1])
        f.mirror.peer.connection = UUID()
        let calls = f.mirror.calls
        let result = await f.coordinator.finish(transactionID: trial, keep: false)
        #expect(result.status == .recoveryFailed)
        #expect(f.mirror.calls == calls)
        #expect(f.reopen().allProfiles().isEmpty)
    }

    @Test func rollbackRestoresModeAndPrimaryOwnership() async throws {
        let f = Fixture()
        f.mirror.peer.x = -1800
        f.mirror.panel?.x = 0
        let trial = try await f.begin(scales[1])
        #expect(f.mirror.read(101)?.isMain == true)
        f.mirror.panel?.modeID = 2
        #expect(await f.coordinator.finish(transactionID: trial, keep: false).status == .restored)
        #expect(f.mirror.read(40)?.isMain == true)
        #expect(f.mirror.read(40)?.modeID == 1)
        #expect(f.mirror.calls.contains(.physicalMode(40)))
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
    }

    @Test func absentSizeRequiresCorrectionAndNeverCarriesToReplacement() async throws {
        let f = Fixture()
        f.mirror.panel?.inches = nil
        let old = f.connection
        #expect(!f.coordinator.setPhysicalSize(connectionID: old, diagonalInches: .nan))
        #expect(f.coordinator.setPhysicalSize(connectionID: old, diagonalInches: 27))
        #expect(f.coordinator.correctedDiagonal(for: old) == 27)
        try await f.confirm(scales[0])
        #expect(f.driver.descriptors.first?.physicalSize == .init(width: 598, height: 336))
        #expect(f.coordinator.currentMode(for: old)?.width == 1920)
        f.panel = .init(id: 40, inches: nil)
        #expect(f.coordinator.correctedDiagonal(for: old) == nil)
        #expect(f.coordinator.correctedDiagonal(for: f.connection) == nil)
        #expect(!f.coordinator.setPhysicalSize(connectionID: old, diagonalInches: 27))
        let rejected = await f.coordinator.apply(.reconnect(connectionID: f.connection), transactionID: UUID())
        #expect(rejected.status == .failed)
        #expect(f.driver.descriptors.count == 1)
    }

    @Test func shutdownDropsTrialAndReleasesAllHostsWithoutCommitting() async throws {
        let f = Fixture()
        try await f.confirm(scales[0])
        weak let original = f.driver.lastHandle
        _ = try await f.begin(scales[1])
        f.coordinator.shutdown()
        #expect(f.mirror.read(40)?.mirrorsDisplayID == nil)
        #expect(f.coordinator.activeCompanionDisplayIDs.isEmpty)
        #expect(original == nil)
        #expect(f.driver.lastHandle == nil)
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
        let mirror = Mirror()
        let driver = Driver(mirror: mirror)
        let service = VirtualDisplayOrchestrator(
            configRepository: .init(store: store, reportFailure: nil), displayReconfigurationMonitor: Monitor(),
            topologyInspector: SystemDisplayTopologyInspector(), topologyRepairer: SystemDisplayTopologyRepairer(),
            mirrorConfigurator: mirror, managedDisplayOnlineChecker: { _ in false },
            topologyStabilityTimeout: 0, topologyStabilityPollInterval: 0, runtimeDriver: driver
        )
        service.loadPersistedConfigs()
        let modes = [ResolutionSelection(width: 1440, height: 810, refreshRate: 60, enableHiDPI: true)]
        let saved = try await service.createDisplayCommand(name: "Offline", serialNum: 1, physicalSize: .init(width: 600, height: 340),
                                                           maxPixels: (2880, 1620), modes: modes, enableImmediately: false, restoreOnLogin: false)
        let id = try #require(saved.createdConfigID)
        #expect(saved.persistenceOutcome == .saved)
        #expect(saved.runtimeCreationOutcome == .notAttempted)
        #expect(store.savedConfigs.last?.first?.restoreOnLogin == false)
        #expect(service.snapshot.runningConfigIds.isEmpty)
        #expect(driver.descriptors.isEmpty)
        let mode = VirtualDisplayConfig.ModeConfig(width: 1440, height: 810, refreshRate: 60, enableHiDPI: true)
        #expect(await !service.switchActiveMode(for: id, generation: 1, mode: mode))
        let live = try await service.createDisplayCommand(name: "Live", serialNum: 2, physicalSize: .init(width: 600, height: 340),
                                                          maxPixels: (2880, 1620), modes: modes)
        let liveID = try #require(live.createdConfigID)
        #expect(live.runtimeCreationOutcome == .succeeded)
        let generation = try #require(service.snapshot.managedDisplays.first?.generation)
        var unregistered = mode
        unregistered.refreshRate = 30
        #expect(await !service.switchActiveMode(for: liveID, generation: generation + 1, mode: mode))
        #expect(await !service.switchActiveMode(for: liveID, generation: generation, mode: unregistered))
        #expect(await service.switchActiveMode(for: liveID, generation: generation, mode: mode))
        #expect(mirror.calls == [.mode(101, 1440, 810, 60, true)])
        var draft = try #require(service.configForEditRebuild(liveID))
        let original = draft
        draft.modes[0].refreshRate = 30
        try service.updateConfig(draft, expectedConfigFingerprint: original.editRebuildFingerprint)
        #expect(await service.switchActiveMode(for: liveID, generation: generation, mode: mode))
        #expect(mirror.calls.last == .mode(101, 1440, 810, 60, true))
        #expect(service.preflightUpdate(original) == .unchanged)
        var preferenceOnly = original
        preferenceOnly.restoreOnLogin.toggle()
        #expect(service.preflightUpdate(preferenceOnly) == .unchanged)
        var renamed = draft
        renamed.displayName = "Different host"
        #expect(service.preflightUpdate(renamed) == .replaceHost)
        let plan = service.preflightUpdate(draft)
        #expect(plan == .updateModes)
        var overwritten = draft
        overwritten.modes[0].refreshRate = 45
        #expect(service.preflightUpdate(overwritten) == plan)
        try service.updateConfig(overwritten, expectedConfigFingerprint: draft.editRebuildFingerprint)
        await #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try await service.applyVirtualDisplayEdit(
                configId: liveID, plan: plan, expectedConfigFingerprint: draft.editRebuildFingerprint
            )
        }
        #expect(service.snapshot.managedDisplays.first?.activeConfig == original)
        #expect(service.configForEditRebuild(liveID) == overwritten)
        try service.updateConfig(draft, expectedConfigFingerprint: overwritten.editRebuildFingerprint)
        await #expect(throws: VirtualDisplayOperationError.self) {
            try await service.applyVirtualDisplayEdit(
                configId: liveID, plan: .replaceHost, expectedConfigFingerprint: draft.editRebuildFingerprint
            )
        }
        #expect(service.snapshot.managedDisplays.first?.activeConfig == original)
        try await service.applyVirtualDisplayEdit(
            configId: liveID, plan: plan, expectedConfigFingerprint: draft.editRebuildFingerprint
        )
        #expect(await !service.switchActiveMode(for: liveID, generation: generation, mode: mode))
        #expect(await service.switchActiveMode(for: liveID, generation: generation, mode: draft.modes[0]))
        #expect(mirror.calls.last == .mode(101, 1440, 810, 30, true))
        #expect(service.snapshot.managedDisplays.first?.descriptor?.modes.first?.refreshRate == 30)
        #expect(driver.descriptors.count == 1)
        let savedAndApplied = try #require(service.snapshot.managedDisplays.first)
        #expect(savedAndApplied.activeConfig == draft)
        #expect(savedAndApplied.currentMode == draft.modes.first)
        let storedBeforeRollback = store.savedSettings
        try await service.restoreVirtualDisplayRuntime(original, mode: original.modes.first)
        #expect(store.savedSettings == storedBeforeRollback)
        #expect(service.configForEditRebuild(liveID) == draft)
        #expect(service.snapshot.managedDisplays.first?.activeConfig == original)
        #expect(service.snapshot.managedDisplays.first?.currentMode == original.modes.first)
        #expect(service.snapshot.managedDisplays.first?.generation == savedAndApplied.generation)
        #expect(driver.descriptors.count == 1)
    }
}

@MainActor
private final class Fixture {
    let files = TestPersistence()
    private lazy var context = files.context
    var url: URL { context.appSupportRootURL.appendingPathComponent("profiles.json") }
    let mirror = Mirror()
    lazy var driver = Driver(mirror: mirror)
    lazy var repository = reopen()
    lazy var coordinator = ExternalHiDPICompanionCoordinator(
        runtimeDriver: driver, mirrorConfigurator: mirror, physicalCatalog: mirror, repository: repository,
        userSerials: { [900_000] }
    )
    var reconnects: [UUID] = []
    var disconnections: [UUID] = []
    var panel: Mirror.Panel? {
        get { mirror.panel }
        set {
            mirror.panel = newValue
            coordinator.synchronizeConnections()
        }
    }
    var connection: UUID { mirror.panel!.connection }

    init() {
        coordinator.onDisconnected = { [weak self] id in self?.disconnections.append(id) }
        coordinator.onReconnect = { [weak self] id in self?.reconnects.append(id) }
        coordinator.synchronizeConnections()
    }

    func begin(_ scale: ExternalHiDPILogicalScale) async throws -> UUID {
        let id = UUID()
        let change = EnhancementChange.enhance(connectionID: connection, width: scale.logicalWidth, height: scale.logicalHeight)
        let result = await coordinator.apply(change, transactionID: id)
        try #require(result == .init(status: .applied))
        return id
    }

    func confirm(_ scale: ExternalHiDPILogicalScale) async throws {
        let id = try await begin(scale)
        let result = await coordinator.finish(transactionID: id, keep: true)
        try #require(result == .init(status: .applied))
    }

    func reopen() -> ExternalDisplayEnhancementRepository {
        .init(persistenceContext: context, storeURL: url)
    }

}

@MainActor
private final class Driver: VirtualDisplayRuntimeDriving {
    let mirror: Mirror
    var descriptors: [VirtualDisplayRuntimeDescriptor] = []
    var terminations: [@MainActor () -> Void] = []
    weak var lastHandle: TestVirtualDisplayHandle?
    var beforeReady: (@MainActor () -> Void)?

    init(mirror: Mirror) { self.mirror = mirror }

    func createRuntimeDisplay(descriptor: VirtualDisplayRuntimeDescriptor, onTermination: @escaping @MainActor () -> Void)
        async throws -> any VirtualDisplayRuntimeHandling {
        descriptors.append(descriptor)
        terminations.append(onTermination)
        let handle = TestVirtualDisplayHandle(descriptor: descriptor, serialNum: descriptor.serialNumber, displayID: 100 + UInt32(descriptors.count))
        let id = handle.displayID
        handle.onSwitch = { [mirror] mode in
            mirror.calls.append(.mode(id, mode.width, mode.height, mode.refreshRate, mode.isHiDPI))
            guard mirror.accept else { throw VirtualDisplayOperationError.creationFailed }
        }
        lastHandle = handle
        mirror.add(handle)
        beforeReady?()
        return handle
    }
}

@MainActor
private final class Mirror: DisplayMirrorConfiguring, PhysicalDisplayCatalogProviding {
    enum Call: Equatable {
        case physicalMode(CGDirectDisplayID)
        case mode(CGDirectDisplayID, Int, Int, Double, Bool)
        case layout([DisplayLayoutEntry])
    }

    struct Panel {
        let id: CGDirectDisplayID
        var x: Int = 2000
        var y: Int = 0
        var mirror: CGDirectDisplayID?
        var active: Bool?
        var connection = UUID()
        var modeID: Int32 = 1
        var unique = true
        var inches: Double? = 24
        weak var handle: TestVirtualDisplayHandle?

        @MainActor var snapshot: PhysicalDisplaySnapshot {
            let mode = handle?.descriptor.modes.first
            let width = mode?.width ?? 1920
            let height = mode?.height ?? 1080
            let scale = mode?.isHiDPI == true ? 2 : 1
            return .init(
                displayID: id, displayName: "Panel", vendorNumber: 1, modelNumber: 2,
                serialNumber: handle?.serialNum ?? (id == 1 ? 1 : 3), isBuiltIn: false,
                isMain: mirror == nil && x == 0 && y == 0,
                hardwareFormFactor: handle == nil ? .externalMonitor : .virtualCanvas,
                clarityKind: .enhanceableNonRetina,
                logicalWidth: width, logicalHeight: height, pixelWidth: width * scale, pixelHeight: height * scale,
                backingScaleFactor: Double(scale), refreshRateMilliHertz: 60_000, physicalDiagonalInches: inches,
                mirrorsDisplayID: mirror, stableFingerprint: id == 1 ? "main" : "panel",
                connectionID: connection, isActive: active ?? (mirror == nil), modeID: modeID, originX: x, originY: y, hasUniqueSerial: unique,
                panelPixelWidth: 1920, panelPixelHeight: 1080
            )
        }
    }

    var calls: [Call] = []
    var accept = true
    var acknowledgeWithoutChangingLayout = false
    var rejectAfterNextCommit = false
    var unreadable = false
    var driftedHostID: CGDirectDisplayID?
    var panel: Panel? = Panel(id: 40)
    var twin: Panel?
    var peer = Panel(id: 1, x: 0)
    private var hosts: [CGDirectDisplayID: Panel] = [:]

    func add(_ handle: TestVirtualDisplayHandle) {
        hosts[handle.displayID] = Panel(id: handle.displayID, x: 4000 + 2000 * hosts.count, handle: handle)
    }

    func read(_ id: CGDirectDisplayID) -> PhysicalDisplaySnapshot? {
        currentPhysicalDisplays().first { $0.displayID == id }
    }

    func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
        [peer.snapshot, panel?.snapshot, twin?.snapshot].compactMap { $0 } + hosts.values.filter { $0.handle != nil }.map(\.snapshot)
    }

    func readMode(displayID: CGDirectDisplayID, serialNumber: UInt32) -> VirtualDisplayConfig.ModeConfig? {
        guard !unreadable, let handle = hosts[displayID]?.handle, handle.serialNum == serialNumber,
              let mode = handle.descriptor.modes.first else { return nil }
        if driftedHostID == displayID {
            return .init(width: mode.width, height: mode.height, refreshRate: 30, enableHiDPI: true)
        }
        return .init(width: mode.width, height: mode.height, refreshRate: mode.refreshRate, enableHiDPI: mode.isHiDPI)
    }

    func restorePhysicalMode(_ original: PhysicalDisplaySnapshot) -> Bool {
        calls.append(.physicalMode(original.displayID))
        guard accept, let mode = original.modeID else { return false }
        panel?.modeID = mode
        return true
    }

    nonisolated func applyLayout(_ entries: [DisplayLayoutEntry]) -> Bool {
        MainActor.assumeIsolated {
            calls.append(.layout(entries))
            guard accept else { return false }
            if acknowledgeWithoutChangingLayout { return true }
            if entries.contains(where: { $0.id == twin?.id }) {
                Issue.record("An unrelated panel was targeted")
                return false
            }
            for entry in entries {
                if entry.id == panel?.id {
                    if let target = entry.mirror { panel?.mirror = target == kCGNullDirectDisplay ? nil : target }
                    if let origin = entry.origin { panel?.x = Int(origin.x); panel?.y = Int(origin.y) }
                } else if entry.id == peer.id {
                    if let origin = entry.origin { peer.x = Int(origin.x); peer.y = Int(origin.y) }
                } else if let origin = entry.origin {
                    hosts[entry.id]?.x = Int(origin.x)
                    hosts[entry.id]?.y = Int(origin.y)
                }
            }
            if rejectAfterNextCommit {
                rejectAfterNextCommit = false
                return false
            }
            return true
        }
    }
}

private final class Monitor: DisplayReconfigurationMonitoring {
    func start(handler: @escaping @MainActor () -> Void) -> Bool { true }
    func stop() {}
}
