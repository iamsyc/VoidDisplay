@testable import VoidDisplayCapture
@testable import VoidDisplayFoundation
import CoreGraphics
import CoreMedia
import ScreenCaptureKit
import Synchronization
import Testing

private final class FakeCaptureSession: DisplayCaptureSessioning, @unchecked Sendable {
    private let onSetDemand: @Sendable (DisplayCaptureDemandSnapshot) async throws -> Void

    nonisolated init(onSetDemand: @escaping @Sendable (DisplayCaptureDemandSnapshot) async throws -> Void = { _ in }) {
        self.onSetDemand = onSetDemand
    }

    private let terminationHandler = Mutex<(@Sendable () -> Void)?>(nil)
    nonisolated func setTerminationHandler(_ handler: @escaping @Sendable () -> Void) {
        terminationHandler.withLock { $0 = handler }
    }
    func terminate() { terminationHandler.withLock { $0 }?() }

    private struct Counters {
        var stopSharingCalls = 0
        var stopCalls = 0
        var setDemandCalls: [DisplayCaptureDemandSnapshot] = []
    }

    private let counters = Mutex(Counters())
    private let stopped = AsyncStream<Void>.makeStream()
    nonisolated let testShareFrameConsumer = TestDisplayShareFrameConsumer()
    nonisolated var shareFrameConsumer: any DisplayShareFrameConsumer { testShareFrameConsumer }

    nonisolated func attachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func detachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func stopSharing() {
        counters.withLock { $0.stopSharingCalls += 1 }
    }

    nonisolated func setDemand(_ demand: DisplayCaptureDemandSnapshot) async throws {
        shareFrameConsumer.updatePerformanceMode(demand.performanceMode)
        counters.withLock { $0.setDemandCalls.append(demand) }
        try await onSetDemand(demand)
    }

    nonisolated func stop() async {
        counters.withLock { $0.stopCalls += 1 }
        stopped.continuation.finish()
    }

    nonisolated func waitUntilStopped() async {
        var completion = stopped.stream.makeAsyncIterator()
        _ = await completion.next()
    }

    var stopSharingCalls: Int {
        counters.withLock { $0.stopSharingCalls }
    }

    var stopCalls: Int {
        counters.withLock { $0.stopCalls }
    }

    var setDemandCalls: [DisplayCaptureDemandSnapshot] {
        counters.withLock { $0.setDemandCalls }
    }
}

private struct CaptureStartFailure: Error {}

private final class RegistryPreviewSink: DisplayPreviewSink, @unchecked Sendable {
    nonisolated func submitFrame(_: CMSampleBuffer) {}
}

