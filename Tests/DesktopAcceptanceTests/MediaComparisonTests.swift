import Foundation
import Testing
import VoidDisplayTestingSupport
@testable import DesktopAcceptance

struct MediaComparisonTests {
    private let source = FrameMarker.Source(run: 42, target: 1, phase: 1)

    private func sample(_ seconds: Double, fps: Double = 60, ms: Double = 20, cpu: Double = 0.5,
                        received: (width: Int, height: Int) = (1440, 900),
                        stats: ViewerSample.Stats? = nil,
                        markerSource: FrameMarker.Source? = nil) throws -> MediaSample {
        let marker = FrameMarker(source: markerSource ?? source, sequence: UInt32(seconds + 1), milliseconds: 10_000)
        return try MediaSample(
            elapsed: seconds, source: source,
            frame: ViewerSample(bits: marker.bits, width: received.width, height: received.height,
                                expectedMilliseconds: 10_000 + ms, readMilliseconds: 0.2,
                                stats: stats ?? .init(timestamp: floor(seconds / 2) * 2000, framesPerSecond: fps,
                                                      bitrateBps: 2e6, framesDropped: 0, presentationDrops: 0)),
            process: ProcessReading(relay: 1, cpuNanoseconds: UInt64(seconds * cpu * 1e9), residentBytes: 400_000)
        )
    }

    private func round(_ build: String, fps: Double = 60, ms: Double = 20, cpu: Double = 0.5,
                       received: (Int, Int) = (1440, 900), browser: String = "Safari", lowPowerMode: Bool = false, omit: ClosedRange<Int>? = nil,
                       stats: (Int) -> ViewerSample.Stats? = { _ in nil }) throws -> MediaRound {
        let clock = ManualTestClock()
        let start = clock.now
        clock.advance(by: .seconds(30))
        let warmup = start.duration(to: clock.now).seconds
        let origin = clock.now
        var samples = [MediaSample]()
        for index in 0...90 {
            if omit?.contains(index) != true {
                let elapsed = origin.duration(to: clock.now).seconds
                samples.append(try sample(elapsed, fps: fps, ms: ms, cpu: cpu, received: received, stats: stats(index)))
            }
            clock.advance(by: .seconds(1))
        }
        return MediaRound(sourceFingerprint: build, appSha256: build + "_image",
                          load: MediaLoad(browser: browser, sourceWidth: 1440, sourceHeight: 900, serial: 7,
                                          refreshRate: 60, onlineDisplays: 3, remoteClients: [],
                                          requestedPerformanceMode: "automatic", lowPowerMode: lowPowerMode,
                                          externalEncoderActivity: "unknown", remoteSessionActivity: "unknown"),
                          warmup: warmup, samples: samples, timestampMismatches: 0)
    }

    @Test func differentEnergyModesAreNotComparable() throws {
        let baseline = try round("previous")
        let candidate = try round("candidate", lowPowerMode: true)
        #expect(throws: AcceptanceFailure.self) { try MediaComparison([baseline, candidate]) }
    }

    @Test func recordedComparisonRecomputesFromActualSamples() throws {
        let rounds = try [round("reference"), round("candidate")]
        var report = AcceptanceReport(stage: .media)
        report.rounds = rounds
        report.comparison = try MediaComparison(rounds)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try MediaComparison.verify(encoder.encode(report))
        report.rounds[1] = try round("candidate", fps: 40)
        #expect(throws: AcceptanceFailure.self) { try MediaComparison.verify(encoder.encode(report)) }
    }

