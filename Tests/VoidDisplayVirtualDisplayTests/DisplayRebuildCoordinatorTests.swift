import VoidDisplayCapabilities
@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplayTestingSupport
import CoreGraphics
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct DisplayRebuildCoordinatorTests {
    @Test(arguments: [UInt32(0), 1, 2, 3])
    func targetCreationFailureLeavesEveryPeerRunning(failedSerial: UInt32) async throws {
        let configs = (1...3).map { makeConfig(serial: UInt32($0), restoreOnLogin: true) }
        let target = configs.first { $0.serialNum == failedSerial } ?? configs[0]
        let peers = configs.filter { $0.id != target.id }
        let driver = RebuildDriver()
        let harness = makeHarness(configs: configs, snapshots: [runningSnapshot(configs)], runtimeDriver: driver)
        let tracker = harness.runtimeTracker
        for config in configs { try await tracker.createRuntimeDisplay(from: config) }
        let generations = peers.map { tracker.runtimeGeneration(for: $0.id) }
        let previous = tracker.runtimeGeneration(for: target.id)
        harness.configManager.recordRestoreResult(for: target, failure: VirtualDisplayOperationError.creationFailed)
        driver.beforeCreate = { descriptor in
            if descriptor.serialNumber == failedSerial { throw VirtualDisplayOperationError.creationFailed }
        }
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: target.id)
            #expect(failedSerial == 0)
        } catch let error as VirtualDisplayOperationError {
            #expect(failedSerial != 0)
            // Unconfirmed termination exhausts the extended creation retry policy.
            guard case .teardownTimedOut = error else { Issue.record("Unexpected error: \(error)"); return }
        }
        let attempts = failedSerial == 0 ? 1 : 10
        #expect(driver.createdSerials == [1, 2, 3] + Array(repeating: target.serialNum, count: attempts))
        #expect(tracker.runningConfigIDs() == Set((failedSerial == 0 ? configs : peers).map(\.id)))
        #expect(peers.map { tracker.runtimeGeneration(for: $0.id) } == generations)
        for peer in peers {
            #expect(tracker.activeConfig(for: peer.id) == peer)
            #expect(tracker.runtimeDisplayID(for: peer.id) == 2000 + peer.serialNum)
        }
        #expect(harness.configManager.restoreFailureList().map(\.serialNum) == (failedSerial == 0 ? [] : [failedSerial]))
        if failedSerial == 0 {
            #expect(tracker.runtimeGeneration(for: target.id) != previous)
            #expect(harness.snapshotProvider.readCount > 1)
        }
    }

    @Test func failedPeerModeRestorationStopsReplacementBeforeStartingANewHost() async throws {
        let configs = (1...3).map { makeConfig(serial: UInt32($0), restoreOnLogin: true) }
        let driver = RebuildDriver()
        driver.beforeRelease = { throw VirtualDisplayOperationError.creationFailed }
        let harness = makeHarness(configs: configs, snapshots: [runningSnapshot(configs)], runtimeDriver: driver)
        for config in configs { try await harness.runtimeTracker.createRuntimeDisplay(from: config) }
        let peers = configs.dropFirst().map(\.id)
        let generations = peers.map { harness.runtimeTracker.runtimeGeneration(for: $0) }
        await #expect(throws: VirtualDisplayOperationError.self) {
            try await harness.coordinator.rebuildVirtualDisplay(configId: configs[0].id)
        }
        #expect(driver.createdSerials == [1, 2, 3])
        #expect(harness.runtimeTracker.runningConfigIDs() == Set(peers))
        #expect(peers.map { harness.runtimeTracker.runtimeGeneration(for: $0) } == generations)
    }

    @Test func mainReplacementPropagatesTheOriginalCreationError() async throws {
        let configs = (1...3).map { makeConfig(serial: UInt32($0), restoreOnLogin: true) }
        var attempted: [UUID] = []
        let harness = makeHarness(configs: configs, snapshots: [runningSnapshot(configs)]) { config, _, _ in
            attempted.append(config.id)
            throw NSError(domain: "HostCreate", code: Int(config.serialNum))
        }
        for config in configs {
            harness.runtimeTracker.markConfigRunning(configId: config.id, generation: 1, runtimeDisplayID: 2000 + config.serialNum)
        }
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: configs[0].id)
            Issue.record("Expected a creation failure")
        } catch {
            #expect((error as NSError).domain == "HostCreate")
            #expect((error as NSError).code == 1)
        }
        #expect(attempted == [configs[0].id])
        #expect(harness.runtimeTracker.runningConfigIDs() == Set(configs.dropFirst().map(\.id)))
        #expect(harness.repairer.callCount == 0)
    }

    @Test(arguments: ["reset", "deleteCurrent", "deletePeer"])
    func replacementDoesNotRecreateRemovedConfigurations(action: String) async throws {
        let configs = (1...3).map { makeConfig(serial: UInt32($0), restoreOnLogin: true) }
        let driver = RebuildDriver()
        let remaining = action == "deletePeer" ? [configs[0], configs[2]] : configs
        let harness = makeHarness(configs: configs, snapshots: [runningSnapshot(configs), runningSnapshot(remaining)],
                                  runtimeDriver: driver)
        for config in configs { try await harness.runtimeTracker.createRuntimeDisplay(from: config) }
        driver.beforeCreate = { _ in
            switch action {
            case "reset":
                try harness.configManager.resetAll()
                harness.runtimeTracker.resetAll()
            case "deleteCurrent":
                try harness.configManager.removeConfig(configs[0].id)
            default:
                try harness.configManager.removeConfig(configs[1].id)
                harness.runtimeTracker.clearRuntimeTracking(configId: configs[1].id, keepGeneration: false)
            }
        }
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: configs[0].id)
            #expect(action == "deletePeer")
        } catch {
            #expect(action != "deletePeer")
            if !(error is CancellationError) {
                guard let operationError = error as? VirtualDisplayOperationError,
                      case .configNotFound = operationError else { Issue.record("Unexpected error: \(error)"); return }
            }
        }
        #expect(driver.createdSerials == [1, 2, 3, 1])
        if action == "deletePeer" {
            #expect(harness.runtimeTracker.runningConfigIDs() == Set(remaining.map(\.id)))
            #expect(!harness.runtimeTracker.isVirtualDisplayRunning(configId: configs[1].id))
        } else if action == "deleteCurrent" {
            #expect(harness.runtimeTracker.runningConfigIDs() == Set(configs.dropFirst().map(\.id)))
        } else {
            #expect(harness.runtimeTracker.runningConfigIDs().isEmpty)
        }
    }

    @Test func cancellingMainReplacementLeavesPeersUntouched() async throws {
        let configs = (1...3).map { makeConfig(serial: UInt32($0), restoreOnLogin: true) }
        let driver = RebuildDriver()
        let harness = makeHarness(configs: configs, snapshots: [runningSnapshot(configs)], runtimeDriver: driver)
        for config in configs { try await harness.runtimeTracker.createRuntimeDisplay(from: config) }
        let peers = configs.dropFirst()
        let generations = peers.map { harness.runtimeTracker.runtimeGeneration(for: $0.id) }
        var resumeCreation: CheckedContinuation<Void, Never>?
        driver.beforeCreate = { _ in
            await withCheckedContinuation { resumeCreation = $0 }
            try Task.checkCancellation()
        }
        let task = Task {
            try await harness.coordinator.rebuildVirtualDisplay(configId: configs[0].id)
        }
        while resumeCreation == nil { await Task.yield() }
        task.cancel()
        resumeCreation?.resume()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(driver.createdSerials == [1, 2, 3, 1])
        #expect(harness.runtimeTracker.runningConfigIDs() == Set(peers.map(\.id)))
        #expect(peers.map { harness.runtimeTracker.runtimeGeneration(for: $0.id) } == generations)
    }

    @Test
    func ensureHealthyTopologyMirrorCollapseTriggersRepairAndKeepsCurrentMainAsAnchor() async throws {
        let displayA: CGDirectDisplayID = 201
        let displayB: CGDirectDisplayID = 202
        let collapsed = makeSnapshot(
            main: displayB,
            displays: [
                makeDisplayInfo(id: displayA, serial: 1, managed: true, inMirrorSet: true, mirrorMasterID: displayB),
                makeDisplayInfo(id: displayB, serial: 2, managed: true, inMirrorSet: true, mirrorMasterID: nil)
            ]
        )
        let expanded = makeSnapshot(
            main: displayB,
            displays: [
                makeDisplayInfo(id: displayA, serial: 1, managed: true),
                makeDisplayInfo(
                    id: displayB,
                    serial: 2,
                    managed: true,
                    bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080)
                )
            ]
        )
        let harness = makeHarness(
            configs: [makeConfig(serial: 1, restoreOnLogin: true), makeConfig(serial: 2, restoreOnLogin: true)],
            snapshots: [collapsed, collapsed, collapsed, expanded, expanded, expanded]
        )
        for (config, displayID) in zip(harness.configManager.allConfigs(), [displayA, displayB]) {
            harness.runtimeTracker.markConfigRunning(configId: config.id, generation: 1, runtimeDisplayID: displayID)
        }

        try await harness.coordinator.ensureHealthyTopologyAfterEnable()

        #expect(harness.repairer.callCount >= 1)
        #expect(harness.repairer.lastAnchorDisplayID == displayB)
        #expect(Set(harness.repairer.lastManagedDisplayIDs) == Set([displayA, displayB]))
    }

    @Test
    func ensureHealthyTopologyFastModeSkipsRepairForStablePureVirtualTopology() async throws {
        let displayA: CGDirectDisplayID = 490
        let displayB: CGDirectDisplayID = 491
        let expanded = makeSnapshot(
            main: displayB,
            displays: [
                makeDisplayInfo(id: displayA, serial: 1, managed: true),
                makeDisplayInfo(
                    id: displayB,
                    serial: 2,
                    managed: true,
                    bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080)
                )
            ]
        )
        let harness = makeHarness(
            configs: [makeConfig(serial: 1, restoreOnLogin: true), makeConfig(serial: 2, restoreOnLogin: true)],
            snapshots: [expanded, expanded, expanded]
        )
        for (config, displayID) in zip(harness.configManager.allConfigs(), [displayA, displayB]) {
            harness.runtimeTracker.markConfigRunning(configId: config.id, generation: 1, runtimeDisplayID: displayID)
        }

        try await harness.coordinator.ensureHealthyTopologyAfterEnable(recoveryMode: .fast)

        #expect(harness.repairer.callCount == 0)
    }

    @Test
    func mainReplacementKeepsSecondaryGenerationAndChecksStableTopology() async throws {
        let mainID: CGDirectDisplayID = 101
        let secondID: CGDirectDisplayID = 102

        let configA = makeConfig(serial: 1, restoreOnLogin: true)
        let configB = makeConfig(serial: 2, restoreOnLogin: true)
        let stableSnapshot = makeSnapshot(
            main: mainID,
            displays: [
                makeDisplayInfo(id: mainID, serial: 1, managed: true),
                makeDisplayInfo(id: secondID, serial: 2, managed: true, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
            ]
        )

        var rebuiltOrder: [UUID] = []
        var terminationFlags: [Bool] = []
        let harness = makeHarness(
            configs: [configA, configB],
            snapshots: Array(repeating: stableSnapshot, count: 120),
            hook: { config, terminationConfirmed, runtimeTracker in
                rebuiltOrder.append(config.id)
                terminationFlags.append(terminationConfirmed)
                let runtimeID = config.id == configA.id ? mainID : secondID
                runtimeTracker.markConfigRunning(
                    configId: config.id,
                    generation: UInt64(100 + rebuiltOrder.count),
                    runtimeDisplayID: runtimeID
                )
            }
        )
        harness.runtimeTracker.markConfigRunning(configId: configA.id, generation: 11, runtimeDisplayID: mainID)
        harness.runtimeTracker.markConfigRunning(configId: configB.id, generation: 12, runtimeDisplayID: secondID)

        try await harness.coordinator.rebuildVirtualDisplay(configId: configA.id)
        #expect(rebuiltOrder == [configA.id])
        #expect(terminationFlags == [false])
        #expect(harness.runtimeTracker.runtimeGeneration(for: configA.id) == 101)
        #expect(harness.runtimeTracker.runtimeGeneration(for: configB.id) == 12)
        #expect(harness.runtimeTracker.runtimeDisplayID(for: configB.id) == secondID)
        #expect(harness.snapshotProvider.readCount >= 7)
    }

    @Test
    func rebuildVirtualDisplaySingleTargetUsesQuickOfflineBranch() async throws {
        let targetID: CGDirectDisplayID = 811
        let mainID: CGDirectDisplayID = 999

        let config = makeConfig(serial: 11, restoreOnLogin: true)
        let stableSnapshot = makeSnapshot(
            main: mainID,
            displays: [
                makeDisplayInfo(id: targetID, serial: 11, managed: true),
                makeDisplayInfo(id: mainID, serial: 90, managed: false, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
            ]
        )

        var hookTerminationFlag: Bool?
        let harness = makeHarness(
            configs: [config],
            snapshots: Array(repeating: stableSnapshot, count: 80),
            hook: { rebuiltConfig, terminationConfirmed, runtimeTracker in
                hookTerminationFlag = terminationConfirmed
                runtimeTracker.markConfigRunning(
                    configId: rebuiltConfig.id,
                    generation: 201,
                    runtimeDisplayID: targetID
                )
            }
        )
        harness.runtimeTracker.markConfigRunning(configId: config.id, generation: 99, runtimeDisplayID: targetID)

        try await harness.coordinator.rebuildVirtualDisplay(configId: config.id)

        #expect(hookTerminationFlag == false)
    }

    @Test
    func stoppedTargetStartsWithoutRecreatingItsRunningPeer() async throws {
        let mainID: CGDirectDisplayID = 1301
        let peerID: CGDirectDisplayID = 1302
        let configA = makeConfig(serial: 31, restoreOnLogin: true)
        let configB = makeConfig(serial: 32, restoreOnLogin: true)
        let stableSnapshot = makeSnapshot(
            main: mainID,
            displays: [
                makeDisplayInfo(id: mainID, serial: configA.serialNum, managed: true),
                makeDisplayInfo(
                    id: peerID,
                    serial: configB.serialNum,
                    managed: true,
                    bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080)
                )
            ]
        )

        var rebuiltOrder: [UUID] = []
        let harness = makeHarness(
            configs: [configA, configB],
            snapshots: Array(repeating: stableSnapshot, count: 120),
            hook: { config, _, runtimeTracker in
                rebuiltOrder.append(config.id)
                let runtimeID = config.id == configA.id ? mainID : peerID
                runtimeTracker.markConfigRunning(
                    configId: config.id,
                    generation: UInt64(300 + rebuiltOrder.count),
                    runtimeDisplayID: runtimeID
                )
            }
        )
        harness.runtimeTracker.markConfigRunning(configId: configB.id, generation: 22, runtimeDisplayID: peerID)

        try await harness.coordinator.rebuildVirtualDisplay(configId: configA.id)
        #expect(rebuiltOrder == [configA.id])
        #expect(harness.runtimeTracker.runningConfigIDs() == [configA.id, configB.id])
        #expect(harness.runtimeTracker.runtimeGeneration(for: configB.id) == 22)
        #expect(harness.runtimeTracker.runtimeDisplayID(for: configB.id) == peerID)
    }

    @Test(arguments: [false, true])
    func secondaryRebindPreservesPeerAndSelectedModeUnlessIDWasReused(reused: Bool) async throws {
        let main = makeConfig(serial: 1, restoreOnLogin: true)
        var target = makeConfig(serial: 2, restoreOnLogin: false)
        target.modes.append(.init(width: 1280, height: 720, refreshRate: 59.94, enableHiDPI: true))
        let snapshot = makeSnapshot(main: 2001, displays: [
            makeDisplayInfo(id: 2001, serial: 1, managed: true),
            makeDisplayInfo(id: 2002, serial: reused ? 3 : 2, managed: true,
                            bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
        ])
        let displays = RebuildDisplays()
        let driver = RebuildDriver()
        let harness = makeHarness(configs: [main, target], snapshots: [snapshot], runtimeDriver: driver, displays: displays)
        let first = try await harness.runtimeTracker.createRuntimeDisplay(from: main)
        let previous = try await harness.runtimeTracker.createRuntimeDisplay(from: target)
        var selected = target.modes[1]
        selected.refreshRate = 60
        displays.modes[previous.displayID] = selected
        driver.beforeCreate = { _ in displays.modes[previous.displayID] = nil }
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: target.id)
            #expect(!reused)
        } catch let error as VirtualDisplayOperationError {
            #expect(reused)
            guard case .updatePlanChanged = error else { Issue.record("Unexpected error \(error)"); return }
        }
        #expect(driver.createdSerials == (reused ? [1, 2] : [1, 2, 2]))
        #expect(harness.runtimeTracker.runtimeGeneration(for: main.id) == first.generation)
        #expect((harness.runtimeTracker.runtimeGeneration(for: target.id) == previous.generation) == reused)
        #expect(displays.modes[previous.displayID] == selected)
    }

    @Test func unreadablePeerBlocksReplacementBeforeReleasingTheTarget() async throws {
        let primary = makeConfig(serial: 1, restoreOnLogin: true)
        let target = makeConfig(serial: 2, restoreOnLogin: false)
        let peer = makeConfig(serial: 4, restoreOnLogin: false)
        let snapshot = makeSnapshot(main: 2001, displays: [
            makeDisplayInfo(id: 2001, serial: 1, managed: true),
            makeDisplayInfo(id: 2002, serial: 2, managed: true),
            makeDisplayInfo(id: 2004, serial: 4, managed: true)
        ])
        let displays = RebuildDisplays()
        displays.unavailableModes = [2004]
        let driver = RebuildDriver()
        let harness = makeHarness(configs: [primary, target, peer], snapshots: [snapshot], runtimeDriver: driver, displays: displays)
        for config in [primary, target, peer] { try await harness.runtimeTracker.createRuntimeDisplay(from: config) }
        let original = harness.runtimeTracker.runtimeGeneration(for: target.id)
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: target.id)
            Issue.record("The unreadable peer must block teardown")
        } catch let error as VirtualDisplayOperationError {
            guard case .updatePlanChanged = error else { Issue.record("Unexpected error \(error)"); return }
        }
        #expect(driver.createdSerials == [1, 2, 4])
        #expect(harness.runtimeTracker.runtimeGeneration(for: target.id) == original)
        #expect(harness.runtimeTracker.hasActiveRuntimeDisplay(configId: target.id))
        #expect(harness.runtimeTracker.hasActiveRuntimeDisplay(configId: peer.id))
    }

    @Test(arguments: ["offline", "foreign", "serialChanged"])
    func targetTopologyDriftIsRejectedBeforeTeardown(change: String) async throws {
        let target = makeConfig(serial: 1, restoreOnLogin: true)
        let peer = makeConfig(serial: 2, restoreOnLogin: false)
        var outputs = [
            makeDisplayInfo(id: 1002, serial: 2, managed: true),
            makeDisplayInfo(id: 333, serial: 33, managed: false)
        ]
        if change != "offline" {
            outputs.append(makeDisplayInfo(id: 1001, serial: change == "serialChanged" ? 7 : 1, managed: change != "foreign"))
        }
        let snapshot = makeSnapshot(main: change == "offline" ? 1002 : 1001, displays: outputs)
        let harness = makeHarness(configs: [target, peer], snapshots: [snapshot])
        harness.runtimeTracker.markConfigRunning(configId: target.id, generation: 11, runtimeDisplayID: 1001)
        harness.runtimeTracker.markConfigRunning(configId: peer.id, generation: 12, runtimeDisplayID: 1002)
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: target.id)
            Issue.record("A stale display must not tear down either host")
        } catch let error as VirtualDisplayOperationError {
            guard case .updatePlanChanged = error else { Issue.record("Unexpected error \(error)"); return }
        }
        #expect(harness.runtimeTracker.runningConfigIDs() == [target.id, peer.id])
        #expect(harness.runtimeTracker.runtimeGeneration(for: target.id) == 11)
        #expect(harness.runtimeTracker.runtimeGeneration(for: peer.id) == 12)
        #expect(harness.repairer.callCount == 0)
    }

    @Test(arguments: [true, false])
    func mainReplacementPreservesPendingPeerAndVerifiesTargetSelection(acceptsMode: Bool) async throws {
        var target = makeConfig(serial: 1, restoreOnLogin: true)
        var peer = makeConfig(serial: 2, restoreOnLogin: false)
        let alternate = VirtualDisplayConfig.ModeConfig(width: 1280, height: 720, refreshRate: 60, enableHiDPI: false)
        target.modes.append(alternate)
        peer.modes.append(alternate)
        let configs = [target, peer, makeConfig(serial: 3, restoreOnLogin: false)]
        let snapshot = makeSnapshot(main: 2001, displays: configs.enumerated().map { index, config in
            makeDisplayInfo(id: 2000 + config.serialNum, serial: config.serialNum, managed: true,
                            bounds: CGRect(x: index * 1920, y: 0, width: 1920, height: 1080))
        })
        let driver = RebuildDriver()
        let displays = RebuildDisplays()
        displays.acceptsMode = acceptsMode
        let harness = makeHarness(configs: configs, snapshots: [snapshot], runtimeDriver: driver, displays: displays)
        for config in configs { try await harness.runtimeTracker.createRuntimeDisplay(from: config) }
        var pending = peer
        pending.displayName = "Next peer"
        try harness.configManager.updateConfig(pending, expectedConfigFingerprint: peer.editRebuildFingerprint)
        let peerGeneration = harness.runtimeTracker.runtimeGeneration(for: peer.id)
        displays.modes[2001] = alternate
        displays.modes[2002] = alternate
        driver.beforeCreate = { descriptor in displays.modes[2000 + descriptor.serialNumber] = nil }
        do {
            try await harness.coordinator.rebuildVirtualDisplay(configId: target.id)
            #expect(acceptsMode)
        } catch let error as VirtualDisplayOperationError {
            #expect(!acceptsMode)
            guard case .creationFailed = error else { Issue.record("Unexpected error \(error)"); return }
        }
        #expect(driver.createdSerials == [1, 2, 3, 1])
        #expect(harness.runtimeTracker.runtimeGeneration(for: peer.id) == peerGeneration)
        #expect(harness.runtimeTracker.activeConfig(for: peer.id) == peer)
        #expect(harness.configManager.config(id: peer.id) == pending)
        #expect(displays.modes[2001] == (acceptsMode ? alternate : nil))
        #expect(displays.modes[2002] == alternate)
        #expect(harness.configManager.restoreFailureList().allSatisfy { $0.id != peer.id })
    }

    @Test
    func primaryDriftDoesNotTriggerLayoutOrMirrorRepair() async throws {
        let displayA: CGDirectDisplayID = 901
        let displayB: CGDirectDisplayID = 902
        let expandedMainOnB = makeSnapshot(
            main: displayB,
            displays: [
                makeDisplayInfo(id: displayA, serial: 1, managed: true),
                makeDisplayInfo(id: displayB, serial: 2, managed: true, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
            ]
        )

        let harness = makeHarness(
            configs: [makeConfig(serial: 1, restoreOnLogin: true), makeConfig(serial: 2, restoreOnLogin: true)],
            snapshots: Array(repeating: expandedMainOnB, count: 120),
            repairerShouldSucceed: true
        )
        for (config, displayID) in zip(harness.configManager.allConfigs(), [displayA, displayB]) {
            harness.runtimeTracker.markConfigRunning(configId: config.id, generation: 1, runtimeDisplayID: displayID)
        }

        let first = try #require(harness.configManager.allConfigs().first)
        try harness.configManager.setPreferredPrimary(.independent(first.id))
        try await harness.coordinator.ensureHealthyTopologyAfterEnable(recoveryMode: .aggressive)
        #expect(harness.configManager.preferredPrimary == .independent(first.id))
        #expect(harness.repairer.callCount == 0)
    }

    @Test
    func ensureHealthyTopologyThrowsRepairFailedWhenRepairerReturnsFalse() async {
        let displayA: CGDirectDisplayID = 301
        let displayB: CGDirectDisplayID = 302
        let collapsed = makeSnapshot(
            main: displayB,
            displays: [
                makeDisplayInfo(id: displayA, serial: 1, managed: true, inMirrorSet: true, mirrorMasterID: displayB),
                makeDisplayInfo(id: displayB, serial: 2, managed: true, inMirrorSet: true, mirrorMasterID: nil)
            ]
        )

        let harness = makeHarness(
            configs: [makeConfig(serial: 1, restoreOnLogin: true), makeConfig(serial: 2, restoreOnLogin: true)],
            snapshots: [collapsed, collapsed, collapsed],
            repairerShouldSucceed: false
        )
        for (config, displayID) in zip(harness.configManager.allConfigs(), [displayA, displayB]) {
            harness.runtimeTracker.markConfigRunning(configId: config.id, generation: 1, runtimeDisplayID: displayID)
        }

        do {
            try await harness.coordinator.ensureHealthyTopologyAfterEnable()
            Issue.record("Expected topologyRepairFailed")
        } catch let error as VirtualDisplayOperationError {
            guard case .topologyRepairFailed = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test
    func ensureHealthyTopologyThrowsUnstableWhenTopologyOscillates() async {
        let first = makeSnapshot(
            main: 601,
            displays: [makeDisplayInfo(id: 601, serial: 1, managed: true)]
        )
        let second = makeSnapshot(
            main: 602,
            displays: [makeDisplayInfo(id: 602, serial: 1, managed: true)]
        )

        let harness = makeHarness(
            configs: [makeConfig(serial: 1, restoreOnLogin: true)],
            snapshots: [first, second],
            sequenceMode: .cycle,
            topologyStabilityTimeout: 0.05,
            topologyStabilityPollInterval: 0.001
        )

        do {
            try await harness.coordinator.ensureHealthyTopologyAfterEnable()
            Issue.record("Expected topologyUnstableAfterEnable")
        } catch let error as VirtualDisplayOperationError {
            guard case .topologyUnstableAfterEnable = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }
}

private extension DisplayRebuildCoordinatorTests {
    struct Harness {
        let coordinator: DisplayRebuildCoordinator
        let runtimeTracker: VirtualDisplayRuntimeTracker
        let repairer: FakeDisplayTopologyRepairer
        let configManager: VirtualDisplayConfigManager
        let snapshotProvider: FakeSnapshotProvider
    }

    @MainActor
    func makeHarness(
        configs: [VirtualDisplayConfig],
        snapshots: [DisplayTopologySnapshot],
        sequenceMode: FakeSnapshotProvider.SequenceMode = .repeatLast,
        repairerShouldSucceed: Bool = true,
        topologyStabilityTimeout: TimeInterval = 0.2,
        topologyStabilityPollInterval: TimeInterval = 0.001,
        runtimeDriver: (any VirtualDisplayRuntimeDriving)? = nil,
        displays: RebuildDisplays = RebuildDisplays(),
        hook: (@MainActor (VirtualDisplayConfig, Bool, VirtualDisplayRuntimeTracker) async throws -> Void)? = nil
    ) -> Harness {
        let store = FakeVirtualDisplayStore()
        let repository = VirtualDisplayConfigRepository(store: store, reportFailure: nil)
        let configManager = VirtualDisplayConfigManager(
            configRepository: repository,
            activeSerialNumbersProvider: { [] }
        )
        store.nextLoadConfigs = configs
        configManager.loadPersistedConfigs()
        store.nextLoadConfigs = []
        let clock = TestVirtualDisplayClock()

        let teardownCoordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: { _ in false },
            isReconfigurationMonitorAvailable: false,
            clock: clock
        )
        (runtimeDriver as? RebuildDriver)?.displays = displays
        let runtimeTracker = VirtualDisplayRuntimeTracker(
            teardownCoordinator: teardownCoordinator,
            runtimeDriver: runtimeDriver ?? NoopRuntimeDriver(),
            clock: clock
        )
        let snapshotProvider = FakeSnapshotProvider(snapshots: snapshots, sequenceMode: sequenceMode)
        let repairer = FakeDisplayTopologyRepairer(shouldSucceed: repairerShouldSucceed)
        let rebuildHook: (@MainActor (VirtualDisplayConfig, Bool) async throws -> Void)?
        if let hook {
            rebuildHook = { config, terminationConfirmed in
                try await hook(config, terminationConfirmed, runtimeTracker)
            }
        } else {
            rebuildHook = nil
        }

        let coordinator = DisplayRebuildCoordinator(
            dependencies: .init(
                configManager: configManager,
                runtimeTracker: runtimeTracker,
                teardownCoordinator: teardownCoordinator,
                topologyRepairer: repairer,
                mirrorConfigurator: displays,
                clock: clock,
                topologyStabilityTimeout: topologyStabilityTimeout,
                topologyStabilityPollInterval: topologyStabilityPollInterval,
                rebuildRuntimeDisplayHook: rebuildHook,
                currentTopologySnapshot: {
                    snapshotProvider.next()
                },
                logTopologySnapshot: { _, _ in }
            )
        )

        return Harness(
            coordinator: coordinator,
            runtimeTracker: runtimeTracker,
            repairer: repairer,
            configManager: configManager,
            snapshotProvider: snapshotProvider
        )
    }

    func makeConfig(serial: UInt32, restoreOnLogin: Bool) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            id: UUID(),
            displayName: "Managed \(serial)",
            serialNum: serial,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: restoreOnLogin
        )
    }

    func runningSnapshot(_ configs: [VirtualDisplayConfig]) -> DisplayTopologySnapshot {
        makeSnapshot(main: 2000 + configs[0].serialNum, displays: configs.enumerated().map { index, config in
            makeDisplayInfo(id: 2000 + config.serialNum, serial: config.serialNum, managed: true,
                            bounds: CGRect(x: index * 1920, y: 0, width: 1920, height: 1080))
        })
    }

    func makeSnapshot(
        main: CGDirectDisplayID,
        displays: [DisplayTopologySnapshot.DisplayInfo]
    ) -> DisplayTopologySnapshot {
        DisplayTopologySnapshot(
            mainDisplayID: main,
            displays: displays.sorted { $0.id < $1.id }
        )
    }

    func makeDisplayInfo(
        id: CGDirectDisplayID,
        serial: UInt32,
        managed: Bool,
        inMirrorSet: Bool = false,
        mirrorMasterID: CGDirectDisplayID? = nil,
        bounds: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    ) -> DisplayTopologySnapshot.DisplayInfo {
        DisplayTopologySnapshot.DisplayInfo(
            id: id,
            serialNumber: serial,
            isManagedVirtualDisplay: managed,
            isActive: true,
            isInMirrorSet: inMirrorSet,
            mirrorMasterDisplayID: mirrorMasterID,
            bounds: bounds
        )
    }
}

