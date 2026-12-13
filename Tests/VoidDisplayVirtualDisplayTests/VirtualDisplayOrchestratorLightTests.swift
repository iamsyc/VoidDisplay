import VoidDisplayCapabilities
import CoreGraphics
import Foundation
import Testing
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplayTestingSupport

@MainActor
@Suite(.serialized)
struct VirtualDisplayOrchestratorLightTests {
    @Test
    func independentCreationOptionsSurviveReopeningAndAnIsolatedStartupFailure() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/display-state-tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("displays.json")
        func open(_ driver: FakeOrchestratorRuntimeDriver) -> VirtualDisplayOrchestrator {
            let service = VirtualDisplayOrchestrator(
                configRepository: .init(store: VirtualDisplayStore(storeURL: file, mode: .testIsolatedWritable)),
                displayReconfigurationMonitor: DummyDisplayReconfigurationMonitor(),
                topologyInspector: StableTopologyInspector(snapshot: .init(mainDisplayID: 1102, displays: [
                    .init(id: 1102, serialNumber: 2, isManagedVirtualDisplay: true, isActive: true, isInMirrorSet: false,
                          mirrorMasterDisplayID: nil, bounds: .init(x: 0, y: 0, width: 1920, height: 1080)),
                    .init(id: 1104, serialNumber: 4, isManagedVirtualDisplay: true, isActive: true, isInMirrorSet: false,
                          mirrorMasterDisplayID: nil, bounds: .init(x: 1920, y: 0, width: 1920, height: 1080))
                ])),
                topologyRepairer: DummyDisplayTopologyRepairer(),
                managedDisplayOnlineChecker: { _ in false },
                topologyStabilityTimeout: 0.1, topologyStabilityPollInterval: 0.01,
                runtimeDriver: driver, clock: TestVirtualDisplayClock()
            )
            service.loadPersistedConfigs()
            return service
        }

