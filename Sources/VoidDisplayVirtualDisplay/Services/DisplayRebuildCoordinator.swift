import VoidDisplayFoundation
import VoidDisplayObservability
import Foundation
import CoreGraphics
import OSLog

@MainActor
package final class DisplayRebuildCoordinator {
    package struct Dependencies {
        let configManager: VirtualDisplayConfigManager
        let runtimeTracker: VirtualDisplayRuntimeTracker
        let teardownCoordinator: any DisplayTeardownCoordinating
        let topologyRepairer: any DisplayTopologyRepairing
        let mirrorConfigurator: any DisplayMirrorConfiguring
        let clock: any VirtualDisplayClocking
        let topologyStabilityTimeout: TimeInterval
        let topologyStabilityPollInterval: TimeInterval
        let rebuildRuntimeDisplayHook: (@MainActor (VirtualDisplayConfig, Bool) async throws -> Void)?
        let currentTopologySnapshot: () -> DisplayTopologySnapshot?
        let logTopologySnapshot: (String, DisplayTopologySnapshot?) -> Void
    }

    private let dependencies: Dependencies

    private var configManager: VirtualDisplayConfigManager { dependencies.configManager }
    private var runtimeTracker: VirtualDisplayRuntimeTracker { dependencies.runtimeTracker }
    private var teardownCoordinator: any DisplayTeardownCoordinating { dependencies.teardownCoordinator }
    private var clock: any VirtualDisplayClocking { dependencies.clock }

    package init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    package func rebuildVirtualDisplay(configId: UUID) async throws {
        guard let config = configManager.config(id: configId) else { throw VirtualDisplayOperationError.configNotFound }
        let snapshot = dependencies.currentTopologySnapshot()
        let displayID = runtimeTracker.runtimeDisplayID(for: configId)
        let serial = runtimeTracker.runtimeSerialNum(for: configId, fallback: config.serialNum)
        if let displayID {
            guard let output = snapshot?.display(for: displayID), output.isManagedVirtualDisplay,
                  output.serialNumber == serial else { throw VirtualDisplayOperationError.updatePlanChanged }
        }
        let previous = displayID.flatMap { dependencies.mirrorConfigurator.readMode(displayID: $0, serialNumber: serial) }
        guard displayID == nil || previous != nil else { throw VirtualDisplayOperationError.updatePlanChanged }
        let targetWasManagedMain = displayID != nil && displayID == snapshot?.mainDisplayID
        try await replaceHost(for: config, targetWasManagedMain: targetWasManagedMain)
        try await ensureHealthyTopologyAfterEnable(recoveryMode: targetWasManagedMain ? .aggressive : .fast)
        if let previous { try await restoreSelection(previous, for: config, allowingModeChange: true) }
        configManager.recordRestoreResult(for: config)
    }

    /// Compensation takes the previously active spec independently of the current saved settings.
    func replaceHost(for config: VirtualDisplayConfig, targetWasManagedMain: Bool = false) async throws {
        try runtimeTracker.requireAvailableSerial(config.serialNum, replacing: config.id)
        let configId = config.id
        let targetWasRunning = runtimeTracker.isVirtualDisplayRunning(configId: configId)
        let runtimeSerialNum = runtimeTracker.runtimeSerialNum(for: configId, fallback: config.serialNum)
        let generationToWaitFor = targetWasRunning
            ? runtimeTracker.runtimeGeneration(for: configId)
            : nil
        if targetWasRunning {
            // Replacing this host requires preserving every live peer. An unreadable peer
            // must block teardown while the original target is still available.
            for peer in runtimeTracker.runningConfigIDs() where peer != configId {
                guard let serial = runtimeTracker.activeDescriptor(for: peer)?.serialNumber else { continue }
                guard let id = runtimeTracker.runtimeDisplayID(for: peer),
                      dependencies.mirrorConfigurator.readMode(displayID: id, serialNumber: serial) != nil else {
                    throw VirtualDisplayOperationError.updatePlanChanged
                }
            }
            try await runtimeTracker.releaseRuntimeDisplay(configId: configId, keepGeneration: true)
        }

        let terminationConfirmed: Bool
        if targetWasRunning,
           !targetWasManagedMain,
           generationToWaitFor != nil {
            let offlineConfirmedQuick = await teardownCoordinator.waitForManagedDisplayOffline(
                serialNum: runtimeSerialNum,
                timeout: VirtualDisplayTimingPolicy.rebuildFastOfflineTimeout
            )
            if offlineConfirmedQuick {
                terminationConfirmed = false
            } else {
                terminationConfirmed = try await teardownCoordinator.settleRebuildTeardown(
                    configId: config.id,
                    serialNum: runtimeSerialNum,
                    generationToWaitFor: generationToWaitFor,
                    rebuildTerminationTimeout: VirtualDisplayTimingPolicy.rebuildTerminationTimeout,
                    rebuildOfflineTimeout: VirtualDisplayTimingPolicy.rebuildOfflineTimeout,
                    rebuildFinalOfflineConfirmationTimeout: VirtualDisplayTimingPolicy.rebuildFinalOfflineConfirmationTimeout
                )
            }
        } else {
            terminationConfirmed = try await teardownCoordinator.settleRebuildTeardown(
                configId: config.id,
                serialNum: runtimeSerialNum,
                generationToWaitFor: generationToWaitFor,
                rebuildTerminationTimeout: VirtualDisplayTimingPolicy.rebuildTerminationTimeout,
                rebuildOfflineTimeout: VirtualDisplayTimingPolicy.rebuildOfflineTimeout,
                rebuildFinalOfflineConfirmationTimeout: VirtualDisplayTimingPolicy.rebuildFinalOfflineConfirmationTimeout
            )
        }

        try await recreateRuntimeDisplayForRebuild(
            config: config,
            terminationConfirmed: terminationConfirmed
        )
    }

    func restoreSelection(
        _ prior: VirtualDisplayConfig.ModeConfig?, for config: VirtualDisplayConfig, allowingModeChange: Bool = false
    ) async throws {
        let mirror = dependencies.mirrorConfigurator
        guard let id = runtimeTracker.runtimeDisplayID(for: config.id),
              let actual = mirror.readMode(displayID: id, serialNumber: config.serialNum) else {
            throw VirtualDisplayOperationError.creationFailed
        }
        guard let prior, !allowingModeChange || config.effectiveModes.contains(where: { $0.matches(prior) }) else {
            guard config.effectiveModes.contains(where: { $0.matches(actual) }) else {
                throw VirtualDisplayOperationError.creationFailed
            }
            return
        }
        if prior.matches(actual) { return }
        try await runtimeTracker.switchMode(for: config.id, to: prior)
        guard let selected = mirror.readMode(displayID: id, serialNumber: config.serialNum), prior.matches(selected) else {
            throw VirtualDisplayOperationError.creationFailed
        }
    }

    private func recreateRuntimeDisplayForRebuild(
        config: VirtualDisplayConfig,
        terminationConfirmed: Bool
    ) async throws {
        if let hook = dependencies.rebuildRuntimeDisplayHook {
            guard configManager.config(id: config.id) != nil else {
                throw VirtualDisplayOperationError.configNotFound
            }
            try await hook(config, terminationConfirmed)
            return
        }
        try await runtimeTracker.createRuntimeDisplayWithRetries(
            from: config,
            terminationConfirmed: terminationConfirmed,
            configIsAvailable: { [configManager] in
                configManager.config(id: config.id) != nil
            }
        )
    }

    package func ensureHealthyTopologyAfterEnable(
        recoveryMode: VirtualDisplayTopologyRecoveryMode = .aggressive
    ) async throws {
        AppLog.virtualDisplay.debug(
            "Topology recovery start (mode: \(recoveryMode.logDescription, privacy: .public))."
        )
        let runningSerials = Set(configManager.allConfigs().compactMap { config in
            runtimeTracker.isVirtualDisplayRunning(configId: config.id)
                ? runtimeTracker.runtimeSerialNum(for: config.id, fallback: config.serialNum)
                : nil
        })
        let initialRequiredStableSamples = recoveryMode == .fast ? 1 : 3
        let initialMinimumTimeout = recoveryMode == .fast ? 0.0 : 0.35
        guard let stableSnapshot = await waitForStableTopology(
            runningSerials: runningSerials, requiredStableSamples: initialRequiredStableSamples,
            minimumTimeout: initialMinimumTimeout
        ) else {
            AppLog.virtualDisplay.error(
                "Topology recovery failed to obtain initial stable snapshot (mode: \(recoveryMode.logDescription, privacy: .public))."
            )
            throw VirtualDisplayOperationError.topologyUnstableAfterEnable
        }
        logTopologySnapshot("topologyRecovery:initialStable", snapshot: stableSnapshot)

        let repairedOnInitialPass = try await repairTopologyIfNeeded(
            snapshot: stableSnapshot,
            runningSerials: runningSerials
        )

        guard runningSerials.count >= 2, recoveryMode == .aggressive || repairedOnInitialPass else { return }
        let deferredDelay = max(
            VirtualDisplayTimingPolicy.deferredTopologyRecheckMinimumDelay,
            dependencies.topologyStabilityPollInterval * VirtualDisplayTimingPolicy.deferredTopologyRecheckMultiplier
        )
        await clock.sleep(for: .seconds(deferredDelay))

        guard let deferredSnapshot = await waitForStableTopology(runningSerials: runningSerials) else {
            throw VirtualDisplayOperationError.topologyUnstableAfterEnable
        }
        logTopologySnapshot("topologyRecovery:deferredStable", snapshot: deferredSnapshot)
        _ = try await repairTopologyIfNeeded(
            snapshot: deferredSnapshot,
            runningSerials: runningSerials
        )
    }

    private func repairTopologyIfNeeded(
        snapshot: DisplayTopologySnapshot,
        runningSerials: Set<UInt32>
    ) async throws -> Bool {
        let evaluation = TopologyHealthEvaluator.evaluate(
            snapshot: snapshot,
            runningSerials: runningSerials
        )
        if case .mainDisplayOutsideManagedSetWithoutPhysicalFallback = evaluation.issue {
            throw VirtualDisplayOperationError.topologyUnstableAfterEnable
        }
        guard evaluation.needsRepair else { return false }
        let repairAnchorDisplayID = TopologyHealthEvaluator.selectRepairAnchorDisplayID(
            snapshot: snapshot,
            managedDisplayIDs: evaluation.managedDisplayIDs
        )
        AppLog.virtualDisplay.notice(
            "Topology repair requested (anchor: \(repairAnchorDisplayID), issue: \(self.describe(issue: evaluation.issue)))."
        )

        let repaired = dependencies.topologyRepairer.repair(
            snapshot: snapshot,
            managedDisplayIDs: evaluation.managedDisplayIDs,
            anchorDisplayID: repairAnchorDisplayID
        )
        guard repaired else {
            throw VirtualDisplayOperationError.topologyRepairFailed
        }

        guard let stabilizedAfterRepair = await waitForStableTopology(runningSerials: runningSerials),
              stabilizedAfterRepair.mainDisplayID == snapshot.mainDisplayID else {
            throw VirtualDisplayOperationError.topologyUnstableAfterEnable
        }
        logTopologySnapshot("topologyRecovery:postRepairStable", snapshot: stabilizedAfterRepair)

        let postRepairEvaluation = TopologyHealthEvaluator.evaluate(
            snapshot: stabilizedAfterRepair,
            runningSerials: runningSerials
        )
        guard postRepairEvaluation.issue == nil else {
            AppLog.virtualDisplay.error(
                "Topology repair did not clear primary issue (issue: \(self.describe(issue: postRepairEvaluation.issue)))."
            )
            throw VirtualDisplayOperationError.topologyRepairFailed
        }

        return true
    }

    private func waitForStableTopology(
        runningSerials: Set<UInt32>,
        requiredStableSamples: Int = 3,
        minimumTimeout: TimeInterval = 0.35
    ) async -> DisplayTopologySnapshot? {
        let effectiveTimeout = max(dependencies.topologyStabilityTimeout, minimumTimeout)
        let deadline = clock.now() + effectiveTimeout
        var previousSnapshot: DisplayTopologySnapshot?
        var stableSampleCount = 0
        let targetStableSamples = max(requiredStableSamples, 1)
        let basePollInterval = max(dependencies.topologyStabilityPollInterval, 0.001)
        let fastProbeInterval = min(
            basePollInterval,
            max(VirtualDisplayTimingPolicy.adaptiveCooldownPollIntervalFloor, basePollInterval / VirtualDisplayTimingPolicy.topologyStabilityAdaptiveProbeDivisor)
        )
        var currentPollInterval = fastProbeInterval

        while clock.now() < deadline {
            guard let currentSnapshot = dependencies.currentTopologySnapshot(),
                  currentSnapshot.containsRunningDisplays(runningSerials) else {
                stableSampleCount = 0
                currentPollInterval = min(basePollInterval, max(fastProbeInterval, currentPollInterval))
                await clock.sleep(for: .seconds(currentPollInterval))
                continue
            }

            if previousSnapshot == nil {
                previousSnapshot = currentSnapshot
                stableSampleCount = 1
                if targetStableSamples == 1 {
                    return currentSnapshot
                }
                await clock.sleep(for: .seconds(fastProbeInterval))
                continue
            }

            if previousSnapshot == currentSnapshot {
                stableSampleCount += 1
                currentPollInterval = min(
                    basePollInterval,
                    max(
                        fastProbeInterval,
                        currentPollInterval * VirtualDisplayTimingPolicy.topologyStabilityAdaptiveBackoffMultiplier
                    )
                )
            } else {
                previousSnapshot = currentSnapshot
                stableSampleCount = 1
                currentPollInterval = fastProbeInterval
                if targetStableSamples == 1 {
                    return currentSnapshot
                }
            }

            if stableSampleCount >= targetStableSamples {
                return currentSnapshot
            }
            await clock.sleep(for: .seconds(currentPollInterval))
        }

        return nil
    }

    private func logTopologySnapshot(
        _ label: String,
        snapshot: DisplayTopologySnapshot?
    ) {
        dependencies.logTopologySnapshot(label, snapshot)
    }

    private func describe(snapshot: DisplayTopologySnapshot) -> String {
        let displaysDescription = snapshot.displays.map { display in
            let mainMarker = display.id == snapshot.mainDisplayID ? "*" : ""
            let mirrorMaster = display.mirrorMasterDisplayID.map(String.init) ?? "-"
            let bounds = display.bounds
            let roundedBounds = "\(Int(bounds.origin.x.rounded())):\(Int(bounds.origin.y.rounded())):\(Int(bounds.width.rounded()))x\(Int(bounds.height.rounded()))"
            return [
                "\(mainMarker)\(display.id)",
                "s\(display.serialNumber)",
                display.isManagedVirtualDisplay ? "M" : "P",
                display.isActive ? "A" : "I",
                display.isInMirrorSet ? "mir" : "nomir",
                "master:\(mirrorMaster)",
                "b:\(roundedBounds)"
            ].joined(separator: "/")
        }
        return "main=\(snapshot.mainDisplayID) displays=[\(displaysDescription.joined(separator: ", "))]"
    }

    private func describe(issue: TopologyHealthEvaluation.Issue?) -> String {
        guard let issue else { return "none" }
        switch issue {
        case .managedDisplaysCollapsedIntoSingleMirrorSet:
            return "managedDisplaysCollapsedIntoSingleMirrorSet"
        case .managedDisplaysOverlappingInExtendedSpace:
            return "managedDisplaysOverlappingInExtendedSpace"
        case .mainDisplayOutsideManagedSetWithoutPhysicalFallback:
            return "mainDisplayOutsideManagedSetWithoutPhysicalFallback"
        }
    }
}
