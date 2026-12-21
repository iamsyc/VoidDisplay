import Foundation
import Darwin
import OSLog
package enum PersistenceMode: Equatable {
    case production
    case testIsolatedWritable
}
package enum PersistenceWriteViolation: Error, Equatable {
    case blockedProductionWrite(path: String, operation: String)
}
package struct PersistenceContext {
    package static let xCTestConfigurationEnvironmentKey = "XCTestConfigurationFilePath"
    package static let uiTestModeEnvironmentKey = "VOIDDISPLAY_UI_TEST_MODE"
    package static let testIsolationIDEnvironmentKey = "VOIDDISPLAY_TEST_ISOLATION_ID"
    package static let persistenceModeEnvironmentKey = "VOIDDISPLAY_PERSISTENCE_MODE"
    package static let testIsolatedModeValue = "test_isolated"
    package static let defaultBundleIdentifier = "com.developerchen.voiddisplay"

    package let mode: PersistenceMode
    package let bundleIdentifier: String
    package let appSupportRootURL: URL
    package let displayShareIDMappingsURL: URL
    package let virtualDisplayConfigsURL: URL
    package let userDefaults: UserDefaults

    package static let uiBundleIdentifier = defaultBundleIdentifier + ".ui-app"
    package static let acceptanceBundleIdentifier = defaultBundleIdentifier + ".acceptance"
    private let productionAppSupportRootURL: URL
    private let hasIsolationID: Bool

    package static func resolve(
        environment: [String: String],
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? defaultBundleIdentifier,
        applicationSupportDirectory: URL? = nil
    ) -> PersistenceContext {
        let support = (applicationSupportDirectory ?? resolveApplicationSupportDirectory(fileManager: .default))
            .standardizedFileURL.resolvingSymlinksInPath()
        // The daily app identity never comes from a test runner or a suffixed app.
        let productionRoot = support.appendingPathComponent(defaultBundleIdentifier, isDirectory: true)
        let dedicated = bundleIdentifier == uiBundleIdentifier || bundleIdentifier == acceptanceBundleIdentifier
        let isolated = dedicated || environment[persistenceModeEnvironmentKey] == testIsolatedModeValue
            || environment[xCTestConfigurationEnvironmentKey] != nil
            || environment[testIsolationIDEnvironmentKey] != nil || environment[uiTestModeEnvironmentKey] == "1"
        let mode: PersistenceMode = isolated ? .testIsolatedWritable : .production
        let identifier = dedicated ? bundleIdentifier : defaultBundleIdentifier
        let isolationID = validatedIsolationID(environment[testIsolationIDEnvironmentKey])
        let domain = isolated ? "\(identifier).tests.\(isolationID ?? UUID().uuidString)" : identifier
        let root = support.appendingPathComponent(domain, isDirectory: true)
        return PersistenceContext(
            mode: mode,
            bundleIdentifier: domain,
            appSupportRootURL: root,
            displayShareIDMappingsURL: root.appendingPathComponent("display-share-id-mappings.json"),
            virtualDisplayConfigsURL: root.appendingPathComponent("virtual-displays.json"),
            userDefaults: resolveUserDefaults(mode: mode, bundleIdentifier: domain),
            productionAppSupportRootURL: productionRoot,
            hasIsolationID: isolationID != nil
        )
    }

    // Reject an invalid identity instead of folding two different runs onto the same directory.
    package static func validatedIsolationID(_ value: String?) -> String? {
        guard let value, (1...96).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return value
    }

    package func guardWriteAllowed(targetURL: URL, operation: String) -> Bool {
        guard mode == .testIsolatedWritable else { return true }
        guard hasIsolationID, targetURL.isFileURL, !targetURL.pathComponents.contains(".."),
              targetURL.path.hasPrefix(appSupportRootURL.path + "/"),
              isIsolatedPath(targetURL) else {
            Logger(subsystem: Self.defaultBundleIdentifier, category: "persistence")
                .error("Blocked write outside test isolation (operation: \(operation, privacy: .public)).")
            return false
        }
        return true
    }

    private func isIsolatedPath(_ target: URL) -> Bool {
        // Resolving an absent leaf can leave intermediate or dangling links unresolved.
        // Inspect each component before both directory creation and destructive operations.
        var entry = target
        while true {
            var info = stat()
            if lstat(entry.path, &info) == 0 {
                if (info.st_mode & S_IFMT) == S_IFLNK { return false }
            } else if errno != ENOENT { return false }
            if entry.path == appSupportRootURL.path { break }
            entry.deleteLastPathComponent()
            if entry.path == "/" { return false }
        }
        // resolvingSymlinksInPath leaves a dangling daily alias unresolved. Creating
        // this run's directory could otherwise make the alias live for the first time.
        let protected = productionAppSupportRootURL.path
        var info = stat()
        if lstat(protected, &info) == 0 {
            guard access(protected, F_OK) == 0 else { return false }
        } else if errno != ENOENT { return false }
        let daily = productionAppSupportRootURL.resolvingSymlinksInPath().path
        let root = appSupportRootURL.path
        return root != daily && !root.hasPrefix(daily + "/") && !daily.hasPrefix(root + "/")
            && appSupportRootURL.resolvingSymlinksInPath().path == root
    }

    package var diagnosticsDirectoryURL: URL {
        appSupportRootURL.appendingPathComponent("diagnostics", isDirectory: true)
    }

    package var observabilityDirectoryURL: URL {
        diagnosticsDirectoryURL.appendingPathComponent("observability", isDirectory: true)
    }

    package var observabilityEventsDirectoryURL: URL {
        observabilityDirectoryURL.appendingPathComponent("events", isDirectory: true)
    }

    package var observabilityIssuesURL: URL {
        observabilityDirectoryURL.appendingPathComponent("recent-issues.json", isDirectory: false)
    }

    package var observabilityCurrentStateURL: URL {
        observabilityDirectoryURL
            .appendingPathComponent("current-state.json", isDirectory: false)
    }

    package var observabilityHealthSummaryURL: URL {
        observabilityDirectoryURL
            .appendingPathComponent("health-summary.json", isDirectory: false)
    }

    package var observabilityRecentEventsURL: URL {
        observabilityDirectoryURL
            .appendingPathComponent("recent-events.ndjson", isDirectory: false)
    }

    package var observabilityExportsDirectoryURL: URL {
        observabilityDirectoryURL.appendingPathComponent("exports", isDirectory: true)
    }

    private static func resolveApplicationSupportDirectory(fileManager: FileManager) -> URL {
        do {
            return try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        } catch {
            preconditionFailure("Failed to resolve application support directory: \(error)")
        }
    }

    private static func resolveUserDefaults(
        mode: PersistenceMode,
        bundleIdentifier: String
    ) -> UserDefaults {
        switch mode {
        case .production:
            return .standard
        case .testIsolatedWritable:
            guard let isolated = UserDefaults(suiteName: bundleIdentifier) else {
                preconditionFailure("Failed to create isolated UserDefaults suite: \(bundleIdentifier)")
            }
            return isolated
        }
    }
}