        let driver = FakeOrchestratorRuntimeDriver(scriptedResults: [])
        let service = open(driver)
        var ids: [UUID] = []
        for (index, flags) in [(false, false), (false, true), (true, false), (true, true)].enumerated() {
            let result = try await service.createDisplayCommand(
                name: "Output \(index)", serialNum: UInt32(index + 1), physicalSize: .init(width: 310, height: 174),
                maxPixels: (3840, 2160), modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)],
                enableImmediately: flags.0, restoreOnLogin: flags.1
            )
            let id = try #require(result.createdConfigID)
            ids.append(id)
            #expect(service.snapshot.runningConfigIds.contains(id) == flags.0)
            #expect(service.configForEditRebuild(id)?.restoreOnLogin == flags.1)
        }
        #expect(driver.createCallCount == 2)
        try service.configManager.setPreferredPrimary(.independent(ids[3]))
        _ = try await service.disableRuntimeDisplayByConfig(ids[3])
        #expect(service.configForEditRebuild(ids[3])?.restoreOnLogin == true)
        try service.reorderConfigs(orderedIDs: [ids[0], ids[1], ids[3], ids[2]])

        let nextDriver = FakeOrchestratorRuntimeDriver(scriptedResults: [
            .failure(VirtualDisplayOperationError.creationFailed),
            .success(serialNum: 4, displayID: 1104),
            .success(serialNum: 2, displayID: 1102)
        ])
        let next = open(nextDriver)
        #expect(next.snapshot.preferredPrimary == .independent(ids[3]))
        #expect(next.snapshot.configs.map(\.id) == [ids[0], ids[1], ids[3], ids[2]])
        #expect(next.snapshot.runningConfigIds.isEmpty)
        let runID = UUID()
        for config in next.snapshot.configs {
            _ = await next.restoreVirtualDisplayForStartupCommand(.init(transactionID: UUID(), runID: runID, configID: config.id))
        }
        #expect(nextDriver.createCallCount == 2)
        #expect(next.snapshot.runningConfigIds == [ids[3]])
        #expect(next.snapshot.restoreFailures.map(\.id) == [ids[1]])
        #expect(next.snapshot.restoreFailures.first?.message.isEmpty == false)
        _ = try await next.enableRuntimeDisplay(ids[1])
        _ = try await next.enableRuntimeDisplay(ids[1])
        #expect(nextDriver.createCallCount == 3)
        #expect(next.snapshot.restoreFailures.isEmpty)
        #expect(next.snapshot.runningConfigIds == [ids[1], ids[3]])
        _ = try await next.deleteDisplayCommand(ids[3])
        let reopened = open(FakeOrchestratorRuntimeDriver(scriptedResults: []))
        #expect(reopened.snapshot.preferredPrimary == nil)
        #expect(reopened.snapshot.configs.map(\.id) == [ids[0], ids[1], ids[2]])
        #expect(reopened.snapshot.configs.map(\.restoreOnLogin) == [false, true, false])
    }

    @Test func saveOnlySerialEditKeepsTheLiveReservationUntilTheOwnerStops() async throws {
        let first = makeConfig(serial: 1, displayName: "A")
        let second = makeConfig(serial: 3, displayName: "B")
        let driver = FakeOrchestratorRuntimeDriver(scriptedResults: [])
        let sut = makeOrchestrator(store: FakeVirtualDisplayStore(), initialConfigs: [first, second], runtimeDriver: driver)
        let active = try await sut.runtimeTracker.createRuntimeDisplay(from: first)
        var pending = first
        pending.serialNum = 2
        try sut.updateConfig(pending, expectedConfigFingerprint: first.editRebuildFingerprint)
        var conflict = second
        conflict.serialNum = 1
        #expect(throws: VirtualDisplayOperationError.self) {
            try sut.updateConfig(conflict, expectedConfigFingerprint: second.editRebuildFingerprint)
        }
        #expect(sut.configForEditRebuild(second.id) == second)
        await #expect(throws: VirtualDisplayOperationError.self) {
            try await sut.createDisplayCommand(name: "C", serialNum: 1, physicalSize: first.physicalSize,
                                               maxPixels: first.maxPixelDimensions, modes: first.resolutionModes)
        }
        // The owner may undo a save-only change while its original serial is live.
        try sut.updateConfig(first, expectedConfigFingerprint: pending.editRebuildFingerprint)
        try sut.updateConfig(pending, expectedConfigFingerprint: first.editRebuildFingerprint)
        // Inject a stale saved value to exercise execution-time checks independently.
        try sut.configManager.updateConfig(conflict, expectedConfigFingerprint: second.editRebuildFingerprint)
        await #expect(throws: VirtualDisplayOperationError.self) { try await sut.enableRuntimeDisplay(second.id) }
        let other = try await sut.runtimeTracker.createRuntimeDisplay(from: second)
        await #expect(throws: VirtualDisplayOperationError.self) {
            try await sut.rebuildCoordinator.replaceHost(for: conflict)
        }
        await #expect(throws: VirtualDisplayOperationError.self) {
            try await sut.rebuildVirtualDisplay(configId: second.id)
        }
        #expect(sut.runtimeTracker.runtimeGeneration(for: first.id) == active.generation)
        #expect(sut.runtimeTracker.runtimeGeneration(for: second.id) == other.generation)
        #expect(driver.createCallCount == 2)
        _ = try await sut.disableRuntimeDisplayByConfig(first.id)
        try sut.runtimeTracker.requireAvailableSerial(1)
    }

    @Test
    func deleteFailedStartupTargetClearsOnlyItsFailureAfterPersistenceSucceeds() async throws {
        let configs = [makeConfig(serial: 1, displayName: "A"), makeConfig(serial: 2, displayName: "B")]
        let store = FakeVirtualDisplayStore()
        let driver = FakeOrchestratorRuntimeDriver(scriptedResults: [
            .failure(VirtualDisplayOperationError.creationFailed), .failure(VirtualDisplayOperationError.creationFailed)
        ])
        let sut = makeOrchestrator(store: store, initialConfigs: configs, runtimeDriver: driver)
        for config in configs { _ = await sut.restoreVirtualDisplayForStartupCommand(startupRestoreRequest(config: config)) }
        #expect(sut.snapshot.restoreFailures.map(\.id) == configs.map(\.id))
        store.saveError = CocoaError(.fileWriteNoPermission)
        await #expect(throws: VirtualDisplayDeleteCommandFailure.self) { try await sut.deleteDisplayCommand(configs[0].id) }
        #expect(sut.snapshot.restoreFailures.map(\.id) == configs.map(\.id))
        store.saveError = nil
        _ = try await sut.deleteDisplayCommand(configs[0].id)
        #expect(sut.snapshot.restoreFailures.map(\.id) == [configs[1].id])
    }

    @Test
    func explicitOrderReordersAndPersists() throws {
        let store = FakeVirtualDisplayStore()
        let configA = makeConfig(serial: 1, displayName: "A")
        let configB = makeConfig(serial: 2, displayName: "B")
        let sut = makeOrchestrator(store: store, initialConfigs: [configA, configB])

        let moved = try sut.reorderConfigs(orderedIDs: [configB.id, configA.id])

        #expect(moved)
        #expect(sut.snapshot.configs.map(\.id) == [configB.id, configA.id])
        #expect(store.savedConfigs.count == 1)
        #expect(store.savedConfigs.last?.first?.id == configB.id)
    }

    @Test
    func unchangedOrderDoesNotPersist() throws {
        let store = FakeVirtualDisplayStore()
        let configA = makeConfig(serial: 1, displayName: "A")
        let configB = makeConfig(serial: 2, displayName: "B")
        let sut = makeOrchestrator(store: store, initialConfigs: [configA, configB])

        let moved = try sut.reorderConfigs(orderedIDs: [configA.id, configB.id])

        #expect(moved == false)
        #expect(store.savedConfigs.isEmpty)
    }

    @Test
    func reorderPreservesExistingPrimaryAndAllLoginPreferences() throws {
        let store = FakeVirtualDisplayStore()
        var disabledA = makeConfig(serial: 11, displayName: "Disabled A")
        var disabledB = makeConfig(serial: 12, displayName: "Disabled B")
        let enabledC = makeConfig(serial: 13, displayName: "Enabled C")
        let enabledD = makeConfig(serial: 14, displayName: "Enabled D")
        disabledA.restoreOnLogin = false
        disabledB.restoreOnLogin = false
        let sut = makeOrchestrator(store: store, initialConfigs: [disabledA, disabledB, enabledC, enabledD])

        try sut.configManager.setPreferredPrimary(.independent(enabledC.id))
        let moved = try sut.reorderConfigs(orderedIDs: [disabledA.id, disabledB.id, enabledD.id])

        #expect(moved)
        #expect(sut.snapshot.configs == [disabledA, disabledB, enabledD, enabledC])
        #expect(sut.snapshot.preferredPrimary == .independent(enabledC.id))
        #expect(store.savedSettings.last?.preferredPrimary == .independent(enabledC.id))
        #expect(store.savedConfigs.count == 2)
    }

    @Test
    func updateConfigPersistsReplacement() throws {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 9, displayName: "Old")
        let sut = makeOrchestrator(store: store, initialConfigs: [config])

        var updated = config
        updated.displayName = "New"
        try sut.updateConfig(updated, expectedConfigFingerprint: config.editRebuildFingerprint)

        #expect(sut.snapshot.configs.first?.displayName == "New")
        #expect(store.savedConfigs.count == 1)
        #expect(store.savedConfigs.last?.first?.displayName == "New")
    }

    @Test
    func setRestoreOnLoginPersistsDisabledPreference() throws {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 25, displayName: "用户配置 25")
        let sut = makeOrchestrator(store: store, initialConfigs: [config])

        try sut.setRestoreOnLogin(config.id, enabled: false)

        #expect(store.savedConfigs.count == 1)
        #expect(sut.snapshot.configs.first?.restoreOnLogin == false)
        #expect(sut.snapshot.configs.first?.displayName == "用户配置 25")
    }

    @Test
    func reenablingFormerMainLeavesThePeerHostAndGenerationAlive() async throws {
        let mainID: CGDirectDisplayID = 9001
        let peerID: CGDirectDisplayID = 9002
        var configMain = makeConfig(serial: 125, displayName: "Main")
        var configPeer = makeConfig(serial: 126, displayName: "Peer")
        configMain.restoreOnLogin = false
        configPeer.restoreOnLogin = false
        let driver = FakeOrchestratorRuntimeDriver(
            scriptedResults: [
                .success(serialNum: configMain.serialNum, displayID: mainID),
                .success(serialNum: configPeer.serialNum, displayID: peerID),
                .success(serialNum: configMain.serialNum, displayID: mainID)
            ]
        )
        let snapshot = DisplayTopologySnapshot(
            mainDisplayID: mainID,
            displays: [
                .init(
                    id: mainID,
                    serialNumber: configMain.serialNum,
                    isManagedVirtualDisplay: true,
                    isActive: true,
                    isInMirrorSet: false,
                    mirrorMasterDisplayID: nil,
                    bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
                ),
                .init(
                    id: peerID,
                    serialNumber: configPeer.serialNum,
                    isManagedVirtualDisplay: true,
                    isActive: true,
                    isInMirrorSet: false,
                    mirrorMasterDisplayID: nil,
                    bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080)
                )
            ]
        )
        let sut = makeOrchestrator(
            store: FakeVirtualDisplayStore(),
            initialConfigs: [configMain, configPeer],
            inspector: StableTopologyInspector(snapshot: snapshot),
            runtimeDriver: driver
        )

        try sut.setRestoreOnLogin(configMain.id, enabled: true)
        _ = try await sut.enableRuntimeDisplay(configMain.id)
        try sut.setRestoreOnLogin(configPeer.id, enabled: true)
        _ = try await sut.enableRuntimeDisplay(configPeer.id)
        #expect(driver.createCallCount == 2)

        let peerGeneration = try #require(sut.runtimeTracker.runtimeGeneration(for: configPeer.id))
        let mainGeneration = try #require(sut.runtimeTracker.runtimeGeneration(for: configMain.id))
        try sut.setRestoreOnLogin(configMain.id, enabled: false)
        _ = try await sut.disableRuntimeDisplayByConfig(configMain.id)
        try sut.setRestoreOnLogin(configMain.id, enabled: true)
        _ = try await sut.enableRuntimeDisplay(configMain.id)

        #expect(driver.createCallCount == 3)
        #expect(sut.runtimeTracker.runtimeGeneration(for: configPeer.id) == peerGeneration)
        #expect(sut.runtimeTracker.runtimeGeneration(for: configMain.id) != mainGeneration)
        #expect(Set(sut.snapshot.runningConfigIds) == Set([configMain.id, configPeer.id]))
        #expect(sut.snapshot.runtimeDisplayID(for: configMain.id) == mainID)
        #expect(sut.snapshot.runtimeDisplayID(for: configPeer.id) == peerID)
    }

    @Test
    func enableRuntimeDisplayRequiresTrueOfflineConfirmationBeforeRecreate() async throws {
        let store = FakeVirtualDisplayStore()
        let driver = FakeOrchestratorRuntimeDriver(
            scriptedResults: [.success(serialNum: 41, displayID: 941)]
        )
        var config = makeConfig(serial: 41, displayName: "Needs Offline")
        config.restoreOnLogin = false
        var displayOnline = false
        let sut = makeOrchestrator(
            store: store,
            initialConfigs: [config],
            inspector: StableTopologyInspector(
                snapshot: DisplayTopologySnapshot(
                    mainDisplayID: 941,
                    displays: [
                        DisplayTopologySnapshot.DisplayInfo(
                            id: 941,
                            serialNumber: 41,
                            isManagedVirtualDisplay: true,
                            isActive: true,
                            isInMirrorSet: false,
                            mirrorMasterDisplayID: nil,
                            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
                        )
                    ]
                )
            ),
            managedDisplayOnlineChecker: { _ in displayOnline },
            runtimeDriver: driver
        )

        try sut.setRestoreOnLogin(config.id, enabled: true)
        _ = try await sut.enableRuntimeDisplay(config.id)
        #expect(driver.createCallCount == 1)

        displayOnline = true
        try sut.setRestoreOnLogin(config.id, enabled: false)
        _ = try await sut.disableRuntimeDisplayByConfig(config.id)
        try sut.setRestoreOnLogin(config.id, enabled: true)

        do {
            _ = try await sut.enableRuntimeDisplay(config.id)
            Issue.record("Expected enable to fail when prior display remains online.")
        } catch let error as VirtualDisplayOperationError {
            guard case .teardownTimedOut = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        #expect(driver.createCallCount == 1)
    }

    @Test
    func createDisplayCommandSuccessReturnsCommandFacts() async throws {
        let store = FakeVirtualDisplayStore()
        let driver = FakeOrchestratorRuntimeDriver(
            scriptedResults: [.success(serialNum: 50, displayID: 950)]
        )
        let sut = makeOrchestrator(store: store, runtimeDriver: driver)

        let result = try await sut.createDisplayCommand(
            name: "Created",
            serialNum: 50,
            physicalSize: CGSize(width: 300, height: 200),
            maxPixels: (width: 1920, height: 1080),
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)]
        )

        #expect(result.createdConfigID != nil)
        #expect(result.persistenceOutcome == .saved)
        #expect(result.runtimeCreationOutcome == .succeeded)
        #expect(result.rollbackOutcome == .notAttempted)
        #expect(sut.snapshot.runtimeDisplayIDByConfigId[result.createdConfigID!] == 950)
    }

    @Test
    func createDisplayCommandRuntimeFailureRollsBackConfigAndReportsFacts() async {
        let store = FakeVirtualDisplayStore()
        let driver = FakeOrchestratorRuntimeDriver(
            scriptedResults: [.failure(VirtualDisplayOperationError.creationFailed)]
        )
        let sut = makeOrchestrator(store: store, runtimeDriver: driver)

        do {
            _ = try await sut.createDisplayCommand(
                name: "Rollback OK",
                serialNum: 51,
                physicalSize: CGSize(width: 300, height: 200),
                maxPixels: (width: 1920, height: 1080),
                modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)]
            )
            Issue.record("Expected creationFailed error.")
        } catch let error as VirtualDisplayCreateCommandFailure {
            #expect(error.reason == "runtime_creation_failed")
            #expect(error.result.createdConfigID != nil)
            #expect(error.result.persistenceOutcome == .rolledBack)
            #expect(error.result.runtimeCreationOutcome == .failed)
            #expect(error.result.rollbackOutcome == .rolledBack)
            guard let underlying = error.underlyingError as? VirtualDisplayOperationError,
                  case .creationFailed = underlying
            else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
        #expect(store.savedConfigs.count == 2)
        #expect(store.savedConfigs.last?.isEmpty == true)
        #expect(sut.snapshot.configs.isEmpty)
        #expect(sut.snapshot.runningConfigIds.isEmpty)
    }

    @Test
    func deleteDisplayCommandMissingConfigFailsConfigNotFound() async {
        let sut = makeOrchestrator(store: FakeVirtualDisplayStore())
        let missingID = UUID()

        do {
            _ = try await sut.deleteDisplayCommand(missingID)
            Issue.record("Expected config_not_found failure.")
        } catch let error as VirtualDisplayDeleteCommandFailure {
            #expect(error.reason == "config_not_found")
            #expect(error.result.configID == missingID)
            #expect(error.result.persistenceOutcome == .notAttempted)
            #expect(error.result.runtimeTrackingClearOutcome == .notAttempted)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test
    func deleteDisplayCommandClearsConfigAndPersists() async throws {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 12, displayName: "Destroy")
        let sut = makeOrchestrator(store: store, initialConfigs: [config])

        let result = try await sut.deleteDisplayCommand(config.id)

        #expect(store.savedConfigs.count == 1)
        #expect(sut.snapshot.configs.isEmpty)
        #expect(sut.snapshot.runtimeDisplayID(for: config.id) == nil)
        #expect(result.configID == config.id)
        #expect(result.persistenceOutcome == .saved)
        #expect(result.runtimeTrackingClearOutcome == .cleared)
    }

    @Test(arguments: [false, true])
    func releaseFailureAfterClearingTrackingNeverReportsSuccess(deleting: Bool) async throws {
        let store = FakeVirtualDisplayStore()
        let target = makeConfig(serial: 11, displayName: "Target")
        let peer = makeConfig(serial: 12, displayName: "Peer")
        let driver = FakeOrchestratorRuntimeDriver(scriptedResults: [])
        let sut = makeOrchestrator(store: store, initialConfigs: [target, peer], runtimeDriver: driver)
        let survivor = try await sut.runtimeTracker.createRuntimeDisplay(from: peer)
        var releases = 0
        driver.beforeRelease = {
            releases += 1
            throw VirtualDisplayOperationError.teardownTimedOut
        }
        let original = try await sut.runtimeTracker.createRuntimeDisplay(from: target)
        if deleting {
            do {
                _ = try await sut.deleteDisplayCommand(target.id)
                Issue.record("Delete unexpectedly succeeded after the host release failed.")
            } catch let error as VirtualDisplayDeleteCommandFailure {
                #expect(error.reason == "runtime_release_failed")
                #expect(error.result.configID == target.id)
                #expect(error.result.targetWasRunning)
                #expect(error.result.preDisplayID == original.displayID)
                #expect(error.result.postDisplayID == nil)
                #expect(error.result.persistenceOutcome == .saved)
                #expect(error.result.virtualDisplayCommandOutcome == .failed)
                #expect(error.result.runtimeTrackingClearOutcome == .cleared)
                guard let underlying = error.underlyingError as? VirtualDisplayOperationError,
                      case .teardownTimedOut = underlying else {
                    Issue.record("Delete did not preserve the host release error.")
                    return
                }
            }
            #expect(store.savedConfigs == [[peer]])
            #expect(sut.snapshot.configs == [peer])
            #expect(sut.runtimeTracker.runtimeGeneration(for: target.id) == nil)
        } else {
            do {
                _ = try await sut.disableRuntimeDisplayByConfig(target.id)
                Issue.record("Disable unexpectedly succeeded after the host release failed.")
            } catch VirtualDisplayOperationError.teardownTimedOut {
                #expect(sut.runtimeTracker.runtimeGeneration(for: target.id) == original.generation)
            }
            #expect(store.savedConfigs.isEmpty)
            #expect(sut.snapshot.configs == [target, peer])
        }
        #expect(releases == 1)
        #expect(sut.snapshot.runningConfigIds == [peer.id])
        #expect(sut.snapshot.runtimeDisplayID(for: target.id) == nil)
        #expect(sut.snapshot.runtimeDisplayID(for: peer.id) == survivor.displayID)
        #expect(sut.runtimeTracker.runtimeGeneration(for: peer.id) == survivor.generation)
    }

    @Test
    func resetAllVirtualDisplayDataClearsStateAndResetsStore() throws {
        let store = FakeVirtualDisplayStore()
        let configs = [makeConfig(serial: 1, displayName: "A"), makeConfig(serial: 2, displayName: "B")]
        let sut = makeOrchestrator(store: store, initialConfigs: configs)

        let removed = try sut.resetAllVirtualDisplayData()

        #expect(removed == 2)
        #expect(sut.snapshot.configs.isEmpty)
        #expect(sut.snapshot.restoreFailures.isEmpty)
        #expect(store.resetCallCount == 1)
        #expect(store.savedConfigs.isEmpty)
    }

    @Test
    func resetDuringRebuildRetryDoesNotRecreateRemovedConfig() async throws {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 63, displayName: "Reset During Retry")
        let driver = FakeOrchestratorRuntimeDriver(
            scriptedResults: [
                .failure(VirtualDisplayOperationError.creationFailed),
                .success(serialNum: config.serialNum, displayID: 963)
            ]
        )
        let clock = ResettingVirtualDisplayClock()
        let sut = makeOrchestrator(
            store: store,
            initialConfigs: [config],
            runtimeDriver: driver,
            clock: clock
        )
        var createCallCountAtReset = 0
        var resetResult: Result<Int, Error>?
        clock.onFirstSleep = {
            createCallCountAtReset = driver.createCallCount
            resetResult = Result { try sut.resetAllVirtualDisplayData() }
        }

        do {
            try await sut.rebuildVirtualDisplay(configId: config.id)
            Issue.record("Expected rebuild to stop after reset removed its configuration.")
        } catch let error as VirtualDisplayOperationError {
            guard case .configNotFound = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        #expect(createCallCountAtReset == 1)
        #expect(try resetResult?.get() == 1)
        #expect(driver.createCallCount == 1)
        #expect(sut.snapshot.configs.isEmpty)
        #expect(sut.snapshot.runningConfigIds.isEmpty)
    }

    @Test
    func startupRestoreCommandRestoresSingleDesiredConfig() async {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 64, displayName: "Desired")
        let driver = FakeOrchestratorRuntimeDriver(
            scriptedResults: [.success(serialNum: 64, displayID: 964)]
        )
        let sut = makeOrchestrator(
            store: store,
            initialConfigs: [config],
            runtimeDriver: driver
        )

        let result = await sut.restoreVirtualDisplayForStartupCommand(
            startupRestoreRequest(config: config)
        )

        #expect(result.configID == config.id)
        #expect(result.restoreOutcome == .succeeded)
        #expect(result.postDisplayID == 964)
        #expect(sut.snapshot.runningConfigIds == [config.id])
        #expect(driver.createCallCount == 1)
        #expect(sut.snapshot.restoreFailures.isEmpty)
    }

    @Test
    func absenceOfPrimaryPreferenceDoesNotTriggerSelection() {
        let sut = makeOrchestrator(store: FakeVirtualDisplayStore())
        #expect(sut.restorePreferredPrimary(after: nil) == nil)
    }

    @Test
    func nextAvailableSerialNumberSkipsExisting() {
        let configA = makeConfig(serial: 1, displayName: "One")
        let configB = makeConfig(serial: 3, displayName: "Three")
        let sut = makeOrchestrator(store: FakeVirtualDisplayStore(), initialConfigs: [configA, configB])

        let next = sut.nextAvailableSerialNumber()

        #expect(next == 2)
    }
}