private actor SharingStateGate {
    private var isOpen = false
    private var enteredFalse = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitForFalseEntry() async {
        guard !enteredFalse else { return }
        await withCheckedContinuation { continuation in
            enteredWaiters.append(continuation)
        }
    }

    func waitUntilOpen() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            openWaiters.append(continuation)
        }
    }

    func markFalseEntered() {
        guard !enteredFalse else { return }
        enteredFalse = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private final class BlockingSetSharingActiveSession: DisplayCaptureSessioning, @unchecked Sendable {
    nonisolated func setTerminationHandler(_: @escaping @Sendable () -> Void) {}
    private struct Counters {
        var stopSharingCalls = 0
        var stopCalls = 0
        var setDemandCalls: [DisplayCaptureDemandSnapshot] = []
        var hasObservedActiveShareDemand = false
    }

    nonisolated let shareFrameConsumer: any DisplayShareFrameConsumer = TestDisplayShareFrameConsumer()
    private let counters = Mutex(Counters())
    private let gate: SharingStateGate

    init(gate: SharingStateGate) {
        self.gate = gate
    }

    nonisolated func attachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func detachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func stopSharing() {
        counters.withLock { $0.stopSharingCalls += 1 }
    }

    nonisolated func setDemand(_ demand: DisplayCaptureDemandSnapshot) async throws {
        let shouldBlock = counters.withLock { counters -> Bool in
            counters.setDemandCalls.append(demand)
            if demand.shareTokenCount > 0 {
                counters.hasObservedActiveShareDemand = true
                return false
            }
            return counters.hasObservedActiveShareDemand
        }
        guard shouldBlock else { return }
        await gate.markFalseEntered()
        await gate.waitUntilOpen()
    }

    nonisolated func stop() async {
        counters.withLock { $0.stopCalls += 1 }
    }

    var stopSharingCalls: Int {
        counters.withLock { $0.stopSharingCalls }
    }

    var stopCalls: Int {
        counters.withLock { $0.stopCalls }
    }

    var setDemandCalls: [DisplayCaptureDemandSnapshot] {
        counters.withLock { $0.setDemandCalls }
    }
}

private final class BlockingStopCaptureSession: DisplayCaptureSessioning, @unchecked Sendable {
    nonisolated func setTerminationHandler(_: @escaping @Sendable () -> Void) {}
    nonisolated let shareFrameConsumer: any DisplayShareFrameConsumer = TestDisplayShareFrameConsumer()
    private let gate: SharingStateGate
    private let stopCallCountValue = Mutex(0)

    init(gate: SharingStateGate) {
        self.gate = gate
    }

    nonisolated func attachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func detachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func stopSharing() {}

    nonisolated func setDemand(_ _: DisplayCaptureDemandSnapshot) async throws {}

    nonisolated func stop() async {
        stopCallCountValue.withLock { $0 += 1 }
        await gate.markFalseEntered()
        await gate.waitUntilOpen()
    }

    var stopCallCount: Int {
        stopCallCountValue.withLock { $0 }
    }
}

struct DisplayCaptureRegistryTests {
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func acquisitionCannotBindInvalidatedTokenToReplacement(sharing: Bool) async throws {
        let display = SendableDisplay(SharedMockSCDisplay.make(displayID: 4045, width: 1920, height: 1080))
        let gate = SharingStateGate()
        let oldSession = FakeCaptureSession { _ in
            await gate.markFalseEntered()
            await gate.waitUntilOpen()
        }
        let replacement = FakeCaptureSession()
        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, _, _, _ in replacement })
        await registry.installSessionForTesting(displayID: display.displayID, resolutionText: "", session: oldSession)

        let oldAcquire = Task {
            if sharing {
                _ = try await registry.acquireShare(display: display)
            } else {
                _ = try await registry.acquirePreview(display: display)
            }
        }
        await gate.waitForFalseEntry()
        oldSession.terminate()
        await oldSession.waitUntilStopped()
        let newPreview = try await registry.acquirePreview(display: display)
        await gate.open()
        await #expect(throws: Error.self) { try await oldAcquire.value }
        #expect(await registry.sessionState(for: display.displayID) == .active)
        newPreview.cancel()
        await replacement.waitUntilStopped()
    }

    // A delayed capture failure must not consume the timeout for registry cleanup.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [Duration.zero, .milliseconds(1_250)])
    func demandFailureInvalidatesPreviewAndSharing(sharing: Bool, startupDelay: Duration) async throws {
        let displayID = CGDirectDisplayID(4043)
        let session = FakeCaptureSession { demand in
            if !demand.isEmpty {
                try await Task.sleep(for: startupDelay)
                throw CaptureStartFailure()
            }
        }
        let registry = DisplayCaptureRegistry()
        let notifications = Mutex<[CGDirectDisplayID]>([])
        registry.setSessionTerminationHandler { id in notifications.withLock { $0.append(id) } }
        await registry.installSessionForTesting(displayID: displayID, resolutionText: "1920 × 1080", session: session)

        if sharing {
            let token = try await registry.acquireShareTokenForTesting(displayID: displayID)
            session.testShareFrameConsumer.setHasDemand(true)
            await session.waitUntilStopped()
            #expect(await waitUntil { await registry.sessionState(for: displayID) == .stopped })
            await registry.release(token)
        } else {
            let display = SendableDisplay(SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080))
            let preview = try await registry.acquirePreview(display: display)
            let sink = RegistryPreviewSink()
            preview.attachPreviewSink(sink)
            await session.waitUntilStopped()
            #expect(await waitUntil { await registry.sessionState(for: displayID) == .stopped })
            preview.cancel()
        }
        #expect(session.setDemandCalls.contains { !$0.isEmpty })
        #expect(session.stopCalls == 1)
        #expect(notifications.withLock { $0 } == [displayID])
    }

    @Test func demandCancellationKeepsSessionAvailable() async throws {
        let displayID = CGDirectDisplayID(4044)
        let session = FakeCaptureSession { demand in
            if !demand.isEmpty { throw CancellationError() }
        }
        let registry = DisplayCaptureRegistry()
        let notifications = Mutex(0)
        registry.setSessionTerminationHandler { _ in notifications.withLock { $0 += 1 } }
        await registry.installSessionForTesting(displayID: displayID, resolutionText: "1920 × 1080", session: session)
        let token = try await registry.acquireShareTokenForTesting(displayID: displayID)
        session.testShareFrameConsumer.setHasDemand(true)
        #expect(await waitUntil { session.setDemandCalls.contains { !$0.isEmpty } })
        #expect(await staysTrue(timeoutNanoseconds: 50_000_000) {
            await registry.sessionState(for: displayID) == .active
                && notifications.withLock { $0 } == 0
        })
        #expect(session.stopCalls == 0)
        await registry.release(token)
        #expect(await waitUntil { await registry.sessionState(for: displayID) == .stopped })
    }

    @Test(arguments: [false, true])
    func shutdownWaitsForActiveAndDrainingSessions(alreadyDraining: Bool) async throws {
        let displayID = CGDirectDisplayID(4040)
        let display = SendableDisplay(SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080))
        let gate = SharingStateGate()
        let session = BlockingStopCaptureSession(gate: gate)
        let factoryCalls = Mutex(0)
        let shutdownFinished = Mutex(false)
        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, _, _, _ in
            factoryCalls.withLock { $0 += 1 }
            return FakeCaptureSession()
        })
        await registry.installSessionForTesting(displayID: displayID, resolutionText: "1920 × 1080", session: session)
        let token = try await registry.acquirePreviewTokenForTesting(displayID: displayID)
        if alreadyDraining { await registry.release(token) }

        let shutdownTask = Task {
            await registry.shutdown()
            shutdownFinished.withLock { $0 = true }
        }
        await gate.waitForFalseEntry()
        let repeatedShutdown = Task { await registry.shutdown() }
        let lateAcquire = Task { try await registry.acquirePreview(display: display) }
        #expect(await staysTrue(timeoutNanoseconds: 50_000_000) {
            !shutdownFinished.withLock { $0 }
        })
        #expect(await registry.sessionState(for: displayID) == .draining)
        await registry.release(token)

        await gate.open()
        await shutdownTask.value
        await repeatedShutdown.value
        await #expect(throws: Error.self) { try await lateAcquire.value }
        #expect(await registry.sessionState(for: displayID) == .stopped)
        #expect(session.stopCallCount == 1)
        #expect(factoryCalls.withLock { $0 } == 0)
    }

    @Test func shutdownStopsSessionCreatedByNonCooperativeFactory() async {
        let displayID = CGDirectDisplayID(4042)
        let display = SendableDisplay(SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080))
        let gate = SharingStateGate()
        let session = FakeCaptureSession()
        let shutdownFinished = Mutex(false)
        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, _, _, _ in
            await gate.markFalseEntered()
            await gate.waitUntilOpen()
            return session
        })
        let acquireTask = Task { try await registry.acquirePreview(display: display) }
        await gate.waitForFalseEntry()
        let shutdownTask = Task {
            await registry.shutdown()
            shutdownFinished.withLock { $0 = true }
        }
        #expect(await staysTrue(timeoutNanoseconds: 50_000_000) {
            !shutdownFinished.withLock { $0 }
        })
        await #expect(throws: Error.self) { try await registry.acquireShare(display: display) }

        await gate.open()
        await shutdownTask.value
        await #expect(throws: Error.self) { try await acquireTask.value }
        #expect(session.stopCalls == 1)
        #expect(session.setDemandCalls.isEmpty)
        #expect(await registry.sessionState(for: displayID) == .stopped)
    }

    @Test(.timeLimit(.minutes(1))) func terminatedSessionReleasesOldTokensAndCannotInvalidateReplacement() async throws {
        let displayID = CGDirectDisplayID(4041)
        let display = SendableDisplay(SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080))
        let stoppedSession = FakeCaptureSession()
        let replacementSession = FakeCaptureSession()
        let notifications = Mutex<[CGDirectDisplayID]>([])
        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, _, _, _ in replacementSession })
        registry.setSessionTerminationHandler { id in
            #expect(stoppedSession.stopCalls == 0, "Consumers must be invalidated before replacement is allowed.")
            notifications.withLock { $0.append(id) }
        }
        await registry.installSessionForTesting(displayID: displayID, resolutionText: "1920 × 1080", session: stoppedSession)
        let preview = try await registry.acquirePreviewTokenForTesting(displayID: displayID)
        let share = try await registry.acquireShareTokenForTesting(displayID: displayID)
        #expect(await registry.sessionState(for: displayID) == .active)

        stoppedSession.terminate()
        await stoppedSession.waitUntilStopped()
        let drained = await waitUntil { await registry.sessionState(for: displayID) == .stopped }
        try #require(drained)
        #expect(stoppedSession.stopCalls == 1)
        #expect(notifications.withLock { $0 } == [displayID])

        let replacement = try await registry.acquirePreview(display: display)
        await registry.release(preview)
        await registry.release(share)
        stoppedSession.terminate()
        #expect(await staysTrue(timeoutNanoseconds: 50_000_000) {
            await registry.sessionState(for: displayID) == .active
                && notifications.withLock { $0.count } == 1
        })
        #expect(replacementSession.stopCalls == 0)
        replacement.cancel()
        await replacementSession.waitUntilStopped()
        #expect(await waitUntil { await registry.sessionState(for: displayID) == .stopped })
        #expect(replacementSession.stopCalls == 1, "Old tokens must not keep the replacement alive.")
    }

    @Test func releasingShareKeepsPreviewSessionAliveUntilLastToken() async throws {
        let registry = DisplayCaptureRegistry()
        let fakeSession = FakeCaptureSession()
        let displayID = CGDirectDisplayID(4040)
        await registry.installSessionForTesting(
            displayID: displayID,
            resolutionText: "3840 × 2160",
            session: fakeSession
        )

        let previewToken = try await registry.acquirePreviewTokenForTesting(displayID: displayID)
        let shareToken = try await registry.acquireShareTokenForTesting(displayID: displayID)

        await registry.release(shareToken)
        #expect(fakeSession.stopSharingCalls == 1)
        #expect(fakeSession.setDemandCalls.last?.shareTokenCount == 0)
        #expect(fakeSession.stopCalls == 0)
        #expect(await registry.sessionState(for: displayID) == .active)

        await registry.release(previewToken)
        let previewReleaseSettled = await waitUntil {
            let state = await registry.sessionState(for: displayID)
            return fakeSession.stopCalls == 1 && state == .stopped
        }
        #expect(previewReleaseSettled)
    }

    @Test func concurrentAcquirePreviewDoesNotLoseTokenOwnership() async throws {
        let displayID = CGDirectDisplayID(6060)
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let sendableDisplay = SendableDisplay(display)
        let gate = CaptureSessionFactoryGate()
        let fakeSession = FakeCaptureSession()
        let factoryCallCount = Mutex(0)

        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, _, _, _ in
            factoryCallCount.withLock { $0 += 1 }
            await gate.waitUntilOpen()
            return fakeSession
        })

        async let firstAcquire = registry.acquirePreview(display: sendableDisplay)
        async let secondAcquire = registry.acquirePreview(display: sendableDisplay)

        await gate.open()

        let firstSubscription = try await firstAcquire
        let secondSubscription = try await secondAcquire

        #expect(factoryCallCount.withLock { $0 } == 1)
        #expect(await registry.sessionState(for: displayID) == .active)

        firstSubscription.cancel()
        let firstReleaseSettled = await waitUntil {
            let state = await registry.sessionState(for: displayID)
            return fakeSession.stopCalls == 0 && state == .active
        }
        #expect(firstReleaseSettled)

        secondSubscription.cancel()
        let secondReleaseSettled = await waitUntil {
            let state = await registry.sessionState(for: displayID)
            return fakeSession.stopCalls == 1 && state == .stopped
        }
        #expect(secondReleaseSettled)
    }

    @Test func concurrentPreviewAndShareCreationUsesMixedInitialProfile() async throws {
        let displayID = CGDirectDisplayID(9090)
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let sendableDisplay = SendableDisplay(display)
        let fakeSession = FakeCaptureSession()
        let factoryGate = CaptureSessionFactoryGate()
        let initialProfiles = Mutex<[DisplayCaptureProfile]>([])
        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, initialProfile, _, _ in
            initialProfiles.withLock { $0.append(initialProfile) }
            await factoryGate.waitUntilOpen()
            return fakeSession
        })

        async let previewSubscription = registry.acquirePreview(display: sendableDisplay)
        async let shareSubscription = registry.acquireShare(display: sendableDisplay)

        await factoryGate.open()

        let preview = try await previewSubscription
        let share = try await shareSubscription

        #expect(initialProfiles.withLock { $0.first } == .mixed)

        preview.cancel()
        share.cancel()
        let drained = await waitUntil {
            await registry.sessionState(for: displayID) == .stopped
        }
        #expect(drained)
    }

    @Test func releaseWhileSetSharingActiveSuspendsDoesNotOverwriteConcurrentAcquire() async throws {
        let displayID = CGDirectDisplayID(10010)
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let sendableDisplay = SendableDisplay(display)
        let gate = SharingStateGate()
        let session = BlockingSetSharingActiveSession(gate: gate)
        let registry = DisplayCaptureRegistry()

        await registry.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1920 × 1080",
            session: session
        )

        let previewToken = try await registry.acquirePreviewTokenForTesting(displayID: displayID)
        let firstToken = try await registry.acquireShareToken(display: sendableDisplay)
        (session.shareFrameConsumer as? TestDisplayShareFrameConsumer)?.setHasDemand(true)
        let activeDemandApplied = await waitUntil {
            session.setDemandCalls.last?.shareTokenCount == 1
        }
        #expect(activeDemandApplied)
        let releaseTask = Task {
            await registry.release(firstToken)
        }

        await gate.waitForFalseEntry()

        let secondToken = try await registry.acquireShareToken(display: sendableDisplay)
        #expect(await registry.sessionState(for: displayID) == .active)

        await gate.open()
        await releaseTask.value

        #expect(await registry.sessionState(for: displayID) == .active)
        #expect(session.stopCalls == 0)
        #expect(session.stopSharingCalls == 1)
        #expect(session.setDemandCalls.last?.shareTokenCount == 1)

        await registry.release(secondToken)
        #expect(await registry.sessionState(for: displayID) == .active)

        await registry.release(previewToken)
        let drained = await waitUntil {
            await registry.sessionState(for: displayID) == .stopped
        }
        #expect(drained)
        #expect(session.stopCalls == 1)
    }

    @Test func acquireDuringLastTokenDrainWaitsForReplacementSession() async throws {
        let displayID = CGDirectDisplayID(10011)
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let sendableDisplay = SendableDisplay(display)
        let stopGate = SharingStateGate()
        let drainingSession = BlockingStopCaptureSession(gate: stopGate)
        let replacementSession = FakeCaptureSession()
        let factoryCallCount = Mutex(0)
        let registry = DisplayCaptureRegistry(captureSessionFactory: { _, _, _, _ in
            factoryCallCount.withLock { $0 += 1 }
            return replacementSession
        })

        await registry.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1920 × 1080",
            session: drainingSession
        )
        let originalToken = try await registry.acquirePreviewTokenForTesting(displayID: displayID)

        await registry.release(originalToken)
        await stopGate.waitForFalseEntry()
        #expect(await registry.sessionState(for: displayID) == .draining)

        let replacementAcquire = Task {
            try await registry.acquirePreview(display: sendableDisplay)
        }
        #expect(
            await staysTrue(timeoutNanoseconds: 50_000_000) {
                factoryCallCount.withLock { $0 } == 0
            }
        )

        await stopGate.open()
        let replacementSubscription = try await replacementAcquire.value

        #expect(drainingSession.stopCallCount == 1)
        #expect(factoryCallCount.withLock { $0 } == 1)
        #expect(await registry.sessionState(for: displayID) == .active)

        replacementSubscription.cancel()
        let drained = await waitUntil {
            await registry.sessionState(for: displayID) == .stopped
        }
        #expect(drained)
        #expect(replacementSession.stopCalls == 1)
    }

    @Test func updatingPerformanceModePropagatesToExistingSessionsAndNewSessions() async throws {
        let displayID = CGDirectDisplayID(11011)
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let sendableDisplay = SendableDisplay(display)
        let installedSession = FakeCaptureSession()
        let createdSession = FakeCaptureSession()
        let createdModes = Mutex<[CapturePerformanceMode]>([])
        let registry = DisplayCaptureRegistry(
            performanceMode: .automatic,
            captureSessionFactory: { _, _, mode, _ in
                createdModes.withLock { $0.append(mode) }
                return createdSession
            }
        )

        await registry.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1920 × 1080",
            session: installedSession
        )

        await registry.updatePerformanceMode(.powerEfficient)
        #expect(installedSession.setDemandCalls.last?.performanceMode == .powerEfficient)
        #expect(installedSession.testShareFrameConsumer.recordedPerformanceModes.last == .powerEfficient)

        let subscription = try await registry.acquireShare(display: sendableDisplay)

        #expect(createdModes.withLock { $0.first } == nil)
        #expect(installedSession.setDemandCalls.last?.shareTokenCount == 0)

        installedSession.testShareFrameConsumer.setHasDemand(true)
        let viewerDemandApplied = await waitUntil {
            installedSession.setDemandCalls.last?.shareTokenCount == 1
        }
        #expect(viewerDemandApplied)

        installedSession.testShareFrameConsumer.setHasDemand(false)
        let idleDemandApplied = await waitUntil {
            installedSession.setDemandCalls.last?.shareTokenCount == 0
        }
        #expect(idleDemandApplied)
        #expect(await registry.sessionState(for: displayID) == .active)

        subscription.cancel()

        let newDisplayID = CGDirectDisplayID(11012)
        let newDisplay = SharedMockSCDisplay.make(displayID: newDisplayID, width: 1280, height: 720)
        let newSubscription = try await registry.acquireShare(display: SendableDisplay(newDisplay))
        #expect(createdModes.withLock { $0.first } == .powerEfficient)
        newSubscription.cancel()
    }

    @Test func staleShareDemandCallbackCannotMutateReplacementSession() async throws {
        let displayID = CGDirectDisplayID(11013)
        let replacementSession = FakeCaptureSession()
        let staleSession = FakeCaptureSession()
        let registry = DisplayCaptureRegistry()

        await registry.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1920 × 1080",
            session: replacementSession
        )
        _ = try await registry.acquireShareTokenForTesting(displayID: displayID)
        replacementSession.testShareFrameConsumer.setHasDemand(true)
        #expect(await waitUntil {
            replacementSession.setDemandCalls.last?.shareTokenCount == 1
        })
        let appliedDemandCount = replacementSession.setDemandCalls.count
        #expect(replacementSession.setDemandCalls.last?.shareTokenCount == 1)

        await registry.recordShareFrameDemandForTesting(
            false,
            for: displayID,
            consumer: staleSession.testShareFrameConsumer
        )

        #expect(replacementSession.setDemandCalls.count == appliedDemandCount)
        #expect(replacementSession.setDemandCalls.last?.shareTokenCount == 1)
    }

    @Test func staleTrueShareDemandEventCannotOverrideCurrentFalseState() async throws {
        let displayID = CGDirectDisplayID(11014)
        let session = FakeCaptureSession()
        let registry = DisplayCaptureRegistry()

        await registry.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1920 × 1080",
            session: session
        )
        _ = try await registry.acquireShareTokenForTesting(displayID: displayID)
        session.testShareFrameConsumer.setHasDemand(true)
        #expect(await waitUntil {
            session.setDemandCalls.last?.shareTokenCount == 1
        })
        session.testShareFrameConsumer.setHasDemand(false)
        #expect(await waitUntil {
            session.setDemandCalls.last?.shareTokenCount == 0
        })
        let appliedDemandCount = session.setDemandCalls.count

        await registry.recordShareFrameDemandForTesting(
            true,
            for: displayID,
            consumer: session.testShareFrameConsumer
        )

        #expect(session.setDemandCalls.count == appliedDemandCount)
        #expect(session.setDemandCalls.last?.shareTokenCount == 0)
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await condition() {
                return true
            }
            await Task.yield()
        }
        return await condition()
    }
}

