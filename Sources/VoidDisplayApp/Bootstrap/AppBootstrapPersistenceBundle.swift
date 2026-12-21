import Foundation
import Darwin
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplayObservability
import VoidDisplaySupport

@MainActor
struct AppBootstrapPersistenceBundle {
    let environment: [String: String]
    let context: PersistenceContext
    let useCaptureFixture: Bool
    let capturePerformancePreferences: CapturePerformancePreferences
    let observability: ObservabilityCenter
    let feedbackController: AppSettingsFeedbackController
}

extension AppBootstrap {
    static func makePersistenceBundle(
        configuration: AppBootstrapConfiguration, role: AppLaunchRole
    ) -> AppBootstrapPersistenceBundle {
        var environment = ProcessInfo.processInfo.environment
        let unitTest = role == .unitTest
        if unitTest || configuration.preview {
            environment[PersistenceContext.testIsolationIDEnvironmentKey] = UUID().uuidString
            environment[PersistenceContext.xCTestConfigurationEnvironmentKey] = "isolated"
        }
        let support = unitTest ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/bootstrap-tests", isDirectory: true) : nil
        let context = PersistenceContext.resolve(environment: environment, applicationSupportDirectory: support)
        guard context.guardWriteAllowed(targetURL: context.virtualDisplayConfigsURL, operation: "bootstrap"),
              context.guardWriteAllowed(targetURL: context.displayShareIDMappingsURL, operation: "bootstrap"),
              context.guardWriteAllowed(targetURL: context.observabilityDirectoryURL, operation: "bootstrap")
        else { exit(EXIT_FAILURE) }
        if unitTest {
            // SwiftPM tests can retain asynchronous writers until the test process exits.
            // UI and acceptance runs own their directories across application restarts.
            let root = context.appSupportRootURL
            let domain = context.bundleIdentifier
            atexit_b { @Sendable in
                UserDefaults.standard.removePersistentDomain(forName: domain)
                try? FileManager.default.removeItem(at: root)
            }
        }
        let capturePerformancePreferences = CapturePerformancePreferences(defaults: context.userDefaults)
        let sanitizer = ObservabilitySanitizer()
        let observability = ObservabilityCenter(
            eventStore: EventStore(directoryURL: context.observabilityEventsDirectoryURL),
            issueStore: IssueStore(fileURL: context.observabilityIssuesURL),
            snapshotWriter: AgentSnapshotWriter(
                currentStateURL: context.observabilityCurrentStateURL,
                healthSummaryURL: context.observabilityHealthSummaryURL,
                recentEventsURL: context.observabilityRecentEventsURL
            ),
            exporter: FeedbackBundleExporter(
                exportsDirectoryURL: context.observabilityExportsDirectoryURL,
                virtualDisplayConfigsURL: context.virtualDisplayConfigsURL,
                displayShareMappingsURL: context.displayShareIDMappingsURL,
                sanitizer: sanitizer
            ),
            observabilityDirectoryURL: context.observabilityDirectoryURL,
            sanitizer: sanitizer
        )
        let supportHistoryStore = SupportHistoryStore(
            historyFileURL: context.observabilityDirectoryURL
                .appendingPathComponent("support-history.json", isDirectory: false)
        )
        let feedbackController = makeFeedbackController(
            context: context,
            historyStore: supportHistoryStore
        )

        return AppBootstrapPersistenceBundle(
            environment: environment,
            context: context,
            useCaptureFixture: unitTest || configuration.preview || role == .ui,
            capturePerformancePreferences: capturePerformancePreferences,
            observability: observability,
            feedbackController: feedbackController
        )
    }

    private static func makeFeedbackController(
        context: PersistenceContext,
        historyStore: SupportHistoryStore
    ) -> AppSettingsFeedbackController {
        return AppSettingsFeedbackController(
            defaults: context.userDefaults,
            historyStore: historyStore,
            revealAction: context.mode == .production ? nil : { _ in },
            copyAction: context.mode == .production ? nil : { _ in }
        )
    }
}