// MARK: - Helpers

private extension VirtualDisplayOrchestratorLightTests {
    func makeOrchestrator(
        store: FakeVirtualDisplayStore,
        initialConfigs: [VirtualDisplayConfig] = [],
        inspector: any DisplayTopologyInspecting = DummyDisplayTopologyInspector(),
        managedDisplayOnlineChecker: @escaping (UInt32) -> Bool = { _ in false },
        runtimeDriver: (any VirtualDisplayRuntimeDriving)? = nil,
        clock: any VirtualDisplayClocking = TestVirtualDisplayClock(),
        loadOnInit: Bool = true
    ) -> VirtualDisplayOrchestrator {
        store.nextLoadConfigs = initialConfigs
        let repository = VirtualDisplayConfigRepository(store: store, reportFailure: nil)
        let orchestrator = VirtualDisplayOrchestrator(
            configRepository: repository,
            displayReconfigurationMonitor: DummyDisplayReconfigurationMonitor(),
            topologyInspector: inspector,
            topologyRepairer: DummyDisplayTopologyRepairer(),
            managedDisplayOnlineChecker: managedDisplayOnlineChecker,
            topologyStabilityTimeout: 0.1,
            topologyStabilityPollInterval: 0.01,
            rebuildRuntimeDisplayHook: nil,
            runtimeDriver: runtimeDriver ?? TestVirtualDisplayRuntimeDriver(),
            clock: clock
        )
        if loadOnInit {
            orchestrator.loadPersistedConfigs()
        }
        return orchestrator
    }