private final class SessionStoreFakeSession: DisplayCaptureSessioning, @unchecked Sendable {
    nonisolated func setTerminationHandler(_: @escaping @Sendable () -> Void) {}
    nonisolated let shareFrameConsumer: any DisplayShareFrameConsumer = TestDisplayShareFrameConsumer()
    private let stopCallCountValue = Mutex(0)

    nonisolated func attachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func detachPreviewSink(_ _: any DisplayPreviewSink) {}

    nonisolated func stopSharing() {}

    nonisolated func setDemand(_ _: DisplayCaptureDemandSnapshot) async throws {}

    nonisolated func stop() async {
        stopCallCountValue.withLock { $0 += 1 }
    }

    var stopCallCount: Int {
        stopCallCountValue.withLock { $0 }
    }
}

struct DisplayCaptureLeaseBookTests {
    @Test func initialProfileUsesPendingCreationDemand() {
        var book = DisplayCaptureLeaseBook()
        let displayID = CGDirectDisplayID(21001)

        book.recordPendingCreationDemand(for: displayID, kind: .preview, delta: 1)
        #expect(book.initialProfile(for: displayID, fallbackKind: .preview) == .previewOnly)

        book.recordPendingCreationDemand(for: displayID, kind: .share, delta: 1)
        #expect(book.initialProfile(for: displayID, fallbackKind: .preview) == .mixed)

        book.recordPendingCreationDemand(for: displayID, kind: .preview, delta: -1)
        #expect(book.initialProfile(for: displayID, fallbackKind: .preview) == .shareOnly)
    }

