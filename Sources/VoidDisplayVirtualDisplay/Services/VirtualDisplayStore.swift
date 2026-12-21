import VoidDisplayFoundation
import VoidDisplayObservability
import Darwin
import Foundation
package struct VirtualDisplayStoreDiagnostics {
    package let primaryStoreURL: URL
    package let isTestIsolatedPath: Bool

    package init(primaryStoreURL: URL, isTestIsolatedPath: Bool) {
        self.primaryStoreURL = primaryStoreURL
        self.isTestIsolatedPath = isTestIsolatedPath
    }

    package var summary: String {
        [
            "primary=\(primaryStoreURL.path)",
            "testIsolated=\(isTestIsolatedPath)"
        ]
        .joined(separator: " | ")
    }
}
package enum VirtualDisplayConfigStoreError: Error {
    case unsupportedSchemaVersion(expected: Int, actual: Int)
    case decodingFailed(underlying: Error)
    case invalidConfiguration(index: Int, reason: String)
    case ioFailed(operation: String, underlying: Error)
}

extension VirtualDisplayConfigStoreError: LocalizedError {
    package var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let expected, let actual):
            return "Unsupported virtual display config schema version \(actual). Expected \(expected)."
        case .decodingFailed(let underlying):
            return "Failed to decode virtual display config file: \(underlying.localizedDescription)"
        case .invalidConfiguration(let index, let reason):
            return "Invalid virtual display config at index \(index): \(reason)"
        case .ioFailed(let operation, let underlying):
            return "Virtual display config \(operation) failed: \(underlying.localizedDescription)"
        }
    }
}

package extension VirtualDisplayConfigStoreError {
    var userFacingMessage: String {
        switch self {
        case .unsupportedSchemaVersion:
            return String(localized: "The virtual display config file format is not supported by this build. Reset the config file to continue.")
        case .decodingFailed, .invalidConfiguration:
            return String(localized: "The virtual display config file is corrupted or invalid. Reset the config file to continue.")
        case .ioFailed:
            return String(localized: "The virtual display config file could not be accessed. Check the file path/permissions, or reset the config file.")
        }
    }
}

package enum PreferredPrimaryDisplay: Codable, Equatable, Sendable {
    case independent(UUID)
    case physical(String)
}

package enum VirtualDisplayConfigWrite: Sendable {
    case save
    case stage(UUID)
    case rollback(UUID)
}

/// List order and primary preference form one atomic record. A display ID is never persisted.
package struct VirtualDisplaySettings: Codable, Equatable, Sendable {
    // The display queue owns at most one apply transaction. Only that display is restored,
    // even when the list was reordered or a peer was edited while waiting for a decision.
    struct PendingEdit: Codable, Equatable, Sendable {
        let transactionID: UUID
        let previous: VirtualDisplayConfig
    }

    static let currentSchemaVersion = 4
    private let schemaVersion: Int
    package var configs: [VirtualDisplayConfig]
    var preferredPrimary: PreferredPrimaryDisplay?
    private(set) var pendingEdit: PendingEdit?

    // A staged serial change must not allow another display to take the rollback identity.
    package var reservedSerialNumbers: Set<UInt32> {
        var numbers = Set(configs.map(\.serialNum))
        if let pendingEdit { numbers.insert(pendingEdit.previous.serialNum) }
        return numbers
    }

    package init(configs: [VirtualDisplayConfig] = [], preferredPrimary: PreferredPrimaryDisplay? = nil) {
        self.schemaVersion = Self.currentSchemaVersion
        self.configs = configs
        self.preferredPrimary = preferredPrimary
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw VirtualDisplayConfigStoreError.unsupportedSchemaVersion(
                expected: Self.currentSchemaVersion, actual: schemaVersion
            )
        }
        configs = try values.decode([VirtualDisplayConfig].self, forKey: .configs)
        preferredPrimary = try values.decodeIfPresent(PreferredPrimaryDisplay.self, forKey: .preferredPrimary)
        pendingEdit = try values.decodeIfPresent(PendingEdit.self, forKey: .pendingEdit)
    }

    package mutating func updateConfig(
        _ updated: VirtualDisplayConfig, expectedConfigFingerprint: String, write: VirtualDisplayConfigWrite
    ) throws {
        guard let index = configs.firstIndex(where: { $0.id == updated.id }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        guard configs[index].editRebuildFingerprint == expectedConfigFingerprint else {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        }
        switch write {
        case .save:
            // An explicit subsequent save owns this configuration, including across a restart.
            if pendingEdit?.previous.id == updated.id { pendingEdit = nil }
        case .stage(let id):
            guard pendingEdit == nil else { throw VirtualDisplayEditRebuildPersistenceError.editRequestStale }
            pendingEdit = PendingEdit(transactionID: id, previous: configs[index])
        case .rollback(let id):
            guard pendingEdit?.transactionID == id, pendingEdit?.previous == updated else {
                throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
            }
            pendingEdit = nil
        }
        configs[index] = updated
    }

    package mutating func confirmEdit(transactionID: UUID) throws {
        guard pendingEdit?.transactionID == transactionID else {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        }
        pendingEdit = nil
    }

    func recoveringPendingEdit() throws -> Self? {
        guard let pendingEdit else { return nil }
        guard let index = configs.firstIndex(where: { $0.id == pendingEdit.previous.id }) else {
            throw VirtualDisplayConfigStoreError.invalidConfiguration(index: configs.count, reason: "missing pending edit target")
        }
        var recovered = self
        recovered.configs[index] = pendingEdit.previous
        recovered.pendingEdit = nil
        return recovered
    }
}

