import AppKit
import VoidDisplayFoundation

enum AcceptanceStage: String, Encodable { case launch, single, dual, sharing, media }

struct Options {
    let stage: AcceptanceStage
    let summary: URL
    let output: URL
    let baseline: URL?

    init(_ arguments: [String]) throws {
        var values = [String: String]()
        var iterator = arguments.makeIterator()
        while let key = iterator.next() {
            guard ["--summary", "--output", "--stage", "--baseline"].contains(key), values[key] == nil,
                  let value = iterator.next(), !value.isEmpty else { throw AcceptanceFailure(.failed, "invalid_arguments") }
            values[key] = value
        }
        guard let path = values["--summary"], let report = values["--output"],
              let stage = values["--stage"].flatMap(AcceptanceStage.init),
              values["--baseline"] == nil || stage == .media else {
            throw AcceptanceFailure(.failed, "invalid_arguments")
        }
        let root = URL(fileURLWithPath: ".ai-tmp").standardizedFileURL.resolvingSymlinksInPath()
        let output = URL(fileURLWithPath: report).standardizedFileURL
        guard output.deletingLastPathComponent().resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
              output.pathExtension == "json", !FileManager.default.fileExists(atPath: output.path) else {
            throw AcceptanceFailure(.failed, "output_must_be_new_and_isolated")
        }
        self.stage = stage
        self.output = output
        summary = URL(fileURLWithPath: path)
        baseline = values["--baseline"].map { URL(fileURLWithPath: $0) }
    }
}

struct MediaSession: Encodable {
    let appSha256: String
    let entered: Bool
    let status: AcceptanceFailure.Status
    let reason: String
    let observations: [String]
    let cleanup: Restoration?
}

struct AcceptanceReport: Encodable {
    let stage: AcceptanceStage
    var status = AcceptanceFailure.Status.unknown
    var reason = "incomplete"
    var entered = false
    var sourceFingerprint: String?
    var appSha256: String?
    var cleanup: Restoration?
    var observations = [String]()
    var frames = [String: [UInt32]]()
    var receiver: String?
    var diagnostics: ViewerSample.Stats?
    var rounds = [MediaRound]()
    var mediaSessions = [MediaSession]()
    var comparison: MediaComparison?
    var elapsedSeconds = 0.0

    mutating func beginMediaSession() {
        self = AcceptanceReport(stage: .media, sourceFingerprint: sourceFingerprint, appSha256: appSha256,
                                rounds: rounds, mediaSessions: mediaSessions)
    }

    mutating func finishMediaSession(_ digest: String, failure: AcceptanceFailure? = nil) {
        mediaSessions.append(MediaSession(appSha256: digest, entered: entered, status: failure?.status ?? .passed,
                                          reason: failure?.reason ?? "passed", observations: observations, cleanup: cleanup))
    }

    mutating func fail(_ error: any Error) {
        let failure = AcceptanceFailure(error)
        status = failure.status
        reason = failure.reason
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
    }
}

@MainActor
final class AcceptanceRunner {
    let options: Options
    var report: AcceptanceReport

    init(_ options: Options) {
        self.options = options
        report = AcceptanceReport(stage: options.stage)
    }

    func run() async {
        let start = ContinuousClock.now
        do {
            let candidate = try await PinnedCandidate(options.summary)
            report.sourceFingerprint = candidate.build.sourceFingerprint
            report.appSha256 = candidate.build.appSha256
            if options.stage == .media {
                guard let previous = options.baseline else {
                    try await mediaSession(candidate)
                    report.observations.append("initial_media_measurement")
                    throw AcceptanceFailure(.blocked, "missing_media_baseline")
                }
                let baseline = try await PinnedCandidate(previous)
                guard baseline.build.sourceFingerprint != candidate.build.sourceFingerprint,
                      baseline.build.appSha256 != candidate.build.appSha256,
                      baseline.summary != candidate.summary else {
                    throw AcceptanceFailure(.failed, "identical_media_baseline")
                }
                try await mediaSession(baseline)
                // Only main publishes the terminal report. A crash or failed final write
                // must never expose the first session as proof of candidate cleanup.
                try report.save(to: options.output.appendingPathExtension("partial"))
                try await mediaSession(candidate)
                report.observations.append("media_pairs")
                let comparison = try MediaComparison(report.rounds)
                report.comparison = comparison
                guard comparison.passed else { throw AcceptanceFailure(.failed, "media_investigation_required") }
                report.observations.append("media_thresholds")
            } else {
                try await session(candidate)
            }
            try Task.checkCancellation()
            report.status = .passed
            report.reason = "passed"
        } catch { report.fail(error) }
        report.elapsedSeconds = start.duration(to: .now).seconds
    }

