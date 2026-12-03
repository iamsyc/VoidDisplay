@testable import VoidDisplayApp
@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
@testable import VoidDisplaySharingTestingSupport
import Foundation
import CoreGraphics
import ScreenCaptureKit
import Testing

@MainActor
private final class SharingControllerAsyncGate {
    private let entry = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var waitCount = 0

    func wait() async {
        waitCount += 1
        entry.continuation.yield(())
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitForEntry() async -> Bool {
        var iterator = entry.stream.makeAsyncIterator()
        return await iterator.next() != nil
    }

    func finishEntry() {
        entry.continuation.finish()
    }

    func release() {
        isReleased = true
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

private actor SharingControllerOutcomeBox {
    private var outcome: DisplayStartOutcome<Void>?

    func store(_ outcome: DisplayStartOutcome<Void>) {
        self.outcome = outcome
    }

    func isInvalidated() -> Bool {
        if case .invalidated = outcome {
            return true
        }
        return false
    }
}

@MainActor
struct SharingControllerTests {
    @Test(arguments: [1, 2])
    func terminationDuringRecordingInvalidatesSharingStart(recordingCall: Int) async throws {
        let recording = try await makeControllerRecordingFixture()
        defer { try? FileManager.default.removeItem(at: recording.directory) }
        let service = MockSharingService()
        let display = SharedMockSCDisplay.make(displayID: 38, width: 1920, height: 1080)
        let controller = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences(),
            observability: recording.center
        )
        var observedStartCounts: [Int] = []
        recording.hook.onSnapshot = { _ in
            guard observedStartCounts.isEmpty,
                  controller.isStarting(displayID: display.displayID),
                  service.startSharingCallCount == recordingCall - 1 else { return }
            observedStartCounts.append(service.startSharingCallCount)
            controller.stopSharing(displayID: display.displayID)
        }

        let outcome = try await controller.beginSharing(display: display)

        #expect(observedStartCounts == [recordingCall - 1])
        #expect(service.startSharingCallCount == recordingCall - 1)
        #expect(service.activeSharingDisplayIDs.isEmpty)
        #expect(controller.startingDisplayIDs.isEmpty)
        guard case .invalidated = outcome else {
            Issue.record("A sharing start terminated during recording must return invalidated.")
            return
        }
    }

    @Test func startWebServiceSyncsState() async {
        let requestedPort = TestPortAllocator.randomUnprivilegedPort()
        let service = MockSharingService()
        service.startResult = .started(WebServiceBinding(requestedPort: requestedPort, boundPort: requestedPort))
        service.activeStreamClientCount = 2
        let displayID: CGDirectDisplayID = 8001
        service.activeSharingDisplayIDs = [displayID]
        service.hasAnyActiveSharing = true

        let sut = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences()
        )

        let started = await sut.startWebService(requestedPort: requestedPort)

        #expect(started == .started(WebServiceBinding(requestedPort: requestedPort, boundPort: requestedPort)))
        #expect(sut.isWebServiceRunning)
        #expect(sut.isSharing)
        #expect(sut.sharingClientCount == 2)
        #expect(sut.activeSharingDisplayIDs.contains(displayID))
    }

    @Test func startWebServicePersistsRequestedPortOnSuccess() async {
        let requestedPort = TestPortAllocator.randomUnprivilegedPort()
        let service = MockSharingService()
        service.startResult = .started(WebServiceBinding(requestedPort: requestedPort, boundPort: requestedPort))
        let preferences = MockSharingPortPreferences()
        let sut = SharingController(
            sharingService: service,
            portPreferences: preferences
        )

        let startResult = await sut.startWebService(requestedPort: requestedPort)

        #expect(startResult == .started(WebServiceBinding(requestedPort: requestedPort, boundPort: requestedPort)))
        #expect(preferences.savedPorts == [requestedPort])
        #expect(sut.preferredWebServicePort == requestedPort)
    }

    @Test func startWebServiceDoesNotPersistRequestedPortOnFailure() async {
        let requestedPort = TestPortAllocator.randomUnprivilegedPort()
        let preferences = MockSharingPortPreferences()
        let service = MockSharingService()
        service.startResult = .failed(.portInUse(port: requestedPort))
        let sut = SharingController(
            sharingService: service,
            portPreferences: preferences
        )

        let startResult = await sut.startWebService(requestedPort: requestedPort)

        #expect(startResult == .failed(.portInUse(port: requestedPort)))
        #expect(preferences.savedPorts.isEmpty)
        #expect(sut.preferredWebServicePort == 8081)
    }

    @Test func savePreferredWebServicePortPersistsWithoutStartingService() {
        let requestedPort = TestPortAllocator.randomUnprivilegedPort()
        let preferences = MockSharingPortPreferences()
        let sut = SharingController(
            sharingService: MockSharingService(),
            portPreferences: preferences
        )

        sut.savePreferredWebServicePort(requestedPort)

        #expect(preferences.savedPorts == [requestedPort])
        #expect(sut.preferredWebServicePort == requestedPort)
    }

    @Test func stopSharingAndStopAllSharingSyncState() {
        let service = MockSharingService()
        let first: CGDirectDisplayID = 11
        let second: CGDirectDisplayID = 12
        service.isWebServiceRunning = true
        service.activeSharingDisplayIDs = [first, second]
        service.hasAnyActiveSharing = true

        let sut = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences()
        )

        sut.stopSharing(displayID: first)
        #expect(!sut.activeSharingDisplayIDs.contains(first))

        sut.stopAllSharing()
        #expect(sut.activeSharingDisplayIDs.isEmpty)
        #expect(!sut.isSharing)
        #expect(service.stopSharingCallCount == 1)
        #expect(service.stopAllSharingCallCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func beginSharingPublishesStartingDisplayIDWhileRequestIsInFlight() async throws {
        let service = MockSharingService()
        let gate = SharingControllerAsyncGate()
        defer { gate.release() }
        let display = SharedMockSCDisplay.make(displayID: 31, width: 1920, height: 1080)
        service.startSharingHandler = { display in
            await gate.wait()
            return .started(())
        }
        let sut = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences()
        )