package struct VirtualDisplayStore {
    private let fileManager: FileManager
    private let storeURL: URL
    private let context: PersistenceContext

    package init(persistenceContext: PersistenceContext, storeURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.storeURL = storeURL ?? persistenceContext.virtualDisplayConfigsURL
        self.context = persistenceContext
    }

    package func load() throws -> VirtualDisplaySettings {
        let data: Data
        do {
            data = try Data(contentsOf: storeURL)
        } catch CocoaError.fileReadNoSuchFile {
            return .init()
        } catch {
            throw VirtualDisplayConfigStoreError.ioFailed(operation: "load", underlying: error)
        }
        return try decodeConfigs(from: data)
    }

    package func save(_ settings: VirtualDisplaySettings) throws {
        try ensureWriteAllowed(operation: "save")
        do {
            try fileManager.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
        } catch {
            throw VirtualDisplayConfigStoreError.ioFailed(operation: "create directory", underlying: error)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try validate(settings)
        let data = try encoder.encode(settings)
        do {
            try data.write(to: storeURL, options: [.atomic])
        } catch {
            throw VirtualDisplayConfigStoreError.ioFailed(operation: "save", underlying: error)
        }
    }

    package func reset() throws {
        try ensureWriteAllowed(operation: "reset")
        // Reset owns one file. unlink also refuses to recursively remove a directory at this path.
        if unlink(storeURL.path) != 0 {
            let code = errno
            guard code != ENOENT else { return }
            throw VirtualDisplayConfigStoreError.ioFailed(
                operation: "reset",
                underlying: NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            )
        }
    }

    package func diagnostics() -> VirtualDisplayStoreDiagnostics {
        return VirtualDisplayStoreDiagnostics(
            primaryStoreURL: storeURL,
            isTestIsolatedPath: context.mode == .testIsolatedWritable
        )
    }

    package func decodeConfigs(from data: Data) throws -> VirtualDisplaySettings {
        do {
            let settings = try JSONDecoder().decode(VirtualDisplaySettings.self, from: data)
            try validate(settings)
            return settings
        } catch let error as VirtualDisplayConfigStoreError {
            throw error
        } catch {
            throw VirtualDisplayConfigStoreError.decodingFailed(underlying: error)
        }
    }

    private func ensureWriteAllowed(operation: String) throws {
        guard context.guardWriteAllowed(targetURL: storeURL, operation: operation) else {
            throw PersistenceWriteViolation.blockedProductionWrite(
                path: storeURL.path,
                operation: operation
            )
        }
    }

    private func validate(_ settings: VirtualDisplaySettings) throws {
        try validateCollection(settings)
        // A concurrent write must also leave the pre-trial serial and primary reference valid.
        if let restored = try settings.recoveringPendingEdit() {
            try validateCollection(restored)
        }
    }

    private func validateCollection(_ settings: VirtualDisplaySettings) throws {
        var usedSerials: Set<UInt32> = []
        var usedIDs: Set<UUID> = []

        for (index, config) in settings.configs.enumerated() {
            guard config.serialNum > 0, !ExternalHiDPICompanionCoordinator.reservedSerials.contains(config.serialNum) else {
                throw invalidConfig(index, "serial number must be positive and outside the companion range")
            }
            guard usedSerials.insert(config.serialNum).inserted else {
                throw invalidConfig(index, "serial number must be unique")
            }
            guard usedIDs.insert(config.id).inserted else {
                throw invalidConfig(index, "id must be unique")
            }
            guard !config.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw invalidConfig(index, "display name cannot be empty")
            }
            if let panel = config.rendering.targetPixels, panel.width == 0 || panel.height == 0 {
                throw invalidConfig(index, "target pixels must be positive")
            }
            guard config.physicalWidth > 0, config.physicalHeight > 0 else {
                throw invalidConfig(index, "physical size must be greater than 0")
            }
            guard DisplayModePolicy.allows(config.modes, rendering: config.rendering, physicalSize: config.physicalSize) else {
                throw invalidConfig(index, "unsupported or duplicate display mode")
            }
        }

        switch settings.preferredPrimary {
        case .independent(let id) where !usedIDs.contains(id):
            throw invalidConfig(settings.configs.count, "unknown preferred display")
        case .physical(let identifier) where identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            throw invalidConfig(settings.configs.count, "missing physical display identity")
        default:
            break
        }
    }

    private func invalidConfig(_ index: Int, _ reason: String) -> VirtualDisplayConfigStoreError {
        .invalidConfiguration(index: index, reason: reason)
    }
}