    @Test func gapsMismatchedMarkerAndInvalidTimingCannotPass() throws {
        _ = try round("a").metrics()
        for range in [0...1, 17...20, 90...90] {
            #expect(throws: AcceptanceFailure.self) { try round("a", omit: range).metrics() }
        }
        #expect(throws: AcceptanceFailure.self) { try sample(3, ms: -1) }
        #expect(throws: AcceptanceFailure.self) {
            try sample(3, markerSource: .init(run: 42, target: 2, phase: 1))
        }
    }

    @Test func warmupCannotHideAFrameRateRegression() throws {
        let baseline = try round("a")
        // 5,125 frames in 90 s falls below 57 fps. Adding the last 120 frames
        // of warmup would incorrectly clear that threshold over 92 s.
        let candidate = try round("b", fps: 57) { second in
            if second < 2 {
                return .init(timestamp: 0, framesPerSecond: 60, bitrateBps: 4e6, framesDropped: 9, presentationDrops: 8)
            }
            guard second < 12 else { return nil }
            return .init(timestamp: Double(second / 2) * 2000, framesPerSecond: 56.5,
                         bitrateBps: 2e6, framesDropped: 0, presentationDrops: 0)
        }
        let metrics = try candidate.metrics()
        #expect(metrics.fps == 5125.0 / 90)
        #expect(metrics.bitrate == 2e6 && metrics.decodeDrops == 0 && metrics.presentationDrops == 0)
        #expect(try !MediaComparison([baseline, candidate]).passed)
    }

    @Test func ratesUseTheMeasuredIntervalAndDropsCountOnce() throws {
        let measured = try round("a") { second in
            switch second {
            case 1...3:
                return .init(timestamp: 1000, framesPerSecond: 90, bitrateBps: 5e6, framesDropped: 1, presentationDrops: 2)
            case 4...5:
                return .init(timestamp: 4000, framesPerSecond: 50, bitrateBps: 1e6, framesDropped: 3, presentationDrops: 4)
            default: return nil
            }
        }
        let metrics = try measured.metrics()
        #expect(metrics.fps == 60 && metrics.bitrate == 2e6)
        #expect(metrics.decodeDrops == 4 && metrics.presentationDrops == 6)
    }

    @Test func receiverMustCoverTheEntireWindowWithoutMissingAnInterval() throws {
        for missing in [40, 90] {
            let measured = try round("a") { second in
                guard second == missing || second == missing + 1 else { return nil }
                return .init(timestamp: Double(missing - 2) * 1000, framesPerSecond: 60,
                             bitrateBps: 2e6, framesDropped: 0, presentationDrops: 0)
            }
            #expect(throws: AcceptanceFailure.self) { try measured.metrics() }
        }
    }

    @Test func requiresExactlyOneComparablePair() throws {
        let a = try round("a")
        let b = try round("b")
        let other = try round("b", browser: "Other")
        #expect(try MediaComparison([a, b]).passed)
        let invalid: [[MediaRound]] = [[], [a], [a, a], [a, other], [a, b, b], [a, b, a, b], [a, b, a, b, a, b]]
        for rounds in invalid {
            #expect(throws: AcceptanceFailure(.unknown, "media_sources_or_load_not_comparable")) {
                try MediaComparison(rounds)
            }
        }
    }

    @Test func receiverResolutionMustMatchBetweenBuilds() throws {
        let baseline = try round("a")
        let smaller = try round("b", cpu: 0.3, received: (1280, 800))
        #expect(smaller.load == baseline.load)
        #expect(try smaller.metrics().withinThresholds(of: baseline.metrics()))
        let mismatch = AcceptanceFailure(.unknown, "media_receiver_resolution_changed")
        #expect(throws: mismatch) {
            try MediaComparison([baseline, smaller])
        }
        for size in [(1280, 900), (1440, 800)] {
            let candidate = try round("b", received: size)
            #expect(throws: mismatch) {
                try MediaComparison([baseline, candidate])
            }
        }
    }

    @Test func singlePairAppliesThresholdsDirectly() throws {
        let a = try round("a")
        let boundary = try round("b", fps: 57, ms: 22, cpu: 0.55)
        let comparison = try MediaComparison([a, boundary])
        let base = try a.metrics()
        let measured = try boundary.metrics()
        #expect(comparison.passed)
        #expect(comparison.baseline == base)
        #expect(comparison.candidate == measured)
        for regression in [try round("b", fps: 56), try round("b", ms: 23), try round("b", cpu: 0.56)] {
            #expect(try !MediaComparison([a, regression]).passed)
        }
        let memory = MediaMetrics(cpu: base.cpu, rss: base.rss * 1.11, fps: base.fps, latencyMs: base.latencyMs,
                                  bitrate: base.bitrate, decodeDrops: 0, presentationDrops: 0)
        #expect(!memory.withinThresholds(of: base))
    }
}
