import AppKit

struct MediaLoad: Codable, Equatable {
    let browser: String
    let sourceWidth, sourceHeight, serial: UInt32
    let refreshRate: Double
    let onlineDisplays: Int
    let remoteClients: [String]
    let requestedPerformanceMode: String
    let lowPowerMode: Bool
    let externalEncoderActivity: String
    let remoteSessionActivity: String

    @MainActor static func current(_ panel: MarkerPanel, browser: BrowserSession) throws -> Self {
        let id = panel.displayID
        guard let mode = CGDisplayCopyDisplayMode(id) else { throw AcceptanceFailure(.unknown, "media_mode_unknown") }
        // Record only categories, never paths, names of windows, account IDs or addresses.
        let remote = ["rustdesk", "screensharing", "teamviewer", "anydesk", "parsec", "jumpdesktop"]
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        return Self(browser: browser.version, sourceWidth: UInt32(mode.pixelWidth),
                    sourceHeight: UInt32(mode.pixelHeight), serial: CGDisplaySerialNumber(id),
                    refreshRate: mode.refreshRate, onlineDisplays: try DisplayList.read().outputs.count,
                    remoteClients: remote.filter { kind in running.contains { $0.contains(kind) } },
                    requestedPerformanceMode: CandidateProcess.performanceMode,
                    lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    externalEncoderActivity: "unknown", remoteSessionActivity: "unknown")
    }
}

/// The measured process set includes the signed application and its active Relay.
struct ProcessReading {
    let relay: pid_t
    let cpuNanoseconds: UInt64
    let residentBytes: UInt64

    @MainActor static func read(_ app: CandidateProcess) throws -> Self {
        let relays = try app.readHelpers().filter { $0.executable == app.relayPath }
        guard relays.count == 1, let relay = relays.first?.pid else {
            throw AcceptanceFailure(.unknown, "relay_not_identified")
        }
        var cpu: UInt64 = 0, rss: UInt64 = 0
        for pid in [app.pid, relay] {
            var value = proc_taskinfo()
            let length = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &value, length) == length else {
                throw AcceptanceFailure(.unknown, "process_metrics_unavailable")
            }
            cpu += value.pti_total_user + value.pti_total_system
            rss += value.pti_resident_size
        }
        return Self(relay: relay, cpuNanoseconds: cpu, residentBytes: rss)
    }
}

struct MediaSample: Codable, Equatable {
    let elapsed: Double
    let sequence: UInt32
    let cpuSeconds, rss, latencyMs, readMs: Double
    let width, height: Int
    let stats: ViewerSample.Stats

    init(elapsed: Double, source: FrameMarker.Source, frame: ViewerSample, process: ProcessReading) throws {
        guard let marker = frame.marker, marker.source == source, let expected = frame.expectedMilliseconds,
              let read = frame.readMilliseconds, let stats = frame.stats,
              expected.isFinite, expected > Double(marker.milliseconds), read >= 0, read.isFinite,
              frame.width > 0, frame.height > 0, process.residentBytes > 0,
              stats.framesPerSecond > 0, stats.bitrateBps > 0,
              stats.framesDropped >= 0, stats.presentationDrops >= 0 else {
            throw AcceptanceFailure(.unknown, "media_sample_incomplete")
        }
        self.elapsed = elapsed
        sequence = marker.sequence
        cpuSeconds = Double(process.cpuNanoseconds) / 1e9
        rss = Double(process.residentBytes)
        latencyMs = expected - Double(marker.milliseconds)
        readMs = read
        width = frame.width
        height = frame.height
        self.stats = stats
    }
}

struct MediaMetrics: Codable, Equatable {
    let cpu, rss, fps, latencyMs, bitrate, decodeDrops, presentationDrops: Double

    func withinThresholds(of baseline: Self) -> Bool {
        fps >= baseline.fps * 0.95 && cpu <= baseline.cpu * 1.10
            && rss <= baseline.rss * 1.10 && latencyMs <= baseline.latencyMs * 1.10
    }
}

struct MediaRound: Codable, Equatable {
    let sourceFingerprint, appSha256: String
    let load: MediaLoad
    let warmup: Double
    let samples: [MediaSample]
    let timestampMismatches: Int