        let task = Task { @MainActor in
            defer { gate.finishEntry() }
            return try await sut.beginSharing(display: display)
        }

        try #require(await gate.waitForEntry())
        #expect(sut.startingDisplayIDs == [display.displayID])
        #expect(sut.isStarting(displayID: display.displayID))

        gate.release()
        let outcome = try await task.value

        guard case .started = outcome else {
            Issue.record("Expected sharing start to succeed.")
            return
        }
        #expect(sut.startingDisplayIDs.isEmpty)
        #expect(sut.isStarting(displayID: display.displayID) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func duplicateBeginSharingCallsShareSameUnderlyingStartOutcome() async throws {
        let gate = SharingControllerAsyncGate()
        defer { gate.release() }
        let displayID: CGDirectDisplayID = 35
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let subscription = DisplayShareSubscription(
            displayID: displayID,
            shareFrameConsumer: TestSignalSessionHub(),
            cancelClosure: {}
        )
        let startCoordinator = DisplayStreamStartCoordinator<Void>()
        let sut = makeRealSharingController(
            startCoordinator: startCoordinator,
            acquireShare: { _, _ in
                await gate.wait()
                return .started(subscription)
            }
        )
        sut.registerShareableDisplays([display], virtualSerialResolver: { _ -> UInt32? in nil })

        let firstTask = Task { @MainActor in
            defer { gate.finishEntry() }
            return try await sut.beginSharing(display: display)
        }
        try #require(await gate.waitForEntry())

        let secondTask = Task { @MainActor in
            try await sut.beginSharing(display: display)
        }