    func makeConfig(serial: UInt32, displayName: String) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            id: UUID(),
            displayName: displayName,
            serialNum: serial,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [
                .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)
            ],
            restoreOnLogin: true
        )
    }

    func startupRestoreRequest(config: VirtualDisplayConfig) -> VirtualDisplayStartupRestoreCommandRequest {
        return VirtualDisplayStartupRestoreCommandRequest(
            transactionID: UUID(),
            runID: UUID(),
            configID: config.id
        )
    }

}

@MainActor
private final class ResettingVirtualDisplayClock: VirtualDisplayClocking {
    var onFirstSleep: (() -> Void)?

    private var currentTime: TimeInterval = 0
    private var didRunFirstSleep = false

    func now() -> TimeInterval {
        currentTime
    }

    func sleep(for duration: Duration) async {
        if !didRunFirstSleep {
            didRunFirstSleep = true
            onFirstSleep?()
        }
        let components = duration.components
        currentTime += max(
            0,
            Double(components.seconds) +
                Double(components.attoseconds) / 1_000_000_000_000_000_000
        )
        await Task.yield()
    }
}

@MainActor
private final class DummyDisplayReconfigurationMonitor: DisplayReconfigurationMonitoring {
    @discardableResult
    func start(handler: @escaping @MainActor () -> Void) -> Bool {
        handler()
        return true
    }

