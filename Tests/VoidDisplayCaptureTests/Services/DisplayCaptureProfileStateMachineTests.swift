@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import Synchronization
import Testing
import VoidDisplayTestingSupport

private func makeTestStreamConfigurationState(
    width: Int = 1920,
    height: Int = 1080,
    nativeRefreshRate: Double? = 60,
    profile: DisplayCaptureProfile = .mixed,
    isHDR: Bool = false,
    frameRateTier: DisplayCaptureFrameRateTier = .fps45,
    previewShowsCursor: Bool = false,
    shareCursorOverrideCount: Int = 0
) -> DisplayCaptureStreamConfigurationState {
    DisplayCaptureStreamConfigurationState(
        width: width,
        height: height,
        nativeRefreshRate: nativeRefreshRate,
        queueDepth: 2,
        capturesAudio: false,
        isHDR: isHDR,
        profile: profile,
        frameRateTier: frameRateTier,
        previewShowsCursor: previewShowsCursor,
        shareCursorOverrideCount: shareCursorOverrideCount
    )
}

private func makeDemand(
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

private actor StreamConfigurationRecorder {
    private var states: [DisplayCaptureStreamConfigurationState] = []

    func record(_ state: DisplayCaptureStreamConfigurationState) {
        states.append(state)
    }

    func snapshot() -> [DisplayCaptureStreamConfigurationState] {
        states
    }
}

private struct StreamConfigurationCoordinatorTestError: Error {}

private actor StreamConfigurationFailureController {
    private var shouldFailNext = true
    private var appliedStates: [DisplayCaptureStreamConfigurationState] = []

    func apply(_ state: DisplayCaptureStreamConfigurationState) throws {
        if shouldFailNext {
            shouldFailNext = false
            throw StreamConfigurationCoordinatorTestError()
        }
        appliedStates.append(state)
    }

    func snapshot() -> [DisplayCaptureStreamConfigurationState] {
        appliedStates
    }
}

struct DisplayCaptureProfileStateMachineTests {
    @Test(arguments: [DisplayCaptureProfile.previewOnly, .mixed, .shareOnly])
    func captureDynamicRangeFollowsTheSource(profile: DisplayCaptureProfile) {
        let hdr = makeDisplayCaptureStreamConfiguration(from: makeTestStreamConfigurationState(profile: profile, isHDR: true))
        #expect(hdr.captureDynamicRange == .hdrCanonicalDisplay)
        #expect(hdr.pixelFormat == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange)
        let sdr = makeDisplayCaptureStreamConfiguration(from: makeTestStreamConfigurationState(profile: profile))
        #expect(sdr.captureDynamicRange == .SDR)
        #expect(sdr.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    @Test func desiredProfileMatchesPreviewAndSharingDemand() {
        #expect(
            DisplayCaptureProfileStateMachine.desiredProfile(
                for: makeDemand(attachedPreviewSinkCount: 1)
            ) == .previewOnly
        )
        #expect(
            DisplayCaptureProfileStateMachine.desiredProfile(
                for: makeDemand(shareTokenCount: 1)
            ) == .shareOnly
        )
        #expect(
            DisplayCaptureProfileStateMachine.desiredProfile(
                for: makeDemand(attachedPreviewSinkCount: 2, shareTokenCount: 1)
            ) == .mixed
        )
        #expect(
            DisplayCaptureProfileStateMachine.desiredProfile(
                for: makeDemand()
            ) == nil
        )
    }

    @Test func demandSnapshotComputesDerivedState() {
        let demand = makeDemand(
            attachedPreviewSinkCount: 1,
            shareTokenCount: 1,
            previewShowsCursor: false,
            shareCursorOverrideCount: 2,
            performanceMode: .smooth
        )

        #expect(demand.desiredProfile == .mixed)
        #expect(demand.showsCursor)
        #expect(demand.isEmpty == false)
    }

    @Test func cursorPreferenceAloneDoesNotActivateCapture() {
        let demand = makeDemand(shareCursorOverrideCount: 1)

        #expect(demand.showsCursor)
        #expect(demand.desiredProfile == nil)
        #expect(demand.isEmpty)
    }

    @Test func captureProfileFrameRatesMatchCurrentDefaults() {
        for profile in [DisplayCaptureProfile.previewOnly, .shareOnly, .mixed] {
            for hz in [59.94, 60, 120] {
                let tier = DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                    for: profile, performanceMode: .automatic,
                    sourceFramesPerSecond: DisplayCaptureSession.sourceFramesPerSecond(for: hz)
                )
                let state = makeTestStreamConfigurationState(nativeRefreshRate: hz, profile: profile, frameRateTier: tier)
                #expect(tier.framesPerSecond == Int(hz.rounded()))
                #expect(makeDisplayCaptureStreamConfiguration(from: state).minimumFrameInterval == .zero)
            }
        }
    }

    @Test func lowerCaptureBudgetsAndUnknownRefreshRatesUseFixedIntervals() {
        for profile in [DisplayCaptureProfile.previewOnly, .shareOnly, .mixed] {
            let tier = DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: profile, performanceMode: .powerEfficient, sourceFramesPerSecond: 120
            )
            let state = makeTestStreamConfigurationState(nativeRefreshRate: 120, profile: profile, frameRateTier: tier)
            let expected = CMTime(value: 1, timescale: profile == .previewOnly ? 45 : 30)
            #expect(makeDisplayCaptureStreamConfiguration(from: state).minimumFrameInterval == expected)
        }
        for hz: Double? in [nil, 0, 60.1, 120] {
            let state = makeTestStreamConfigurationState(nativeRefreshRate: hz, frameRateTier: .fps60)
            #expect(makeDisplayCaptureStreamConfiguration(from: state).minimumFrameInterval == CMTime(value: 1, timescale: 60))
        }
    }

    @Test func liveStreamReturnsToNativeCadenceAfterPowerSaving() async throws {
        let context = DisplayCaptureSizeContext(
            logicalSize: .init(width: 1_920, height: 1_080),
            physicalSize: .init(width: 3_840, height: 2_160),
            sourceFramesPerSecond: 120
        )
        let recorder = StreamConfigurationRecorder()
        let coordinator = DisplayCaptureStreamConfigurationCoordinator(
            initialState: makeTestStreamConfigurationState(
                width: 3_840, height: 2_160, nativeRefreshRate: 120, profile: .previewOnly,
                frameRateTier: .init(framesPerSecond: 120)
            ),
            applier: { await recorder.record($0) }
        )
        for demand in [
            makeDemand(attachedPreviewSinkCount: 1, performanceMode: .powerEfficient),
            makeDemand(attachedPreviewSinkCount: 1, shareTokenCount: 1, performanceMode: .powerEfficient),
            makeDemand(attachedPreviewSinkCount: 1, shareTokenCount: 1, performanceMode: .smooth)
        ] {
            let configuration = try #require(DisplayCaptureConfigurationStateMachine.desiredConfiguration(
                for: demand, captureSizeContext: context
            ))
            _ = try await coordinator.applyDemandDrivenConfiguration(configuration)
        }
        let applied = await recorder.snapshot()
        #expect(applied.map(\.minimumFrameInterval) == [
            CMTime(value: 1, timescale: 45), CMTime(value: 1, timescale: 30), .zero
        ])
    }

    @Test func performanceModesMapToExpectedFrameRateTiers() {
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .previewOnly,
                performanceMode: .automatic
            ) == .fps60
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .shareOnly,
                performanceMode: .automatic
            ) == .fps60
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .mixed,
                performanceMode: .automatic
            ) == .fps60
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .mixed,
                performanceMode: .smooth
            ) == .fps60
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .mixed,
                performanceMode: .powerEfficient
            ) == .fps30
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .shareOnly,
                performanceMode: .automatic,
                sourceFramesPerSecond: 90
            ).framesPerSecond == 90
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .mixed,
                performanceMode: .smooth,
                sourceFramesPerSecond: 120
            ).framesPerSecond == 120
        )
        #expect(
            DisplayCaptureConfigurationStateMachine.defaultFrameRateTier(
                for: .mixed,
                performanceMode: .powerEfficient,
                sourceFramesPerSecond: 120
            ) == .fps30
        )
    }

    @Test func captureSizeContextAppliesSharedPixelBudgetByPerformanceMode() {
        let context = DisplayCaptureSizeContext(
            logicalSize: DisplayCaptureDimensions(width: 1_920, height: 1_080),
            physicalSize: DisplayCaptureDimensions(width: 3_840, height: 2_160)
        )

        #expect(context.captureSize(for: .previewOnly, performanceMode: .automatic) == DisplayCaptureDimensions(width: 3_840, height: 2_160))
        #expect(context.captureSize(for: .shareOnly, performanceMode: .automatic) == DisplayCaptureDimensions(width: 3_840, height: 2_160))
        #expect(context.captureSize(for: .mixed, performanceMode: .automatic) == DisplayCaptureDimensions(width: 3_840, height: 2_160))
        #expect(context.captureSize(for: .shareOnly, performanceMode: .powerEfficient) == DisplayCaptureDimensions(width: 1_920, height: 1_080))
        #expect(context.captureSize(for: .shareOnly, performanceMode: .smooth) == DisplayCaptureDimensions(width: 3_840, height: 2_160))
    }

    @Test func performanceModeUpdateRecomputesSharedCaptureSize() {
        let context = DisplayCaptureSizeContext(
            logicalSize: DisplayCaptureDimensions(width: 1_920, height: 1_080),
            physicalSize: DisplayCaptureDimensions(width: 3_840, height: 2_160)
        )
        var coordinator = DisplayCaptureConfigurationCoordinatorState(
            committedConfiguration: .init(
                profile: .mixed,
                frameRateTier: .fps60,
                captureSize: DisplayCaptureDimensions(width: 2_560, height: 1_440)
            ),
            demand: makeDemand(attachedPreviewSinkCount: 1, shareTokenCount: 1),
            captureSizeContext: context
        )

        let smoothDecision = coordinator.updateDemand(
            makeDemand(
                attachedPreviewSinkCount: 1,
                shareTokenCount: 1,
                performanceMode: .smooth
            ),
            nowNs: 1,
            minimumDwellNanoseconds: 0
        )
        switch smoothDecision {
        case .applyNow(let configuration):
            #expect(configuration.profile == .mixed)
            #expect(configuration.frameRateTier == .fps60)
            #expect(configuration.captureSize == DisplayCaptureDimensions(width: 3_840, height: 2_160))
        default:
            Issue.record("Expected smooth mode update to apply full capture size, got \(String(describing: smoothDecision))")
        }

        _ = coordinator.finishAppliedTransition(
            at: 2,
            minimumDwellNanoseconds: 0
        )

        let powerDecision = coordinator.updateDemand(
            makeDemand(
                attachedPreviewSinkCount: 1,
                shareTokenCount: 1,
                performanceMode: .powerEfficient
            ),
            nowNs: 3,
            minimumDwellNanoseconds: 0
        )
        switch powerDecision {
        case .applyNow(let configuration):
            #expect(configuration.profile == .mixed)
            #expect(configuration.frameRateTier == .fps30)
            #expect(configuration.captureSize == DisplayCaptureDimensions(width: 1_920, height: 1_080))
        default:
            Issue.record("Expected power mode update to apply budgeted capture size, got \(String(describing: powerDecision))")
        }
    }

    @Test func streamConfigurationCoordinatorUpdatesCaptureDimensionsFromDemandConfiguration() async throws {
        let recorder = StreamConfigurationRecorder()
        let coordinator = DisplayCaptureStreamConfigurationCoordinator(
            initialState: makeTestStreamConfigurationState(),
            applier: { state in
                await recorder.record(state)
            }
        )

        let changed = try await coordinator.applyDemandDrivenConfiguration(
            .init(
                profile: .mixed,
                frameRateTier: .fps60,
                captureSize: DisplayCaptureDimensions(width: 2_560, height: 1_440)
            )
        )
        let committedState = await coordinator.committedStateSnapshot()

        #expect(changed)
        #expect(committedState == makeTestStreamConfigurationState(width: 2_560, height: 1_440, frameRateTier: .fps60))
        #expect(committedState.minimumFrameInterval == .zero)
        #expect(await recorder.snapshot() == [makeTestStreamConfigurationState(width: 2_560, height: 1_440, frameRateTier: .fps60)])
    }

    @Test func streamConfigurationCoordinatorPreservesOverlappingChanges() async throws {
        let gate = TestEventGate("configuration")
        defer { gate.cancel() }
        let recorder = StreamConfigurationRecorder()
        let coordinator = DisplayCaptureStreamConfigurationCoordinator(
            initialState: makeTestStreamConfigurationState(),
            applier: { state in
                await recorder.record(state)
                if gate.entryCount == 0 { try await gate.pause() }
            }
        )

        let firstTask = Task {
            try await coordinator.applyImmediateDemand(
                makeDemand(previewShowsCursor: true)
            )
        }
        try await gate.waitForEntry()

        let secondTask = Task {
            try await coordinator.applyDemandDrivenConfiguration(
                .init(profile: .mixed, frameRateTier: .fps30)
            )
        }

        try #require(await waitUntil { await coordinator.pendingConfigurationWaiterCount == 2 })
        #expect(gate.release())

        let firstChanged = try await firstTask.value
        let secondChanged = try await secondTask.value
        let committedState = await coordinator.committedStateSnapshot()

        #expect(firstChanged)
        #expect(secondChanged)
        #expect(committedState == makeTestStreamConfigurationState(frameRateTier: .fps30, previewShowsCursor: true))
        #expect(
            await recorder.snapshot() == [
                makeTestStreamConfigurationState(previewShowsCursor: true),
                makeTestStreamConfigurationState(frameRateTier: .fps30, previewShowsCursor: true)
            ]
        )
    }

    @Test func cancellationWaitsForInFlightConfigurationUpdate() async throws {
        let gate = TestEventGate("configuration")
        defer { gate.cancel() }
        let drainFinished = Mutex(false)
        let initialState = makeTestStreamConfigurationState()
        let coordinator = DisplayCaptureStreamConfigurationCoordinator(
            initialState: initialState,
            applier: { _ in try await gate.pauseIgnoringCancellation() }
        )
        let applyTask = Task {
            try await coordinator.applyImmediateDemand(makeDemand(previewShowsCursor: true))
        }
        try await gate.waitForEntry()

        let cancelTask = Task {
            await coordinator.cancelPending()
            drainFinished.withLock { $0 = true }
        }
        await #expect(throws: CancellationError.self) { try await applyTask.value }
        #expect(!drainFinished.withLock { $0 })
        #expect(gate.release())
        await cancelTask.value
        #expect(drainFinished.withLock { $0 })
        #expect(await coordinator.committedStateSnapshot() == initialState)
    }

    @Test func cancelledCoordinatorRejectsLaterDemands() async {
        let recorder = StreamConfigurationRecorder()
        let coordinator = DisplayCaptureStreamConfigurationCoordinator(
            initialState: makeTestStreamConfigurationState(),
            applier: { state in await recorder.record(state) }
        )
        await coordinator.cancelPending()

        await #expect(throws: CancellationError.self) {
            try await coordinator.applyImmediateDemand(makeDemand(previewShowsCursor: true))
        }
        await #expect(throws: CancellationError.self) {
            try await coordinator.applyImmediateDemand(makeDemand())
        }
        #expect(await recorder.snapshot().isEmpty)
    }

    @Test func streamConfigurationCoordinatorRecoversFromFailedApplyUsingCommittedState() async throws {
        let failureController = StreamConfigurationFailureController()
        let coordinator = DisplayCaptureStreamConfigurationCoordinator(
            initialState: makeTestStreamConfigurationState(),
            applier: { state in
                try await failureController.apply(state)
            }
        )

        await #expect(throws: Error.self) {
            try await coordinator.applyImmediateDemand(
                makeDemand(previewShowsCursor: true)
            )
        }

        let retryChanged = try await coordinator.applyDemandDrivenConfiguration(
            .init(profile: .mixed, frameRateTier: .fps30)
        )
        let committedState = await coordinator.committedStateSnapshot()

        #expect(retryChanged)
        #expect(committedState == makeTestStreamConfigurationState(frameRateTier: .fps30))
        #expect(
            await failureController.snapshot() == [
                makeTestStreamConfigurationState(frameRateTier: .fps30)
            ]
        )
    }
}
