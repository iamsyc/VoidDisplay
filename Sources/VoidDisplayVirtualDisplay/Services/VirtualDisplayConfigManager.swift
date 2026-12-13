import VoidDisplayFoundation
import VoidDisplayObservability
import Foundation
import OSLog

/// Owns the virtual display configuration collection — CRUD, reordering, serial allocation, and persistence.
@MainActor
package final class VirtualDisplayConfigManager {
    package let configRepository: VirtualDisplayConfigRepository

    private var settings = VirtualDisplaySettings()
    private var configs: [VirtualDisplayConfig] { settings.configs }
    package var preferredPrimary: PreferredPrimaryDisplay? { settings.preferredPrimary }
    private var restoreFailures: [VirtualDisplayRestoreFailure] = []
    private var persistedConfigLoadResult: VirtualDisplayStartupRestoreConfigLoadResult?

    /// Called to resolve active serial numbers from the runtime tracker for serial allocation.
    private let activeSerialNumbersProvider: () -> Set<UInt32>

    package init(
        configRepository: VirtualDisplayConfigRepository,
        activeSerialNumbersProvider: @escaping () -> Set<UInt32> = { [] }
    ) {
        self.configRepository = configRepository
        self.activeSerialNumbersProvider = activeSerialNumbersProvider
    }

    // MARK: - Store presentation

    package var configStoreState: VirtualDisplayConfigRepositoryState {
        configRepository.state
    }

    package var configStorePresentation: VirtualDisplayConfigStorePresentation {
        .init(
            hasLoadFailure: {
                if case .loadFailed = configStoreState { return true }
                return false
            }(),
            loadErrorMessage: configRepository.loadFailureMessage,
            diagnosticsSummary: configRepository.diagnosticsSummary
        )
    }

    // MARK: - Load / Restore / Reset

    package func allConfigs() -> [VirtualDisplayConfig] {
        configs
    }

    package func restoreFailureList() -> [VirtualDisplayRestoreFailure] {
        restoreFailures
    }

    @discardableResult
    package func loadPersistedConfigs() -> VirtualDisplayStartupRestoreConfigLoadResult {
        let result: VirtualDisplayStartupRestoreConfigLoadResult
        switch configRepository.load() {
        case .success(let loaded):
            settings = loaded
            AppLog.virtualDisplay.notice(
                "Virtual display config load succeeded (\(self.configRepository.diagnosticsSummary, privacy: .public), configCount: \(loaded.configs.count, privacy: .public))."
            )
            result = .succeeded(configs: loaded.configs)
        case .failure(let error):
            settings = .init()
            restoreFailures = []
            AppLog.virtualDisplay.error(
                "Virtual display config load failed (\(self.configRepository.diagnosticsSummary, privacy: .public)): \(String(describing: error), privacy: .public)"
            )
            let nsError = error as NSError
            result = .failed(
                reason: "startup_persisted_config_load_failed",
                underlyingDomain: nsError.domain,
                underlyingCode: nsError.code
            )
        }
        persistedConfigLoadResult = result
        return result
    }

    @discardableResult
    package func loadPersistedConfigsIfNeeded() -> VirtualDisplayStartupRestoreConfigLoadResult {
        if let persistedConfigLoadResult {
            return persistedConfigLoadResult
        }
        return loadPersistedConfigs()
    }

    package func clearRestoreFailures() {
        restoreFailures = []
    }

    func recordRestoreResult(for config: VirtualDisplayConfig, failure: Error? = nil) {
        restoreFailures.removeAll { $0.id == config.id }
        if let failure {
            restoreFailures.append(.init(id: config.id, name: config.displayName, serialNum: config.serialNum,
                                         message: failure.localizedDescription))
        }
    }

    package func setRestoreFailures(_ failures: [VirtualDisplayRestoreFailure]) {
        restoreFailures = failures
    }

    package func resetAll() throws {
        try configRepository.reset()
        settings = .init()
        restoreFailures.removeAll()
        persistedConfigLoadResult = .succeeded(configs: [])
    }

    // MARK: - CRUD

    package func config(id configId: UUID) -> VirtualDisplayConfig? {
        configs.first { $0.id == configId }
    }

    package func appendConfig(_ config: VirtualDisplayConfig) throws {
        loadPersistedConfigsIfNeeded()
        try validateUserSerial(config.serialNum)
        try mutateConfigs { candidate in
            candidate.append(config)
        }
    }

    package func removeConfig(_ configId: UUID) throws {
        guard configs.contains(where: { $0.id == configId }) else { return }
        var candidate = settings
        candidate.configs.removeAll { $0.id == configId }
        if candidate.preferredPrimary == .independent(configId) {
            candidate.preferredPrimary = nil
        }
        try commit(candidate)
        restoreFailures.removeAll { $0.id == configId }
    }

    /// Removes the config that was just appended on creation failure rollback.
    package func rollbackAppendedConfig(_ configId: UUID) throws {
        try removeConfig(configId)
    }

    package func updateConfig(
        _ updated: VirtualDisplayConfig, expectedConfigFingerprint: String, write: VirtualDisplayConfigWrite = .save
    ) throws {
        try validateUserSerial(updated.serialNum)
        var candidate = settings
        try candidate.updateConfig(updated, expectedConfigFingerprint: expectedConfigFingerprint, write: write)
        try commit(candidate)
    }

    func confirmEdit(transactionID: UUID) throws {
        var candidate = settings
        try candidate.confirmEdit(transactionID: transactionID)
        try commit(candidate)
    }

    // MARK: - Preferences

    package func setRestoreOnLogin(
        _ configId: UUID,
        enabled: Bool
    ) throws {
        guard let index = configs.firstIndex(where: { $0.id == configId }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        guard settings.pendingEdit?.previous.id != configId else {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        }
        try mutateConfigs { candidate in
            var updated = candidate[index]
            updated.restoreOnLogin = enabled
            candidate[index] = updated
        }
    }

    package func setPreferredPrimary(_ primary: PreferredPrimaryDisplay?) throws {
        loadPersistedConfigsIfNeeded()
        guard primary != preferredPrimary else { return }
        var candidate = settings
        candidate.preferredPrimary = primary
        try commit(candidate)
    }

    // MARK: - Reorder

    @discardableResult
    package func reorderConfigs(orderedIDs: [UUID]) throws -> Bool {
        guard let reordered = Self.reorderedConfigs(configs, orderedIDs: orderedIDs) else { return false }
        try mutateConfigs { $0 = reordered }
        return true
    }

    package static func reorderedConfigs(_ configs: [VirtualDisplayConfig], orderedIDs: [UUID]) -> [VirtualDisplayConfig]? {
        let requested = Set(orderedIDs)
        guard requested.count == orderedIDs.count else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: configs.map { ($0.id, $0) })
        let prefix = orderedIDs.compactMap { byID[$0] }
        guard prefix.count == orderedIDs.count else { return nil }
        let reordered = prefix + configs.filter { !requested.contains($0.id) }
        return reordered == configs ? nil : reordered
    }

    // MARK: - Serial number

    private func validateUserSerial(_ serial: UInt32) throws {
        guard !ExternalHiDPICompanionCoordinator.reservedSerials.contains(serial) else {
            throw VirtualDisplayOperationError.invalidConfiguration(String(localized: "Please enter a valid serial number."))
        }
    }

    package func nextAvailableSerialNumber() -> UInt32 {
        let activeNumbers = activeSerialNumbersProvider()
        let configNumbers = Set(configs.map { $0.serialNum })
        var usedNumbers = activeNumbers.union(configNumbers)
        if let pending = settings.pendingEdit { usedNumbers.insert(pending.previous.serialNum) }

        var next: UInt32 = 1
        while usedNumbers.contains(next) {
            next += 1
            if next == ExternalHiDPICompanionCoordinator.reservedSerials.lowerBound {
                next = ExternalHiDPICompanionCoordinator.reservedSerials.upperBound + 1
            }
        }
        return next
    }

    // MARK: - Persistence

    private func mutateConfigs(
        _ mutation: (inout [VirtualDisplayConfig]) throws -> Void
    ) throws {
        var candidate = settings
        try mutation(&candidate.configs)
        try commit(candidate)
    }

    private func commit(_ candidate: VirtualDisplaySettings) throws {
        try configRepository.save(candidate)
        settings = candidate
        persistedConfigLoadResult = .succeeded(configs: configs)
    }

}