    func stop() {}
}

private final class DummyDisplayTopologyInspector: DisplayTopologyInspecting {
    func snapshot(
        trackedManagedSerials: Set<UInt32>,
        managedVendorID: UInt32,
        managedProductID: UInt32
    ) -> DisplayTopologySnapshot? {
        nil
    }
}

private final class DummyDisplayTopologyRepairer: DisplayTopologyRepairing {
    func repair(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID],
        anchorDisplayID: CGDirectDisplayID
    ) -> Bool {
        true
    }
}

private final class StableTopologyInspector: DisplayTopologyInspecting {
    private let snapshotValue: DisplayTopologySnapshot

    init(snapshot: DisplayTopologySnapshot) {
        self.snapshotValue = snapshot
    }

    func snapshot(
        trackedManagedSerials _: Set<UInt32>,
        managedVendorID _: UInt32,
        managedProductID _: UInt32
    ) -> DisplayTopologySnapshot? {
        return snapshotValue
    }
}

@MainActor
private final class FakeOrchestratorRuntimeDriver: VirtualDisplayRuntimeDriving {
    enum CreateResult {
        case success(serialNum: UInt32, displayID: CGDirectDisplayID)
        case failure(Error)
    }

    private let scriptedResults: [CreateResult]
    private var nextIndex = 0

    private(set) var createCallCount = 0
    var beforeRelease: (() throws -> Void)?

    init(scriptedResults: [CreateResult]) {
        self.scriptedResults = scriptedResults
    }

    func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor,
        onTermination _: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling {
        createCallCount += 1
        let result: CreateResult
        if scriptedResults.indices.contains(nextIndex) {
            result = scriptedResults[nextIndex]
        } else {
            result = .success(
                serialNum: descriptor.serialNumber,
                displayID: CGDirectDisplayID(12_000 + createCallCount)
            )
        }
        nextIndex += 1

        switch result {
        case .success(let serialNum, let displayID):
            let handle = TestVirtualDisplayHandle(descriptor: descriptor, serialNum: serialNum, displayID: displayID)
            handle.beforeRelease = beforeRelease
            return handle
        case .failure(let error):
            throw error
        }
    }
}