private final class FakeSnapshotProvider {
    enum SequenceMode {
        case repeatLast
        case cycle
    }

    private let snapshots: [DisplayTopologySnapshot]
    private let sequenceMode: SequenceMode
    private var index = 0
    private(set) var readCount = 0

    init(snapshots: [DisplayTopologySnapshot], sequenceMode: SequenceMode) {
        self.snapshots = snapshots
        self.sequenceMode = sequenceMode
    }

    func next() -> DisplayTopologySnapshot? {
        readCount += 1
        guard !snapshots.isEmpty else { return nil }
        let resolvedIndex: Int
        switch sequenceMode {
        case .repeatLast:
            resolvedIndex = min(index, snapshots.count - 1)
        case .cycle:
            resolvedIndex = index % snapshots.count
        }
        index += 1
        return snapshots[resolvedIndex]
    }
}

@MainActor
private final class RebuildDriver: VirtualDisplayRuntimeDriving {
    var displays: RebuildDisplays?
    var beforeRelease: (() throws -> Void)?
    var beforeCreate: ((VirtualDisplayRuntimeDescriptor) async throws -> Void)?
    private(set) var createdSerials: [UInt32] = []

    func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor,
        onTermination: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling {
        createdSerials.append(descriptor.serialNumber)
        try await beforeCreate?(descriptor)
        let id = 2000 + descriptor.serialNumber
        let handle = TestVirtualDisplayHandle(descriptor: descriptor, serialNum: descriptor.serialNumber, displayID: id)
        handle.beforeRelease = beforeRelease
        handle.onSwitch = { [displays] mode in
            guard let displays, displays.acceptsMode else { return }
            displays.modes[id] = .init(
                width: mode.width, height: mode.height, refreshRate: mode.refreshRate.rounded(), enableHiDPI: mode.isHiDPI
            )
        }
        return handle
    }
}

