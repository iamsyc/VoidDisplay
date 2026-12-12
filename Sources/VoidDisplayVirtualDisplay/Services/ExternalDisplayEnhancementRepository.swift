import Foundation
import VoidDisplayFoundation
import VoidDisplayObservability

@MainActor
package final class ExternalDisplayEnhancementRepository {
    private let context: PersistenceContext
    private let storeURL: URL
    private var profiles: [String: ExternalDisplayEnhancementProfile] = [:]
    private var loadError: (any Error)?

    package init(persistenceContext: PersistenceContext, storeURL: URL? = nil) {
        context = persistenceContext
        self.storeURL = storeURL ?? persistenceContext.appSupportRootURL.appendingPathComponent("external-display-enhancements.json")
        do {
            let data = try Data(contentsOf: self.storeURL)
            profiles = try JSONDecoder().decode([String: ExternalDisplayEnhancementProfile].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A new installation has no saved profiles.
        } catch {
            loadError = error
            AppErrorMapper.logFailure("Load external display enhancements", error: error, logger: AppLog.persistence)
        }
    }

    package func profile(for fingerprint: String) -> ExternalDisplayEnhancementProfile? {
        profiles[fingerprint]
    }

    package func allProfiles() -> [ExternalDisplayEnhancementProfile] {
        profiles.values.sorted { $0.fingerprint < $1.fingerprint }
    }

    package func upsert(_ profile: ExternalDisplayEnhancementProfile) throws {
        if let loadError { throw loadError }
        guard profiles[profile.fingerprint] != profile else { return }
        try checkWrite("Save external display enhancement")
        var updated = profiles
        updated[profile.fingerprint] = profile
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: storeURL, options: .atomic)
        profiles = updated
    }

    package func reset() throws {
        try checkWrite("Reset external display enhancements")
        do {
            try FileManager.default.removeItem(at: storeURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Already reset.
        }
        loadError = nil
        profiles.removeAll()
    }

    private func checkWrite(_ operation: String) throws {
        guard context.guardWriteAllowed(targetURL: storeURL, operation: operation) else {
            throw PersistenceWriteViolation.blockedProductionWrite(path: storeURL.path, operation: operation)
        }
    }
}