    @Test func demandSnapshotCombinesPreviewShareAndCursorState() {
        var book = DisplayCaptureLeaseBook()
        let displayID = CGDirectDisplayID(21002)

        let previewToken = book.registerToken(displayID: displayID, kind: .preview)
        let shareToken = book.registerToken(displayID: displayID, kind: .share)

        #expect(book.recordAttachedPreviewSinkDelta(2, for: previewToken) == displayID)
        let cursorMutation = book.setPreviewShowsCursor(true, for: previewToken)
        #expect(cursorMutation?.previousValue == false)
        #expect(book.prepareShareForSharing(shareToken) == displayID)
        let activatedShareDemand = book.setShareFrameDemand(true, for: displayID)
        #expect(activatedShareDemand)

        let snapshot = book.demandSnapshot(for: displayID, performanceMode: .smooth)

        #expect(snapshot.attachedPreviewSinkCount == 2)
        #expect(snapshot.shareTokenCount == 1)
        #expect(snapshot.previewShowsCursor)
        #expect(snapshot.shareCursorOverrideCount == 1)
        #expect(snapshot.performanceMode == .smooth)
        #expect(snapshot.showsCursor)
        #expect(snapshot.desiredProfile == .mixed)
    }

    @Test func preparedShareRollbackAndCancelClearCursorOverrideDemand() {
        var book = DisplayCaptureLeaseBook()
        let displayID = CGDirectDisplayID(21003)
        let shareToken = book.registerToken(displayID: displayID, kind: .share)

        #expect(book.prepareShareForSharing(shareToken) == displayID)
        #expect(
            book.demandSnapshot(for: displayID, performanceMode: .automatic).shareCursorOverrideCount == 1
        )
        #expect(book.demandSnapshot(for: displayID, performanceMode: .automatic).isEmpty)

