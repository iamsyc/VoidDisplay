import Foundation
import Observation
import VoidDisplayFoundation
import VoidDisplayObservability

@MainActor
@Observable
package final class ExternalDisplayEnhancementRepository {
    private struct Document: Codable {
        let version: Int
        let profiles: [String: ExternalDisplayEnhancementProfile]
    }

    private enum StoreError: Error { case invalidDocument, conflict }

    private let context: PersistenceContext
    private let storeURL: URL
    private var profiles: [String: ExternalDisplayEnhancementProfile] = [:]
    private(set) var loadError: (any Error)?

    package init(persistenceContext: PersistenceContext, storeURL: URL? = nil) {
        context = persistenceContext
        self.storeURL = storeURL ?? persistenceContext.appSupportRootURL.appendingPathComponent("external-display-enhancements.json")
        do {
            profiles = try readProfiles()
        } catch {
            loadError = error
            AppErrorMapper.logFailure("Load external display enhancements", error: error, logger: AppLog.persistence)
        }
    }

    private func readProfiles() throws -> [String: ExternalDisplayEnhancementProfile] {
        do {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: storeURL))
            guard document.version == 1, document.profiles.allSatisfy({ key, value in
                !key.isEmpty && key == value.fingerprint && value.preferredScale.isValid
            }) else { throw StoreError.invalidDocument }
            return document.profiles
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
    }

    package func profile(for fingerprint: String) -> ExternalDisplayEnhancementProfile? {
        profiles[fingerprint]
    }

    func allProfiles() -> [ExternalDisplayEnhancementProfile] {
        profiles.values.sorted { $0.fingerprint < $1.fingerprint }
    }

    func upsert(_ profile: ExternalDisplayEnhancementProfile, replacing previous: ExternalDisplayEnhancementProfile?) throws {
        if let loadError { throw loadError }
        guard !profile.fingerprint.isEmpty, profile.preferredScale.isValid else { throw StoreError.invalidDocument }
        try checkWrite("Save external display enhancement")
        var updated = try readProfiles()
        guard updated[profile.fingerprint] == previous else { throw StoreError.conflict }
        if previous != profile {
            updated[profile.fingerprint] = profile
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Document(version: 1, profiles: updated)).write(to: storeURL, options: .atomic)
        }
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