    func metrics() throws -> MediaMetrics {
        guard warmup >= 30, timestampMismatches == 0,
              samples.allSatisfy({ sample in
                  sample.width > 0 && sample.height > 0 && sample.rss > 0 && sample.latencyMs > 0 &&
                      sample.readMs >= 0 && sample.cpuSeconds >= 0 && sample.stats.framesPerSecond > 0 &&
                      sample.stats.bitrateBps > 0 && sample.stats.framesDropped >= 0 && sample.stats.presentationDrops >= 0
              }),
              let first = samples.first, let last = samples.last, first.elapsed == 0,
              last.elapsed >= 90, last.stats.timestamp - first.stats.timestamp >= 90_000,
              last.cpuSeconds > first.cpuSeconds else {
            throw AcceptanceFailure(.unknown, "media_window_incomplete")
        }
        // Diagnostics describe the interval ending at their timestamp. Use the first
        // timestamp only as an anchor: its rates and drops belong to warmup.
        var frames = 0.0, bits = 0.0, decodeDrops = 0.0, presentationDrops = 0.0
        var lastStatsTime = first.elapsed
        for (a, b) in zip(samples, samples.dropFirst()) {
            let interval = (b.stats.timestamp - a.stats.timestamp) / 1000
            // The page polls every two seconds. Do not extend one interval's
            // rate over a missed poll, or count the same interval twice.
            guard b.elapsed > a.elapsed, b.elapsed - a.elapsed <= 2, b.sequence > a.sequence,
                  b.width == a.width, b.height == a.height, b.cpuSeconds >= a.cpuSeconds,
                  interval >= 0, interval <= 3, interval > 0 || b.stats == a.stats,
                  b.elapsed - lastStatsTime <= 4 else {
                throw AcceptanceFailure(.unknown, "media_gap_or_source_change")
            }
            guard interval > 0 else { continue }
            frames += b.stats.framesPerSecond * interval
            bits += b.stats.bitrateBps * interval
            decodeDrops += b.stats.framesDropped
            presentationDrops += b.stats.presentationDrops
            lastStatsTime = b.elapsed
        }
        let elapsed = last.elapsed - first.elapsed
        let statsSeconds = (last.stats.timestamp - first.stats.timestamp) / 1000
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        return MediaMetrics(cpu: 100 * (last.cpuSeconds - first.cpuSeconds) / elapsed, rss: mean(samples.map(\.rss)),
                            fps: frames / statsSeconds, latencyMs: mean(samples.map(\.latencyMs)),
                            bitrate: bits / statsSeconds, decodeDrops: decodeDrops, presentationDrops: presentationDrops)
    }
}

struct MediaComparison: Codable, Equatable {
    static func verify(_ data: Data) throws {
        struct Recorded: Decodable {
            let rounds: [MediaRound]
            let comparison: MediaComparison
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let recorded = try decoder.decode(Recorded.self, from: data)
        let computed = try Self(recorded.rounds)
        guard computed == recorded.comparison, computed.passed else {
            throw AcceptanceFailure(.failed, "invalid_media_comparison")
        }
    }

    let baseline: MediaMetrics
    let candidate: MediaMetrics
    var passed: Bool { candidate.withinThresholds(of: baseline) }

    init(_ rounds: [MediaRound]) throws {
        guard rounds.count == 2, rounds[0].sourceFingerprint != rounds[1].sourceFingerprint,
              rounds[0].load == rounds[1].load else {
            throw AcceptanceFailure(.unknown, "media_sources_or_load_not_comparable")
        }
        baseline = try rounds[0].metrics()
        candidate = try rounds[1].metrics()
        // Each validated round has a constant decoded size. Matching source modes
        // alone would let a lower resolution in the viewer hide a regression.
        guard let reference = rounds[0].samples.first, let received = rounds[1].samples.first,
              received.width == reference.width, received.height == reference.height else {
            throw AcceptanceFailure(.unknown, "media_receiver_resolution_changed")
        }
    }

    @MainActor static func measure(app: CandidateProcess, browser: BrowserSession,
                                   panel: MarkerPanel) async throws -> MediaRound {
        let load = try MediaLoad.current(panel, browser: browser)
        let start = ContinuousClock.now
        let warm = start + .seconds(30)
        var warmupTimestamp: Double?
        var measurementStart: ContinuousClock.Instant?
        var samples = [MediaSample]()
        var relay: pid_t?
        var lastFrame: UInt32?
        var next = start
        while true {
            try await Task.sleep(until: next, clock: .continuous)
            try panel.validate()
            try app.checkRunning()
            guard try MediaLoad.current(panel, browser: browser) == load else {
                throw AcceptanceFailure(.unknown, "media_load_changed")
            }
            let now = ContinuousClock.now
            let process = try ProcessReading.read(app)
            guard let frame = try await browser.sample(timed: now >= warm), let marker = frame.marker,
                  marker.source == panel.view.source, marker.sequence > (lastFrame ?? 0),
                  relay == nil || relay == process.relay else {
                throw AcceptanceFailure(.unknown, "missing_or_frozen_media_frame")
            }
            lastFrame = marker.sequence
            relay = process.relay
            if now >= warm {
                guard let timestamp = frame.stats?.timestamp else {
                    throw AcceptanceFailure(.unknown, "media_sample_incomplete")
                }
                // One fresh report after the warmup boundary establishes the
                // first interval start. A cached report may predate that boundary.
                if warmupTimestamp == nil { warmupTimestamp = timestamp }
                if measurementStart == nil, let warmupTimestamp, timestamp > warmupTimestamp {
                    measurementStart = now
                    next = now
                }
                if let measurementStart {
                    let elapsed = measurementStart.duration(to: now).seconds
                    samples.append(try MediaSample(elapsed: elapsed, source: panel.view.source,
                                                   frame: frame, process: process))
                    // Keep incomplete samples for diagnosis if the receiver stalls.
                    if elapsed >= 90, let first = samples.first,
                       timestamp - first.stats.timestamp >= 90_000 || elapsed >= 94 { break }
                } else if now >= warm + .seconds(4) {
                    throw AcceptanceFailure(.unknown, "media_stats_not_advancing")
                }
            }
            next += .seconds(1)
        }
        return MediaRound(sourceFingerprint: app.pinned.build.sourceFingerprint, appSha256: app.pinned.build.appSha256,
                          load: load, warmup: start.duration(to: measurementStart ?? start).seconds, samples: samples,
                          timestampMismatches: browser.timestampMismatches)
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
