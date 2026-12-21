import Foundation
import VoidDisplayFoundation

/// One simulated Application Support directory per test, including all roles and restarts.
package final class TestPersistence {
    package let support = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".ai-tmp/persistence-tests/\(UUID().uuidString)", isDirectory: true)
    package let runID = UUID().uuidString
    package var context: PersistenceContext { resolve() }
    private var domains = Set<String>()

    package init() {}

    package func resolve(
        bundle: String = PersistenceContext.defaultBundleIdentifier,
        run: String? = nil
    ) -> PersistenceContext {
        let context = PersistenceContext.resolve(
            environment: [PersistenceContext.testIsolationIDEnvironmentKey: run ?? runID],
            bundleIdentifier: bundle,
            applicationSupportDirectory: support
        )
        domains.insert(context.bundleIdentifier)
        return context
    }

    deinit {
        for domain in domains {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        try? FileManager.default.removeItem(at: support)
    }
}
