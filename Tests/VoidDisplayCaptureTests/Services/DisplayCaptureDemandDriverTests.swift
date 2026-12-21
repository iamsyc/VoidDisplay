@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
import Foundation
import Synchronization
import Testing
import VoidDisplayTestingSupport

private func makeDriverDemand(
    attachedPreviewSinkCount: Int = 0,
    shareTokenCount: Int = 0,
    previewShowsCursor: Bool = false,
    shareCursorOverrideCount: Int = 0,
    performanceMode: CapturePerformanceMode = .automatic
) -> DisplayCaptureDemandSnapshot {
    DisplayCaptureDemandSnapshot(
        attachedPreviewSinkCount: attachedPreviewSinkCount,
        shareTokenCount: shareTokenCount,
        previewShowsCursor: previewShowsCursor,
        shareCursorOverrideCount: shareCursorOverrideCount,
        performanceMode: performanceMode
    )
}

private extension ManualTestClock {
    func nanosecondReader() -> @Sendable () -> UInt64 {
        let origin = now
        return { [self] in
            let elapsed = (now - origin).components
            return UInt64(elapsed.seconds) * 1_000_000_000 + UInt64(elapsed.attoseconds / 1_000_000_000)
        }
    }
}

private final class DemandDriverRecorder: @unchecked Sendable {
    private struct State {
        var immediateDemands: [DisplayCaptureDemandSnapshot] = []
        var configurations: [DisplayCaptureConfiguration] = []
        var appliedConfigurations: [DisplayCaptureConfiguration] = []
        var failureCount = 0
    }

    private let state = Mutex(State())

    nonisolated func recordImmediateDemand(_ demand: DisplayCaptureDemandSnapshot) {
        state.withLock { $0.immediateDemands.append(demand) }
    }

    nonisolated func recordConfiguration(_ configuration: DisplayCaptureConfiguration) {
        state.withLock { $0.configurations.append(configuration) }
    }

    nonisolated func recordAppliedConfiguration(_ configuration: DisplayCaptureConfiguration) {
        state.withLock { $0.appliedConfigurations.append(configuration) }
    }

    nonisolated func recordFailure() {
        state.withLock { $0.failureCount += 1 }
    }

    nonisolated var immediateDemands: [DisplayCaptureDemandSnapshot] {
        state.withLock { $0.immediateDemands }
    }

    nonisolated var configurations: [DisplayCaptureConfiguration] {
        state.withLock { $0.configurations }
    }

    nonisolated var appliedConfigurations: [DisplayCaptureConfiguration] {
        state.withLock { $0.appliedConfigurations }
    }

    nonisolated var failureCount: Int {
        state.withLock { $0.failureCount }
    }
}

struct DisplayCaptureDemandDriverTests {
    @Test func stoppingDuringImmediateDemandCannotScheduleAConfiguration() async throws {
        let gate = TestEventGate("apply immediate demand")
        defer { gate.cancel() }
        let recorder = DemandDriverRecorder()
        let driver = DisplayCaptureDemandDriver(
            initialConfiguration: .init(profile: .previewOnly, frameRateTier: .fps60),
            initialDemand: makeDriverDemand(attachedPreviewSinkCount: 1),
            minimumDwellNanoseconds: 0,
            applyImmediateDemand: { _ in
                try await gate.pause()
                return false
            },
            applyConfiguration: { configuration in
                recorder.recordConfiguration(configuration)
                return true
            }
        )
        let demand = Task {
            try await gate.observing { try await driver.setDemand(makeDriverDemand(shareTokenCount: 1)) }
        }
        try await gate.waitForEntry()
        await driver.stop()
        #expect(gate.release())

        await #expect(throws: CancellationError.self) { try await demand.value }
        #expect(recorder.configurations.isEmpty)
    }