    private func mediaSession(_ build: PinnedCandidate) async throws {
        report.beginMediaSession()
        do {
            try await session(build)
            report.finishMediaSession(build.build.appSha256)
        } catch {
            report.finishMediaSession(build.build.appSha256, failure: AcceptanceFailure(error))
            throw error
        }
    }

    private func session(_ build: PinnedCandidate) async throws {
        try Task.checkCancellation()
        let daily = PersistenceContext.resolve(environment: [:], bundleIdentifier: PersistenceContext.defaultBundleIdentifier)
        let files = [daily.virtualDisplayConfigsURL, daily.displayShareIDMappingsURL,
                     daily.appSupportRootURL.appendingPathComponent("external-display-enhancements.json")]
        let app = try CandidateProcess(build)
        let displays = try DisplayJourney(app: app, daily: daily.virtualDisplayConfigsURL)
        let sharing = SharingJourney(displays, directory: options.output.deletingLastPathComponent())
        let outcome = try await DesktopSession.live(files: files) {
            try await app.launch {
                guard try displays.configurations().isEmpty else { throw AcceptanceFailure(.failed, "isolation_conflict") }
            }
            displays.record("process_verified")
            displays.record(app.permission ? "capture_preflight_granted" : "capture_preflight_denied")
            switch self.options.stage {
            case .launch: break
            case .single: try await displays.single()
            case .dual: try await displays.dual()
            case .sharing: try await sharing.checkPlayback()
            case .media:
                let round = try await sharing.sampleMedia {
                    try await MediaComparison.measure(app: app, browser: $0, panel: $1)
                }
                self.report.rounds.append(round)
                _ = try round.metrics()
            }
            try app.checkRunning()
            try await build.revalidate()
        } cleanup: {
            let browserClosed = await sharing.closeBrowser()
            let graceful = await app.exitApplication()
            if !graceful { displays.record("abnormal_exit") }
            sharing.removePanels()
            let helpersStopped = (try? await app.waitForHelpers()) != nil
            let offline = (try? await displays.waitOffline()) != nil
            let removed = app.removeData()
            if !browserClosed { displays.record("browser_not_released") }
            if app.process != nil { displays.record("candidate_not_released") }
            if !helpersStopped { displays.record("helper_not_released") }
            if !offline { displays.record("display_release_unverified") }
            if !removed { displays.record("test_data_not_removed") }
            return browserClosed && app.process == nil && helpersStopped && offline && removed
        }
        report.entered = app.started
        report.cleanup = outcome.cleanup
        report.observations = displays.observations
        report.frames = sharing.frames
        report.receiver = sharing.receiver
        report.diagnostics = sharing.diagnostics
        if let failure = outcome.failure { throw failure }
        if displays.observations.contains("abnormal_exit") { throw AcceptanceFailure(.failed, "abnormal_exit") }
        guard outcome.cleanup.passed else { throw AcceptanceFailure(.failed, "desktop_cleanup_failed") }
    }
}

@main
struct DesktopAcceptanceMain {
    @MainActor static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--verify-media" {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
                try MediaComparison.verify(data)
                exit(0)
            } catch { exit(1) }
        }
        guard let options = try? Options(Array(CommandLine.arguments.dropFirst())) else {
            FileHandle.standardError.write(Data("Invalid acceptance arguments or output location.\n".utf8))
            exit(2)
        }
        let runner = AcceptanceRunner(options)
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session[kCGSessionLoginDoneKey as String] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              AXIsProcessTrusted() else {
            runner.report.fail(AcceptanceFailure(.blocked, AXIsProcessTrusted() ? "no_graphical_session" : "accessibility_denied"))
            try? runner.report.save(to: options.output)
            exit(1)
        }

        let application = NSApplication.shared
        application.setActivationPolicy(options.stage == .dual ? .regular : .accessory)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
        let task = Task { @MainActor in
            await runner.run()
            do { try runner.report.save(to: options.output) } catch { exit(1) }
            exit(runner.report.status == .passed ? 0 : 1)
        }
        let sources = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { task.cancel() }
            source.resume()
            return source
        }
        withExtendedLifetime(sources) { application.run() }
    }
}