        book.revertPreparedShare(shareToken)
        #expect(
            book.demandSnapshot(for: displayID, performanceMode: .automatic).shareCursorOverrideCount == 0
        )

        #expect(book.prepareShareForSharing(shareToken) == displayID)
        #expect(book.releasePreparedShare(shareToken) == displayID)
        #expect(
            book.demandSnapshot(for: displayID, performanceMode: .automatic).shareCursorOverrideCount == 0
        )
    }

    @Test func shareRouteTokenDoesNotContributeCaptureDemandWithoutViewer() {
        var book = DisplayCaptureLeaseBook()
        let displayID = CGDirectDisplayID(21006)
        _ = book.registerToken(displayID: displayID, kind: .share)

        #expect(book.demandSnapshot(for: displayID, performanceMode: .automatic).shareTokenCount == 0)
        let activatedShareDemand = book.setShareFrameDemand(true, for: displayID)
        #expect(activatedShareDemand)
        #expect(book.demandSnapshot(for: displayID, performanceMode: .automatic).shareTokenCount == 1)
        let deactivatedShareDemand = book.setShareFrameDemand(false, for: displayID)
        #expect(deactivatedShareDemand)
        #expect(book.demandSnapshot(for: displayID, performanceMode: .automatic).shareTokenCount == 0)
    }

    @Test func releasingShareTokenWithPreviewRemainingStopsSharingWithoutDraining() {
        var book = DisplayCaptureLeaseBook()
        let displayID = CGDirectDisplayID(21004)
        _ = book.registerToken(displayID: displayID, kind: .preview)
        let shareToken = book.registerToken(displayID: displayID, kind: .share)

        let result = book.releaseToken(shareToken, expectedKind: .share)

        #expect(result?.displayID == displayID)
        #expect(result?.shouldStopSharing == true)
        #expect(result?.shouldApplyDemand == true)
        #expect(result?.shouldDrainSession == false)
    }

    @Test func releasingLastTokenRequestsDrain() {
        var book = DisplayCaptureLeaseBook()
        let displayID = CGDirectDisplayID(21005)
        let previewToken = book.registerToken(displayID: displayID, kind: .preview)

        let result = book.releaseToken(previewToken, expectedKind: .preview)

        #expect(result?.displayID == displayID)
        #expect(result?.shouldStopSharing == false)
        #expect(result?.shouldApplyDemand == false)
        #expect(result?.shouldDrainSession == true)
        #expect(book.hasActiveTokens(for: displayID) == false)
    }
}

