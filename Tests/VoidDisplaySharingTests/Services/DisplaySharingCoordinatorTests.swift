@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplaySharingTestingSupport
@testable import VoidDisplayTestingSupport
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Security
import Testing
import Synchronization

private final class DisplaySharingCoordinatorDummyShare: Sendable {
    nonisolated let sessionHub = TestSignalSessionHub()

    private let retainGate: TestEventGate?
    private let releaseCounter: DisplaySharingCoordinatorCounter?

    init(
        retainGate: TestEventGate? = nil,
        releaseCounter: DisplaySharingCoordinatorCounter? = nil
    ) {
        self.retainGate = retainGate
        self.releaseCounter = releaseCounter
    }

    nonisolated func prepareForSharing() async throws {
        if let retainGate {
            // Model a provider that completes even after the consumer was invalidated.
            try await retainGate.pauseIgnoringCancellation()
        }
    }

    nonisolated func releasePreparedShare() async {
        releaseCounter?.increment()
    }
}

private final class DisplaySharingCoordinatorCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

@Suite(.serialized)
struct DisplaySharingCoordinatorTests {
    private let files = TestPersistence()

    @MainActor
    @Test func virtualDisplaysUseDenseShareIDsWithoutPhysicalOffset() throws {
        let store = DisplayShareIDStore(persistenceContext: files.context)
        let coordinator = DisplaySharingCoordinator(idStore: store)

        // Simulate a pre-existing physical mapping that previously consumed share ID 1.
        #expect(store.assignID(for: "physical:mock-main", excluding: []) == 1)

        let physicalMain: CGDirectDisplayID = 100
        let virtualA: CGDirectDisplayID = 200
        let virtualB: CGDirectDisplayID = 300

        coordinator.registerShareableDisplays([
            .init(displayID: physicalMain, isMain: true, virtualSerial: nil),
            .init(displayID: virtualA, isMain: false, virtualSerial: 1),
            .init(displayID: virtualB, isMain: false, virtualSerial: 3)
        ])

        #expect(coordinator.shareID(for: virtualA) == 1)
        #expect(coordinator.shareID(for: virtualB) == 3)

        let physicalShareID = try #require(coordinator.shareID(for: physicalMain))
        #expect(!Set([UInt32(1), UInt32(3)]).contains(physicalShareID))
    }

    @MainActor
    @Test func physicalDisplayShareIDStaysStableAcrossReorderedRegistration() throws {
        let store = DisplayShareIDStore(persistenceContext: files.context)
        let coordinator = DisplaySharingCoordinator(idStore: store)
        let firstMain: CGDirectDisplayID = 101
        let secondPhysical: CGDirectDisplayID = 102

        coordinator.registerShareableDisplays([
            .init(displayID: firstMain, isMain: true, virtualSerial: nil),
            .init(displayID: secondPhysical, isMain: false, virtualSerial: nil)
        ])
        let initialMainID = try #require(coordinator.shareID(for: firstMain))
        let initialSecondaryID = try #require(coordinator.shareID(for: secondPhysical))

        coordinator.registerShareableDisplays([
            .init(displayID: secondPhysical, isMain: false, virtualSerial: nil),
            .init(displayID: firstMain, isMain: true, virtualSerial: nil)
        ])

        #expect(coordinator.shareID(for: firstMain) == initialMainID)
        #expect(coordinator.shareID(for: secondPhysical) == initialSecondaryID)
    }