    @Test func setDemandAppliesImmediateDemandAndMixedConfiguration() async throws {
        let recorder = DemandDriverRecorder()
        let driver = DisplayCaptureDemandDriver(
            initialConfiguration: .init(profile: .previewOnly, frameRateTier: .fps60),
            initialDemand: makeDriverDemand(attachedPreviewSinkCount: 1),
            minimumDwellNanoseconds: 0,
            applyImmediateDemand: { demand in
                recorder.recordImmediateDemand(demand)
                return true
            },
            applyConfiguration: { configuration in
                recorder.recordConfiguration(configuration)
                return true
            },
            onConfigurationApplied: { configuration in
                recorder.recordAppliedConfiguration(configuration)
            },
            onConfigurationFailure: { _ in
                recorder.recordFailure()
            }
        )

        let demand = makeDriverDemand(
            attachedPreviewSinkCount: 1,
            shareTokenCount: 1,
            previewShowsCursor: true
        )
        try await driver.setDemand(demand)

        #expect(recorder.immediateDemands.last == demand)
        #expect(
            await waitUntil {
                recorder.configurations == [.init(profile: .mixed, frameRateTier: .fps60)] &&
                    recorder.appliedConfigurations == [.init(profile: .mixed, frameRateTier: .fps60)]
            }
        )
        #expect(recorder.failureCount == 0)
    }

    @Test func delayedConfigurationAppliesAfterDwellWindow() async throws {
        let clock = ManualTestClock()
        let recorder = DemandDriverRecorder()
        let driver = DisplayCaptureDemandDriver(
            initialConfiguration: .init(profile: .previewOnly, frameRateTier: .fps60),
            initialDemand: makeDriverDemand(attachedPreviewSinkCount: 1),
            minimumDwellNanoseconds: 50_000_000,
            clock: clock,
            currentTimeNanoseconds: clock.nanosecondReader(),
            applyImmediateDemand: { demand in
                recorder.recordImmediateDemand(demand)
                return true
            },
            applyConfiguration: { configuration in
                recorder.recordConfiguration(configuration)
                return true
            },
            onConfigurationApplied: { configuration in
                recorder.recordAppliedConfiguration(configuration)
            }
        )

        try await driver.setDemand(makeDriverDemand(shareTokenCount: 1))
        #expect(
            await waitUntil {
                recorder.configurations == [.init(profile: .shareOnly, frameRateTier: .fps60)]
            }
        )

        try #require(await waitUntil { !(await driver.hasConfigurationWork) })
        clock.advance(by: .nanoseconds(1))
        try await driver.setDemand(
            makeDriverDemand(attachedPreviewSinkCount: 1, shareTokenCount: 1)
        )

        try #require(await waitUntil { clock.pendingSleepCount == 1 })
        clock.advance(by: .nanoseconds(49_999_998))
        #expect(clock.pendingSleepCount == 1)
        #expect(recorder.configurations.count == 1)
        clock.advance(by: .nanoseconds(1))
        #expect(
            await waitUntil {
                recorder.configurations == [
                    .init(profile: .shareOnly, frameRateTier: .fps60),
                    .init(profile: .mixed, frameRateTier: .fps60)
                ]
            }
        )
    }

    @Test func newerDemandCancelsObsoleteDelayedTransition() async throws {
        let clock = ManualTestClock()
        let recorder = DemandDriverRecorder()
        let driver = DisplayCaptureDemandDriver(
            initialConfiguration: .init(profile: .previewOnly, frameRateTier: .fps60),
            initialDemand: makeDriverDemand(attachedPreviewSinkCount: 1),
            minimumDwellNanoseconds: 50_000_000,
            clock: clock,
            currentTimeNanoseconds: clock.nanosecondReader(),
            applyImmediateDemand: { demand in
                recorder.recordImmediateDemand(demand)
                return true
            },
            applyConfiguration: { configuration in
                recorder.recordConfiguration(configuration)
                return true
            }
        )

        try await driver.setDemand(makeDriverDemand(shareTokenCount: 1))
        #expect(
            await waitUntil {
                recorder.configurations == [.init(profile: .shareOnly, frameRateTier: .fps60)]
            }
        )

        try #require(await waitUntil { !(await driver.hasConfigurationWork) })
        clock.advance(by: .nanoseconds(1))
        try await driver.setDemand(
            makeDriverDemand(attachedPreviewSinkCount: 1, shareTokenCount: 1)
        )
        try #require(await waitUntil { clock.pendingSleepCount == 1 })
        #expect(await driver.hasConfigurationWork)
        clock.advance(by: .nanoseconds(1))
        try await driver.setDemand(makeDriverDemand(shareTokenCount: 1))
        try #require(await waitUntil { clock.pendingSleepCount == 0 })
        clock.advance(by: .milliseconds(100))
        #expect(!(await driver.hasConfigurationWork))
        #expect(recorder.configurations == [.init(profile: .shareOnly, frameRateTier: .fps60)])
    }

    @Test func failedConfigurationApplyReportsFailureAndAllowsRetry() async throws {
        let recorder = DemandDriverRecorder()
        let shouldFailNext = Mutex(true)
        struct TestFailure: Error {}

        let driver = DisplayCaptureDemandDriver(
            initialConfiguration: .init(profile: .previewOnly, frameRateTier: .fps60),
            initialDemand: makeDriverDemand(attachedPreviewSinkCount: 1),
            minimumDwellNanoseconds: 0,
            applyImmediateDemand: { demand in
                recorder.recordImmediateDemand(demand)
                return demand.showsCursor
            },
            applyConfiguration: { configuration in
                let shouldFail = shouldFailNext.withLock { state -> Bool in
                    let current = state
                    state = false
                    return current
                }
                if shouldFail {
                    throw TestFailure()
                }
                recorder.recordConfiguration(configuration)
                return true
            },
            onConfigurationApplied: { configuration in
                recorder.recordAppliedConfiguration(configuration)
            },
            onConfigurationFailure: { _ in
                recorder.recordFailure()
            }
        )

        try await driver.setDemand(makeDriverDemand(shareTokenCount: 1))
        #expect(await waitUntil { recorder.failureCount == 1 })
        #expect(recorder.configurations.isEmpty)

        try await driver.setDemand(makeDriverDemand(shareTokenCount: 1))
        #expect(
            await waitUntil {
                recorder.configurations == [.init(profile: .shareOnly, frameRateTier: .fps60)] &&
                    recorder.appliedConfigurations == [.init(profile: .shareOnly, frameRateTier: .fps60)]
            }
        )
    }

    @Test func cursorDemandAppliesImmediatelyWithoutWaitingForProfileDwell() async throws {
        let clock = ManualTestClock()
        let recorder = DemandDriverRecorder()
        let driver = DisplayCaptureDemandDriver(
            initialConfiguration: .init(profile: .shareOnly, frameRateTier: .fps60),
            initialDemand: makeDriverDemand(shareTokenCount: 1),
            minimumDwellNanoseconds: 50_000_000,
            clock: clock,
            currentTimeNanoseconds: clock.nanosecondReader(),
            applyImmediateDemand: { demand in
                recorder.recordImmediateDemand(demand)
                return true
            },
            applyConfiguration: { configuration in
                recorder.recordConfiguration(configuration)
                return true
            }
        )

        let demand = makeDriverDemand(
            shareTokenCount: 1,
            shareCursorOverrideCount: 1
        )
        try await driver.setDemand(demand)

        #expect(recorder.immediateDemands.last == demand)
        #expect(!(await driver.hasConfigurationWork))
        #expect(recorder.configurations.isEmpty)
    }
}