struct DisplayCaptureSessionStoreTests {
    @Test func installedSessionIsImmediatelyActive() {
        var store = DisplayCaptureSessionStore()
        let displayID = CGDirectDisplayID(22001)
        let existingSession = SessionStoreFakeSession()

        store.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1920 × 1080",
            session: existingSession
        )

        #expect(
            ObjectIdentifier(store.record(for: displayID)?.session as AnyObject)
                == ObjectIdentifier(existingSession)
        )
        #expect(store.sessionState(for: displayID) == .active)
    }

    @Test func initializingStateCanBeCancelled() {
        var store = DisplayCaptureSessionStore()
        let displayID = CGDirectDisplayID(22002)

        store.markInitializing(displayID: displayID)
        #expect(store.sessionState(for: displayID) == .initializing)
        store.cancelInitializing(displayID: displayID)
        #expect(store.sessionState(for: displayID) == .stopped)
    }

    @Test func finishDrainingRemovesSessionWhenNoTokensRemain() {
        var store = DisplayCaptureSessionStore()
        let displayID = CGDirectDisplayID(22003)
        let session = SessionStoreFakeSession()

        store.installSessionForTesting(
            displayID: displayID,
            resolutionText: "1280 × 720",
            session: session
        )
        store.beginDraining(displayID: displayID) { _ in }
        store.finishDraining(displayID: displayID)

        #expect(store.record(for: displayID) == nil)
        #expect(store.sessionState(for: displayID) == .stopped)
    }
}

private actor CaptureSessionFactoryGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilOpen() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let pendingWaiters = waiters
        waiters.removeAll()
        for waiter in pendingWaiters {
            waiter.resume()
        }
    }
}