        try #require(await waitUntil {
            startCoordinator.waiterCountForTesting(displayID: displayID) == 2
        })
        #expect(sut.startingDisplayIDs == [displayID])

        gate.release()

        let firstOutcome = try await firstTask.value
        let secondOutcome = try await secondTask.value
        #expect(gate.waitCount == 1)
        if case .started = firstOutcome {
        } else {
            Issue.record("Expected first sharing start to succeed.")
        }
        if case .started = secondOutcome {
        } else {
            Issue.record("Expected second sharing start to reuse the in-flight start.")
        }

        #expect(sut.startingDisplayIDs.isEmpty)
        #expect(sut.isSharing(displayID: displayID))
    }

    @Test func beginSharingClearsStartingDisplayIDAfterFailure() async {
        struct ControlledError: Error {}

        let service = MockSharingService()
        let display = SharedMockSCDisplay.make(displayID: 32, width: 1920, height: 1080)
        service.startSharingHandler = { _ in
            throw ControlledError()
        }
        let sut = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences()
        )

        do {
            let outcome = try await sut.beginSharing(display: display)
            Issue.record("Expected sharing start to fail, got \(outcome).")
        } catch {
        }

        #expect(sut.startingDisplayIDs.isEmpty)
    }

    @Test func beginSharingClearsStartingDisplayIDAfterInvalidation() async throws {
        let service = MockSharingService()
        let display = SharedMockSCDisplay.make(displayID: 33, width: 1920, height: 1080)
        service.startSharingHandler = { _ in .invalidated }
        let sut = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences()
        )

        let outcome = try await sut.beginSharing(display: display)

        if case .invalidated = outcome {
        } else {
            Issue.record("Expected invalidated outcome.")
        }
        #expect(sut.startingDisplayIDs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopWebServiceClearsStartingDisplayIDImmediatelyAndInvalidatesInFlightStart() async throws {
        let gate = SharingControllerAsyncGate()
        defer { gate.release() }
        let displayID: CGDirectDisplayID = 37
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let subscription = DisplayShareSubscription(
            displayID: displayID,
            shareFrameConsumer: TestSignalSessionHub(),
            cancelClosure: {}
        )
        let sut = makeRealSharingController(
            acquireShare: { _, _ in
                await gate.wait()
                return .started(subscription)
            }
        )
        sut.registerShareableDisplays([display], virtualSerialResolver: { _ -> UInt32? in nil })

        let task = Task { @MainActor in
            defer { gate.finishEntry() }
            return try await sut.beginSharing(display: display)
        }

        try #require(await gate.waitForEntry())
        #expect(sut.startingDisplayIDs == [displayID])

        sut.stopWebService()

        #expect(sut.startingDisplayIDs.isEmpty)
        #expect(await waitForSharingControllerTaskInvalidation(task))

        gate.release()
        let outcome = try await task.value
        if case .invalidated = outcome {
        } else {
            Issue.record("Expected sharing start to be invalidated after stopping the web service.")
        }
    }

    @Test func sharePageURLResolutionReturnsServiceNotRunningWhenStopped() {
        let service = MockSharingService()
        service.isWebServiceRunning = false
        let sut = SharingController(
            sharingService: service,
            portPreferences: MockSharingPortPreferences()
        )

        let result = sut.sharePageURLResolution(for: nil)

        #expect(result == .failure(.serviceNotRunning))
    }
}

private func waitForSharingControllerTaskInvalidation(
    _ task: Task<DisplayStartOutcome<Void>, Error>,
    timeoutNanoseconds: UInt64 = AsyncTestTimeouts.defaultAsyncAssertion,
    pollNanoseconds: UInt64 = 10_000_000
) async -> Bool {
    let box = SharingControllerOutcomeBox()
    Task {
        guard let outcome = try? await task.value else { return }
        await box.store(outcome)
    }

    let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
    while DispatchTime.now().uptimeNanoseconds < deadline {
        if await box.isInvalidated() {
            return true
        }
        try? await Task.sleep(for: .nanoseconds(pollNanoseconds))
    }
    return await box.isInvalidated()
}

@MainActor
private func makeRealSharingController(
    startCoordinator: DisplayStreamStartCoordinator<Void> = .init(),
    acquireShare: @escaping DisplaySharingCoordinator.AcquireShare
) -> SharingController {
    let storeURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        .appendingPathComponent("display-share-id-mappings.json", isDirectory: false)
    let coordinator = DisplaySharingCoordinator(
        idStore: DisplayShareIDStore(storeURL: storeURL),
        startCoordinator: startCoordinator,
        acquireShare: acquireShare
    )
    let service = SharingService(
        webServiceController: MockWebServiceController(),
        sharingCoordinator: coordinator
    )
    return SharingController(
        sharingService: service,
        portPreferences: MockSharingPortPreferences()
    )
}

@MainActor
private final class MockSharingPortPreferences: SharingPortPreferencesProtocol {
    var preferredPort: UInt16 = 8081
    var savedPorts: [UInt16] = []

    func savePreferredPort(_ port: UInt16) {
        savedPorts.append(port)
        preferredPort = port
    }
}