private final class FakeDisplayTopologyRepairer: DisplayTopologyRepairing {
    private let shouldSucceed: Bool

    private(set) var callCount = 0
    private(set) var lastManagedDisplayIDs: [CGDirectDisplayID] = []
    private(set) var lastAnchorDisplayID: CGDirectDisplayID?

    init(shouldSucceed: Bool) {
        self.shouldSucceed = shouldSucceed
    }

    func repair(
        snapshot: DisplayTopologySnapshot,
        managedDisplayIDs: [CGDirectDisplayID],
        anchorDisplayID: CGDirectDisplayID
    ) -> Bool {
        callCount += 1
        lastManagedDisplayIDs = managedDisplayIDs
        lastAnchorDisplayID = anchorDisplayID
        return shouldSucceed
    }
}

private final class NoopRuntimeDriver: VirtualDisplayRuntimeDriving {
    func createRuntimeDisplay(
        descriptor: VirtualDisplayRuntimeDescriptor,
        onTermination: @escaping @MainActor () -> Void
    ) async throws -> any VirtualDisplayRuntimeHandling {
        throw VirtualDisplayOperationError.creationFailed
    }
}

@MainActor
private final class RebuildDisplays: DisplayMirrorConfiguring {
    var modes: [CGDirectDisplayID: VirtualDisplayConfig.ModeConfig] = [:]
    var acceptsMode = true
    var unavailableModes = Set<CGDirectDisplayID>()

    func readMode(displayID: CGDirectDisplayID, serialNumber: UInt32) -> VirtualDisplayConfig.ModeConfig? {
        guard !unavailableModes.contains(displayID) else { return nil }
        return modes[displayID] ?? .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)
    }
    func restorePhysicalMode(_ original: PhysicalDisplaySnapshot) -> Bool { false }
    nonisolated func applyLayout(_ entries: [DisplayLayoutEntry]) -> Bool { false }
}
