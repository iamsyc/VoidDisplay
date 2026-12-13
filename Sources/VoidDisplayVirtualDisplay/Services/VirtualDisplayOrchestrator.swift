import VoidDisplayFoundation
import VoidDisplayObservability
import Foundation
import CoreGraphics
import OSLog

@MainActor
package final class VirtualDisplayOrchestrator {
    // MARK: - Sub-components

    package private(set) var companionCoordinator: ExternalHiDPICompanionCoordinator?
    let configManager: VirtualDisplayConfigManager
    let runtimeTracker: VirtualDisplayRuntimeTracker
    package let physicalCatalog: any PhysicalDisplayCatalogProviding
    private let teardownCoordinator: any DisplayTeardownCoordinating

    // MARK: - Infrastructure

    let mirrorConfigurator: any DisplayMirrorConfiguring
    let topologyInspector: any DisplayTopologyInspecting
    private let topologyRepairer: any DisplayTopologyRepairing
    let clock: any VirtualDisplayClocking
    private let topologyStabilityTimeout: TimeInterval
    let topologyStabilityPollInterval: TimeInterval
    private let rebuildRuntimeDisplayHook: (@MainActor (VirtualDisplayConfig, Bool) async throws -> Void)?
    lazy var rebuildCoordinator: DisplayRebuildCoordinator = DisplayRebuildCoordinator(
        dependencies: .init(
            configManager: configManager,
            runtimeTracker: runtimeTracker,
            teardownCoordinator: teardownCoordinator,
            topologyRepairer: topologyRepairer,
            mirrorConfigurator: mirrorConfigurator,
            clock: clock,
            topologyStabilityTimeout: topologyStabilityTimeout,
            topologyStabilityPollInterval: topologyStabilityPollInterval,
            rebuildRuntimeDisplayHook: rebuildRuntimeDisplayHook,
            currentTopologySnapshot: { [weak self] in
                self?.currentTopologySnapshot()
            },
            logTopologySnapshot: { [weak self] label, snapshot in
                self?.logTopologySnapshot(label, snapshot: snapshot)
            }
        )
    )
    lazy var enableCoordinator = VirtualDisplayEnableCoordinator(
        dependencies: .init(
            configManager: configManager,
            runtimeTracker: runtimeTracker,
            teardownCoordinator: teardownCoordinator,
            rebuildCoordinator: rebuildCoordinator,
            currentTopologySnapshot: { [weak self] in
                self?.currentTopologySnapshot()
            },
            waitForAdaptiveManagedDisplayCooldown: { [weak self] serialNumbers, maxCooldown in
                guard let self else {
                    return VirtualDisplayAdaptiveCooldownResult(waitedSeconds: 0, completedEarly: true)
                }
                return await self.waitForAdaptiveManagedDisplayCooldown(
                    serialNumbers: serialNumbers,
                    maxCooldown: maxCooldown
                )
            },
            logTopologySnapshot: { [weak self] label, snapshot in
                self?.logTopologySnapshot(label, snapshot: snapshot)
            }
        )
    )

    package convenience init(
        configRepository: VirtualDisplayConfigRepository,
        runtimeDriver: any VirtualDisplayRuntimeDriving,
        enhancementRepository: ExternalDisplayEnhancementRepository? = nil,
        physicalCatalog: any PhysicalDisplayConnectionTracking = SystemPhysicalDisplayCatalogProvider()
    ) {
        self.init(
            configRepository: configRepository,
            displayReconfigurationMonitor: VirtualDisplayReconfigurationMonitor(
                onDisconnect: { physicalCatalog.disconnect($0) },
                onChange: { ManagedDisplayReadback.shared.reconfigured($0, flags: $1) }
            ),
            managedDisplayOnlineChecker: makeSystemManagedDisplayOnlineChecker(
                managedVendorID: ManagedVirtualDisplayIdentity.vendorID,
                managedProductID: ManagedVirtualDisplayIdentity.productID
            ),
            topologyStabilityTimeout: 3.0,
            topologyStabilityPollInterval: 0.3,
            runtimeDriver: runtimeDriver,
            clock: nil,
            physicalCatalog: physicalCatalog
        )
        if let enhancementRepository {
            companionCoordinator = ExternalHiDPICompanionCoordinator(
                runtimeDriver: runtimeDriver, mirrorConfigurator: mirrorConfigurator,
                physicalCatalog: physicalCatalog, repository: enhancementRepository,
                userSerials: { [configManager, runtimeTracker] in
                    Set(configManager.allConfigs().map(\.serialNum)).union(runtimeTracker.activeSerialNumbers)
                }
            )
        }
    }

    package convenience init(
        configRepository: VirtualDisplayConfigRepository,
        displayReconfigurationMonitor: any DisplayReconfigurationMonitoring,
        managedDisplayOnlineChecker: @escaping (UInt32) -> Bool,
        topologyStabilityTimeout: TimeInterval = 3.0,
        topologyStabilityPollInterval: TimeInterval = 0.3,
        runtimeDriver: any VirtualDisplayRuntimeDriving,
        clock: (any VirtualDisplayClocking)? = nil,
        physicalCatalog: any PhysicalDisplayCatalogProviding = SystemPhysicalDisplayCatalogProvider()
    ) {
        self.init(
            configRepository: configRepository,
            displayReconfigurationMonitor: displayReconfigurationMonitor,
            topologyInspector: SystemDisplayTopologyInspector(),
            topologyRepairer: SystemDisplayTopologyRepairer(),
            managedDisplayOnlineChecker: managedDisplayOnlineChecker,
            topologyStabilityTimeout: topologyStabilityTimeout,
            topologyStabilityPollInterval: topologyStabilityPollInterval,
            rebuildRuntimeDisplayHook: nil,
            runtimeDriver: runtimeDriver,
            clock: clock,
            physicalCatalog: physicalCatalog
        )
    }

    package init(
        configRepository: VirtualDisplayConfigRepository,
        displayReconfigurationMonitor: any DisplayReconfigurationMonitoring,
        topologyInspector: any DisplayTopologyInspecting,
        topologyRepairer: any DisplayTopologyRepairing,
        mirrorConfigurator: any DisplayMirrorConfiguring = SystemDisplayMirrorConfigurator(),
        managedDisplayOnlineChecker: @escaping (UInt32) -> Bool,
        topologyStabilityTimeout: TimeInterval,
        topologyStabilityPollInterval: TimeInterval,
        rebuildRuntimeDisplayHook: (@MainActor (VirtualDisplayConfig, Bool) async throws -> Void)? = nil,
        runtimeDriver: any VirtualDisplayRuntimeDriving,
        clock: (any VirtualDisplayClocking)? = nil,
        physicalCatalog: any PhysicalDisplayCatalogProviding = SystemPhysicalDisplayCatalogProvider()
    ) {
        let resolvedClock = clock ?? SystemVirtualDisplayClock()
        let teardownCoordinator = DisplayTeardownCoordinator(
            managedDisplayOnlineChecker: managedDisplayOnlineChecker,
            isReconfigurationMonitorAvailable: false,
            clock: resolvedClock
        )

        let tracker = VirtualDisplayRuntimeTracker(
            teardownCoordinator: teardownCoordinator,
            runtimeDriver: runtimeDriver,
            clock: resolvedClock
        )

        let manager = VirtualDisplayConfigManager(
            configRepository: configRepository,
            activeSerialNumbersProvider: { [weak tracker] in
                tracker?.activeSerialNumbers ?? []
            }
        )

        self.configManager = manager
        self.runtimeTracker = tracker
        self.physicalCatalog = physicalCatalog
        self.teardownCoordinator = teardownCoordinator
        self.topologyInspector = topologyInspector
        self.mirrorConfigurator = mirrorConfigurator
        self.topologyRepairer = topologyRepairer
        self.clock = resolvedClock
        self.topologyStabilityTimeout = topologyStabilityTimeout
        self.topologyStabilityPollInterval = topologyStabilityPollInterval
        self.rebuildRuntimeDisplayHook = rebuildRuntimeDisplayHook

        self._displayReconfigurationMonitor = displayReconfigurationMonitor
        let monitorAvailable = displayReconfigurationMonitor.start { [weak self] in
            self?.teardownCoordinator.completeOfflineWaitersIfPossible()
            self?.companionCoordinator?.synchronizeConnections()
        }
        teardownCoordinator.setReconfigurationMonitorAvailable(monitorAvailable)
        if !monitorAvailable {
            AppLog.virtualDisplay.error(
                "Failed to register display reconfiguration callback. Offline wait will use polling fallback."
            )
        }
    }

    /// Retained solely for lifecycle management (stop on deinit).
    private let _displayReconfigurationMonitor: any DisplayReconfigurationMonitoring

    package var snapshot: VirtualDisplaySnapshot {
        let configs = configManager.allConfigs()
        let runtimeDisplayIDByConfigId: [UUID: CGDirectDisplayID] = Dictionary(uniqueKeysWithValues: configs.compactMap { config in
            guard let displayID = runtimeTracker.runtimeDisplayID(for: config.id) else {
                return nil
            }
            return (config.id, displayID)
        })
        let managedDisplays: [ManagedVirtualDisplayRuntimeSnapshot] = configs.compactMap { config -> ManagedVirtualDisplayRuntimeSnapshot? in
            guard let displayID = runtimeDisplayIDByConfigId[config.id] else {
                return nil
            }
            let active = runtimeTracker.activeDescriptor(for: config.id)
            return ManagedVirtualDisplayRuntimeSnapshot(
                configId: config.id,
                serialNum: active?.serialNumber ?? config.serialNum,
                displayID: displayID,
                isLiveRuntime: active != nil,
                descriptor: active,
                generation: runtimeTracker.runtimeGeneration(for: config.id),
                activeConfig: runtimeTracker.activeConfig(for: config.id),
                currentMode: active.flatMap { mirrorConfigurator.readMode(displayID: displayID, serialNumber: $0.serialNumber) }
            )
        }
        return VirtualDisplaySnapshot(
            managedDisplays: managedDisplays,
            configs: configs,
            runningConfigIds: runtimeTracker.runningConfigIDs(),
            restoreFailures: configManager.restoreFailureList(),
            configStorePresentation: configManager.configStorePresentation,
            runtimeDisplayIDByConfigId: runtimeDisplayIDByConfigId,
            preferredPrimary: configManager.preferredPrimary
        )
    }

    // MARK: - Config operations (delegated)

    package func updateConfig(
        _ updated: VirtualDisplayConfig, expectedConfigFingerprint: String, write: VirtualDisplayConfigWrite = .save
    ) throws {
        try runtimeTracker.requireAvailableSerial(updated.serialNum, replacing: updated.id)
        try configManager.updateConfig(updated, expectedConfigFingerprint: expectedConfigFingerprint, write: write)
    }

    package func confirmEdit(transactionID: UUID) throws {
        try configManager.confirmEdit(transactionID: transactionID)
    }

    package func configForEditRebuild(_ configId: UUID) -> VirtualDisplayConfig? {
        configManager.config(id: configId)
    }

    package func restoreVirtualDisplayRuntime(
        _ config: VirtualDisplayConfig, mode: VirtualDisplayConfig.ModeConfig?
    ) async throws {
        guard configManager.config(id: config.id) != nil else { throw VirtualDisplayOperationError.configNotFound }
        if try await !runtimeTracker.updateModesIfPossible(from: config) {
            try await rebuildCoordinator.replaceHost(for: config)
        }
        guard runtimeTracker.activeConfig(for: config.id) == config else { throw VirtualDisplayOperationError.creationFailed }
        try await rebuildCoordinator.restoreSelection(mode, for: config)
        configManager.recordRestoreResult(for: config)
    }

    package func isHDRDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        runtimeTracker.isHDRDisplay(displayID)
    }

    package func preflightUpdate(_ config: VirtualDisplayConfig) -> VirtualDisplayUpdatePlan {
        config.updatePlan(
            from: runtimeTracker.activeConfig(for: config.id), descriptor: runtimeTracker.activeDescriptor(for: config.id)
        )
    }

    package func applyVirtualDisplayEdit(
        configId: UUID, plan: VirtualDisplayUpdatePlan, expectedConfigFingerprint: String
    ) async throws {
        guard let config = configManager.config(id: configId) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        guard config.editRebuildFingerprint == expectedConfigFingerprint else {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        }
        guard preflightUpdate(config) == plan else { throw VirtualDisplayOperationError.updatePlanChanged }
        switch plan {
        case .unchanged:
            return
        case .updateModes:
            guard try await runtimeTracker.updateModesIfPossible(from: config) else {
                throw VirtualDisplayOperationError.updatePlanChanged
            }
        case .replaceHost:
            try await rebuildVirtualDisplay(configId: configId)
        }
    }

    package func rebuildVirtualDisplay(configId: UUID) async throws {
        try await rebuildCoordinator.rebuildVirtualDisplay(configId: configId)
    }

    package func nextAvailableSerialNumber() -> UInt32 {
        configManager.nextAvailableSerialNumber()
    }

    // MARK: - Lifecycle

    deinit {
        MainActor.assumeIsolated {
            teardownCoordinator.cancelAllTerminationWaiters()
            teardownCoordinator.cancelAllOfflineWaiters()
            _displayReconfigurationMonitor.stop()
        }
    }
}