    @MainActor
    @Test func removingRegisteredDisplayStopsActiveSharingSession() async throws {
        let displayID: CGDirectDisplayID = 103
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let subscription = makeSubscription(displayID: displayID)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in .started(subscription.subscription) }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let startOutcome = try await coordinator.startSharing(display: display)
        guard case .started = startOutcome else {
            Issue.record("Expected sharing start to succeed.")
            return
        }
        coordinator.registerShareableDisplays([])

        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
        #expect(coordinator.isSharing(displayID: displayID) == false)
    }

    @MainActor
    @Test func startSharingFailsForUnregisteredDisplay() async {
        let displayID: CGDirectDisplayID = 104
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let coordinator = DisplaySharingCoordinator(idStore: DisplayShareIDStore(persistenceContext: files.context))

        do {
            let outcome = try await coordinator.startSharing(display: display)
            Issue.record("Expected displayNotRegistered error, got \(outcome).")
        } catch let error as SharingStartError {
            #expect(error == .displayNotRegistered(displayID))
        } catch {
            Issue.record("Expected SharingStartError.displayNotRegistered, got \(error)")
        }

        #expect(coordinator.isSharing(displayID: displayID) == false)
    }

    @MainActor
    @Test func startSharingInvalidatesImmediatelyWhenRegistrationChangesDuringAcquire() async throws {
        let displayID: CGDirectDisplayID = 205
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let acquireGate = TestEventGate("acquireGate")
        defer { acquireGate.cancel() }
        let subscription = makeSubscription(displayID: displayID)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in
                try await acquireGate.pauseIgnoringCancellation()
                return .started(subscription.subscription)
            }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let task = Task { @MainActor in
            try await acquireGate.observing { try await coordinator.startSharing(display: display) }
        }
        try await acquireGate.waitForEntry()

        coordinator.registerShareableDisplays([])
        guard case .invalidated = try await task.value else {
            Issue.record("Expected immediate invalidation")
            return
        }

        #expect(acquireGate.release())
        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
        #expect(coordinator.isSharing(displayID: displayID) == false)
    }

    @MainActor
    @Test func startSharingCancelsSubscriptionWhenRegistrationChangesDuringPrepare() async throws {
        let displayID: CGDirectDisplayID = 106
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let prepareGate = TestEventGate("prepareGate")
        defer { prepareGate.cancel() }
        let subscription = makeSubscription(displayID: displayID, retainGate: prepareGate)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in .started(subscription.subscription) }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let task = Task { @MainActor in
            try await prepareGate.observing { try await coordinator.startSharing(display: display) }
        }
        try await prepareGate.waitForEntry()

        coordinator.registerShareableDisplays([])
        let outcome = try await task.value
        if case .invalidated = outcome {
        } else {
            Issue.record("Expected invalidated outcome.")
        }

        #expect(prepareGate.release())
        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
        #expect(coordinator.isSharing(displayID: displayID) == false)
    }

    @MainActor
    @Test func startSharingSucceedsWhenRegistrationRefreshKeepsSameDisplay() async throws {
        let targetDisplayID: CGDirectDisplayID = 107
        let otherDisplayID: CGDirectDisplayID = 108
        let targetDisplay = SharedMockSCDisplay.make(
            displayID: targetDisplayID,
            width: 1920,
            height: 1080
        )
        let acquireGate = TestEventGate("acquireGate")
        defer { acquireGate.cancel() }
        let subscription = makeSubscription(displayID: targetDisplayID)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in
                try await acquireGate.pauseIgnoringCancellation()
                return .started(subscription.subscription)
            }
        )
        coordinator.registerShareableDisplays([
            .init(displayID: targetDisplayID, isMain: true, virtualSerial: nil),
            .init(displayID: otherDisplayID, isMain: false, virtualSerial: nil)
        ])

        let task = Task { @MainActor in
            try await acquireGate.observing { try await coordinator.startSharing(display: targetDisplay) }
        }
        try await acquireGate.waitForEntry()

        coordinator.registerShareableDisplays([
            .init(displayID: otherDisplayID, isMain: false, virtualSerial: nil),
            .init(displayID: targetDisplayID, isMain: true, virtualSerial: nil)
        ])
        #expect(acquireGate.release())

        let outcome = try await task.value
        guard case .started = outcome else {
            Issue.record("Expected sharing start to succeed after registration refresh.")
            return
        }

        #expect(coordinator.isSharing(displayID: targetDisplayID))
        #expect(subscription.cancelCounter.value == 0)

        coordinator.stopAllSharing()
        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
    }

    @MainActor
    @Test func concurrentStartSharingForSameDisplayAcquiresShareOnlyOnce() async throws {
        let displayID: CGDirectDisplayID = 111
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let acquireGate = TestEventGate("acquireGate")
        let subscription = makeSubscription(displayID: displayID)
        let startCoordinator = DisplayStreamStartCoordinator<Void>()
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            startCoordinator: startCoordinator,
            acquireShare: { _, _ in
                try await acquireGate.pauseIgnoringCancellation()
                return .started(subscription.subscription)
            }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let (firstOutcome, secondOutcome) = try await runConcurrentStarts(
            displayID: displayID, coordinator: startCoordinator, gate: acquireGate
        ) {
            try await coordinator.startSharing(display: display)
        }
        #expect(acquireGate.entryCount == 1)
        if case .started = firstOutcome {
        } else {
            Issue.record("Expected first sharing start to succeed.")
        }
        if case .started = secondOutcome {
        } else {
            Issue.record("Expected second sharing start to reuse the in-flight start.")
        }

        #expect(coordinator.isSharing(displayID: displayID))
        #expect(subscription.cancelCounter.value == 0)

        coordinator.stopAllSharing()
        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
    }

    @MainActor
    @Test func stopAllSharingInvalidatesInFlightStartDuringAcquire() async throws {
        let displayID: CGDirectDisplayID = 112
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let acquireGate = TestEventGate("acquireGate")
        defer { acquireGate.cancel() }
        let subscription = makeSubscription(displayID: displayID)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in
                try await acquireGate.pauseIgnoringCancellation()
                return .started(subscription.subscription)
            }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let task = Task { @MainActor in
            try await acquireGate.observing { try await coordinator.startSharing(display: display) }
        }
        try await acquireGate.waitForEntry()

        coordinator.stopAllSharing()

        let outcome = try await task.value
        #expect(acquireGate.release())
        if case .invalidated = outcome {
        } else {
            Issue.record("Expected in-flight sharing start to be invalidated by stopAllSharing.")
        }

        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
        #expect(coordinator.isSharing(displayID: displayID) == false)
    }

    @MainActor
    @Test func stopAllSharingPreventsStaleSessionWriteWhenPrepareResumesAfterInvalidation() async throws {
        let displayID: CGDirectDisplayID = 113
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let prepareGate = TestEventGate("prepareGate")
        defer { prepareGate.cancel() }
        let subscription = makeSubscription(displayID: displayID, retainGate: prepareGate)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in .started(subscription.subscription) }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let task = Task { @MainActor in
            try await prepareGate.observing { try await coordinator.startSharing(display: display) }
        }
        try await prepareGate.waitForEntry()

        coordinator.stopAllSharing()
        let outcome = try await task.value
        #expect(prepareGate.release())
        if case .invalidated = outcome {
        } else {
            Issue.record("Expected sharing start to stay invalidated after stopAllSharing.")
        }

        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
        #expect(coordinator.isSharing(displayID: displayID) == false)
    }

    @MainActor
    @Test func authorizeResolvesMainAliasWithActiveHubAndRejectsInactiveTargets() async throws {
        let capability = try #require(ShareAccessCapability(
            pathComponent: String(repeating: "a", count: ShareAccessCapability.pathComponentLength)
        ))
        let unresolvedCoordinator = DisplaySharingCoordinator(idStore: DisplayShareIDStore(persistenceContext: files.context))
        #expect(unresolvedCoordinator.authorize(target: .main, capability: capability) == nil)

        let activeSubscription = makeSubscription(displayID: 110)
        let activeCoordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in .started(activeSubscription.subscription) },
            accessCapabilityGenerator: { capability }
        )
        let display = SharedMockSCDisplay.make(displayID: 110, width: 1920, height: 1080)
        activeCoordinator.registerShareableDisplays([.init(displayID: 110, isMain: true, virtualSerial: nil)])
        let shareID = try #require(activeCoordinator.shareID(for: 110))
        #expect(activeCoordinator.authorize(target: .main, capability: capability) == nil)
        let outcome = try await activeCoordinator.startSharing(display: display)
        guard case .started = outcome else {
            Issue.record("Expected active sharing start to succeed.")
            return
        }

        let mainSession = try #require(activeCoordinator.authorize(target: .main, capability: capability))
        let concreteSession = try #require(activeCoordinator.authorize(target: .id(shareID), capability: capability))
        #expect(mainSession.target == .id(shareID))
        #expect(concreteSession.target == .id(shareID))
        #expect(ObjectIdentifier(mainSession.sessionHub) == ObjectIdentifier(activeSubscription.share.sessionHub))
        #expect(ObjectIdentifier(concreteSession.sessionHub) == ObjectIdentifier(activeSubscription.share.sessionHub))
        #expect(activeCoordinator.authorize(target: .id(999_999), capability: capability) == nil)

        activeCoordinator.stopAllSharing()
        #expect(await waitUntil { activeSubscription.cancelCounter.value == 1 })
        #expect(activeCoordinator.authorize(target: .id(shareID), capability: capability) == nil)
    }

    @MainActor
    @Test func registerShareableDisplaysReturnsPriorConcreteTargetWhenShareIDChanges() throws {
        let displayID: CGDirectDisplayID = 301
        let coordinator = DisplaySharingCoordinator(idStore: DisplayShareIDStore(persistenceContext: files.context))

        let initialInvalidatedTargets = coordinator.registerShareableDisplays([
            .init(displayID: displayID, isMain: true, virtualSerial: nil)
        ])
        let originalTarget = try #require(coordinator.target(for: displayID))

        let remappedTargets = coordinator.registerShareableDisplays([
            .init(displayID: displayID, isMain: true, virtualSerial: 77)
        ])

        #expect(initialInvalidatedTargets.isEmpty)
        #expect(remappedTargets == Set([originalTarget]))
        #expect(coordinator.target(for: displayID) == .id(77))
    }

    @MainActor
    @Test func shareAccessCapabilityRotatesOnRestartAndStopsAuthorizingImmediately() async throws {
        let displayID: CGDirectDisplayID = 302
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let firstSubscription = makeSubscription(displayID: displayID)
        let secondSubscription = makeSubscription(displayID: displayID)
        let firstCapability = try #require(ShareAccessCapability(
            pathComponent: String(repeating: "b", count: ShareAccessCapability.pathComponentLength)
        ))
        let secondCapability = try #require(ShareAccessCapability(
            pathComponent: String(repeating: "c", count: ShareAccessCapability.pathComponentLength)
        ))
        var acquireCount = 0
        var capabilityCount = 0
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in
                defer { acquireCount += 1 }
                return .started(acquireCount == 0 ? firstSubscription.subscription : secondSubscription.subscription)
            },
            accessCapabilityGenerator: {
                defer { capabilityCount += 1 }
                return capabilityCount == 0 ? firstCapability : secondCapability
            }
        )
        coordinator.registerShareableDisplays([
            .init(displayID: displayID, isMain: true, virtualSerial: 9)
        ])

        #expect(coordinator.sharePagePath(for: displayID) == nil)
        #expect(coordinator.authorize(target: .main, capability: firstCapability) == nil)

        guard case .started = try await coordinator.startSharing(display: display) else {
            Issue.record("Expected first sharing start to succeed.")
            return
        }
        #expect(
            coordinator.sharePagePath(for: displayID)
                == ShareTarget.id(9).displayPath(accessCapability: firstCapability)
        )
        #expect(coordinator.authorize(target: .main, capability: firstCapability) != nil)
        #expect(coordinator.authorize(target: .id(9), capability: firstCapability) != nil)
        #expect(coordinator.authorize(target: .id(9), capability: secondCapability) == nil)

        coordinator.stopSharing(displayID: displayID)
        #expect(coordinator.sharePagePath(for: displayID) == nil)
        #expect(coordinator.authorize(target: .id(9), capability: firstCapability) == nil)

        guard case .started = try await coordinator.startSharing(display: display) else {
            Issue.record("Expected restarted sharing session to succeed.")
            return
        }
        #expect(
            coordinator.sharePagePath(for: displayID)
                == ShareTarget.id(9).displayPath(accessCapability: secondCapability)
        )
        #expect(coordinator.authorize(target: .id(9), capability: firstCapability) == nil)
        #expect(coordinator.authorize(target: .id(9), capability: secondCapability) != nil)

        coordinator.stopAllSharing()
        #expect(await waitUntil {
            firstSubscription.cancelCounter.value == 1
                && secondSubscription.cancelCounter.value == 1
        })
    }

    @MainActor
    @Test func capabilityGenerationFailureCancelsPreparedSubscription() async throws {
        let displayID: CGDirectDisplayID = 303
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let subscription = makeSubscription(displayID: displayID)
        let expectedError = ShareAccessCapabilityGenerationError.entropyUnavailable(errSecNotAvailable)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in .started(subscription.subscription) },
            accessCapabilityGenerator: { throw expectedError }
        )
        coordinator.registerShareableDisplays([
            .init(displayID: displayID, isMain: true, virtualSerial: 10)
        ])

        do {
            _ = try await coordinator.startSharing(display: display)
            Issue.record("Expected capability generation failure.")
        } catch let error as ShareAccessCapabilityGenerationError {
            #expect(error == expectedError)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await waitUntil { subscription.cancelCounter.value == 1 })
        #expect(coordinator.isSharing(displayID: displayID) == false)
        #expect(coordinator.sharePagePath(for: displayID) == nil)
    }

    private func makeSubscription(
        displayID: CGDirectDisplayID,
        retainGate: TestEventGate? = nil
    ) -> (
        subscription: DisplayShareSubscription,
        share: DisplaySharingCoordinatorDummyShare,
        cancelCounter: DisplaySharingCoordinatorCounter
    ) {
        let cancelCounter = DisplaySharingCoordinatorCounter()
        let releaseCounter = DisplaySharingCoordinatorCounter()
        let share = DisplaySharingCoordinatorDummyShare(
            retainGate: retainGate,
            releaseCounter: releaseCounter
        )
        let subscription = DisplayShareSubscription(
            displayID: displayID,
            shareFrameConsumer: share.sessionHub,
            cancelClosure: { cancelCounter.increment() },
            prepareForSharingClosure: {
                try await share.prepareForSharing()
            },
            releasePreparedShareClosure: {
                await share.releasePreparedShare()
            }
        )
        return (subscription, share, cancelCounter)
    }

    @MainActor
    @Test func rotateAccessCapabilityInvalidatesOldTokenWithoutStoppingSubscription() async throws {
        let displayID: CGDirectDisplayID = 121
        let display = SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        let subscription = makeSubscription(displayID: displayID)
        let coordinator = DisplaySharingCoordinator(
            idStore: DisplayShareIDStore(persistenceContext: files.context),
            acquireShare: { _, _ in .started(subscription.subscription) }
        )
        coordinator.registerShareableDisplays([.init(displayID: displayID, isMain: true, virtualSerial: nil)])

        let outcome = try await coordinator.startSharing(display: display)
        guard case .started = outcome else {
            Issue.record("Expected sharing start to succeed.")
            return
        }

        let target = try #require(coordinator.target(for: displayID))
        let originalPath = try #require(coordinator.sharePagePath(for: displayID))
        let originalToken = try #require(ShareAccessCapability(pathComponent: String(originalPath.split(separator: "/").last ?? "")))
        #expect(coordinator.authorize(target: target, capability: originalToken) != nil)

        let rotated = try #require(try coordinator.rotateAccessCapability(for: displayID))
        #expect(rotated != originalToken)
        #expect(coordinator.authorize(target: target, capability: originalToken) == nil)
        #expect(coordinator.authorize(target: target, capability: rotated) != nil)
        #expect(subscription.cancelCounter.value == 0)

        coordinator.stopAllSharing()
    }
}
