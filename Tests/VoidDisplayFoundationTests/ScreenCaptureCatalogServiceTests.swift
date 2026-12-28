@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing

private actor SequencedCatalogServiceLoadGate {
    enum Outcome: Sendable {
        case success
        case failure(any Error)
    }

    private let scriptedOutcomes: [Outcome]
    private var callCount = 0
    nonisolated let calls: [TestEventGate]

    init(scriptedOutcomes: [Outcome]) {
        self.scriptedOutcomes = scriptedOutcomes
        calls = scriptedOutcomes.indices.map { TestEventGate("catalog load[\($0)]") }
    }

    func nextOutcome() async throws -> Outcome {
        let index = callCount
        callCount += 1
        guard calls.indices.contains(index) else {
            for gate in calls { gate.cancel() }
            Issue.record("Unexpected catalog load \(callCount)")
            throw CatalogServiceControlledFailure()
        }
        try await calls[index].pauseIgnoringCancellation()
        return scriptedOutcomes[index]
    }

    func currentCallCount() -> Int {
        callCount
    }
}

private struct CatalogServiceControlledFailure: Error, Sendable {}

private actor CatalogServiceAsyncCallFlag {
    private var value = false

    func markCalled() {
        value = true
    }

    func wasCalled() -> Bool {
        value
    }
}

@MainActor
private final class CatalogServiceSignatureBox {
    var value: ScreenCaptureDisplayTopologySignature

    init(_ value: ScreenCaptureDisplayTopologySignature) {
        self.value = value
    }
}

@MainActor
@Suite(.serialized)
struct ScreenCaptureCatalogServiceTests {
    @Test func defaultShareableDisplayLoaderReturnsEmptySnapshotUnderXCTestEnvironment() async throws {
        let loader = ScreenCaptureShareableDisplayLoaderFactory.makeDefault(
            environment: [
                PersistenceContext.xCTestConfigurationEnvironmentKey: "/tmp/VoidDisplayTests.xctest"
            ]
        )

        let displays = try await loader()

        #expect(displays.isEmpty)
    }

    @Test func defaultShareableDisplayLoaderUsesFixtureDisplaysUnderUITestMode() async throws {
        let loader = ScreenCaptureShareableDisplayLoaderFactory.makeDefault(
            environment: [
                UITestRuntime.modeEnvironmentKey: "1",
                UITestRuntime.scenarioEnvironmentKey: UITestScenario.baseline.rawValue
            ]
        )

        let displays = try await loader()

        #expect(!displays.isEmpty)
    }

    @Test func requestPermissionDeniedUpdatesCatalogState() {
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: false, requestResult: false),
            loadShareableDisplays: { [] },
            activeDisplayIDsProvider: { [] }
        )

        let granted = sut.requestPermission()

        #expect(granted == false)
        #expect(sut.store.hasScreenCapturePermission == false)
        #expect(sut.store.lastRequestPermission == false)
        #expect(sut.store.lastPreflightPermission == false)
    }

    @Test func catalogSnapshotExposesOnlyActiveShareableDisplays() {
        let hiddenDisplay = SharedMockSCDisplay.make(displayID: 91, width: 1920, height: 1080)
        let activeDisplay = SharedMockSCDisplay.make(displayID: 92, width: 2560, height: 1440)
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: { [] },
            activeDisplayIDsProvider: { [activeDisplay.displayID] }
        )
        sut.store.displays = [hiddenDisplay, activeDisplay]
        sut.store.lastLoadedActiveDisplayTopologySignature = sut.currentActiveDisplayTopologySignature()

        let snapshot = sut.makeCatalogStateSnapshot()

        #expect(sut.store.activeShareableDisplays?.map(\.displayID) == [activeDisplay.displayID])
        #expect(snapshot.loadedDisplays == [
            .init(displayID: activeDisplay.displayID, pixelWidth: 2560, pixelHeight: 1440)
        ])
    }

    @Test func refreshFailurePersistsErrorDetails() async {
        let expected = NSError(domain: "CatalogTests", code: 42)
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: { throw expected },
            activeDisplayIDsProvider: { [101] }
        )
        sut.store.hasScreenCapturePermission = true

        let result = await sut.submitRefresh(intent: .userForcedRefresh)

        #expect(result.result == .failed)
        #expect(sut.store.isLoadingDisplays == false)
        #expect(sut.store.loadErrorMessage != nil)
        #expect(sut.store.lastLoadError?.domain == expected.domain)
        #expect(sut.store.lastLoadError?.code == expected.code)
        #expect(sut.store.displays == nil)
    }

    @Test func cancelledRefreshCancelsLoaderSleepWithoutPublishingDisplays() async throws {
        let clock = ManualTestClock()
        var loaderCompleted = false
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                try await clock.sleep(for: .seconds(3))
                loaderCompleted = true
                return []
            },
            activeDisplayIDsProvider: { [] }
        )
        let refresh = Task { await sut.submitRefresh(intent: .userForcedRefresh) }
        defer {
            refresh.cancel()
            clock.advance(by: .seconds(3))
        }
        try #require(await waitUntil { clock.pendingSleepCount == 1 && sut.store.isLoadingDisplays })

        let cleared = sut.clearSnapshotForDeniedPermission()

        try #require(await waitUntil { sut.discardedLoadCount == 1 })
        #expect(clock.pendingSleepCount == 0)
        #expect(await refresh.value == cleared)
        #expect(!loaderCompleted)
        #expect(!sut.store.isLoadingDisplays)
        #expect(sut.store.displays == nil)
    }

    @Test func unchangedTopologyReusesSnapshotWithoutReload() async {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success])
        defer { for call in gate.calls { call.cancel() } }
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                switch try await gate.nextOutcome() {
                case .success:
                    return []
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [101] }
        )
        sut.store.hasScreenCapturePermission = true
        sut.store.displays = []
        sut.store.lastLoadedActiveDisplayTopologySignature = makeTestDisplayTopologySignature([101])

        let result = await sut.submitRefresh(intent: .permissionChanged)

        #expect(result.result == .reusedSnapshot)
        #expect(sut.store.lastRefreshResult == .reusedSnapshot)
        #expect(await gate.currentCallCount() == 0)
    }

    @Test func snapshotPublishedDuringRefreshRemainsAvailableUntilLoadCompletes() async throws {
        let store = ScreenCaptureCatalogStore()
        let display = SharedMockSCDisplay.make(displayID: 707, width: 1920, height: 1080)
        let signature = makeTestDisplayTopologySignature([707])
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success])
        defer { for call in gate.calls { call.cancel() } }
        let sut = ScreenCaptureCatalogService(
            store: store,
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                // Publish a snapshot after refresh starts, before its load completes.
                #expect(store.displays == nil)
                store.displays = [display]
                store.lastLoadedActiveDisplayTopologySignature = signature
                switch try await gate.nextOutcome() {
                case .success: return [display]
                case .failure(let error): throw error
                }
            },
            activeDisplayIDsProvider: { [707] },
            displayTopologySignatureProvider: { signature }
        )

        let refresh = Task { await sut.submitRefresh(intent: .permissionChanged) }
        try await gate.calls[0].waitForEntry()
        #expect(await waitUntil { store.isLoadingDisplays })
        #expect(store.activeShareableDisplays?.map(\.displayID) == [707])
        #expect(gate.calls[0].release())
        #expect(await refresh.value.result == .reloadedSnapshot)
        #expect(store.activeShareableDisplays?.map(\.displayID) == [707])
    }

    @Test func permissionDeniedClearsSnapshot() async {
        let callFlag = CatalogServiceAsyncCallFlag()
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: false, requestResult: false),
            loadShareableDisplays: {
                await callFlag.markCalled()
                return []
            },
            activeDisplayIDsProvider: { [202] }
        )
        sut.store.displays = []
        sut.store.hasScreenCapturePermission = true

        let result = await sut.submitRefresh(intent: .permissionChanged)

        #expect(result.result == .clearedSnapshot)
        #expect(await callFlag.wasCalled() == false)
        #expect(sut.store.lastPreflightPermission == false)
        #expect(sut.store.isLoadingDisplays == false)
        #expect(sut.store.displays == nil)
        #expect(sut.store.hasScreenCapturePermission == false)
        #expect(sut.store.lastRefreshResult == .clearedSnapshot)
    }

    @Test func supersededRefreshReturnsReplacementOutcomeWithoutOverwritingLatestSnapshot() async throws {
        let gate = SequencedCatalogServiceLoadGate(
            scriptedOutcomes: [
                .failure(CatalogServiceControlledFailure()),
                .success
            ]
        )
        defer { for call in gate.calls { call.cancel() } }
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                switch try await gate.nextOutcome() {
                case .success:
                    return []
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [303] }
        )
        sut.store.hasScreenCapturePermission = true

        let firstRefresh = Task { await sut.submitRefresh(intent: .permissionChanged) }
        try await gate.calls[0].waitForEntry()

        let secondRefresh = Task { await sut.submitRefresh(intent: .userForcedRefresh) }
        try await gate.calls[1].waitForEntry()

        #expect(gate.calls[1].release())
        #expect(await secondRefresh.value.result == .reloadedSnapshot)
        #expect(sut.store.displays?.isEmpty == true)
        #expect(sut.store.lastLoadError == nil)

        #expect(sut.discardedLoadCount == 0)
        #expect(gate.calls[0].release())
        try #require(await waitUntil { sut.discardedLoadCount == 1 })
        #expect(await firstRefresh.value.result == .reloadedSnapshot)
        #expect(sut.store.displays?.isEmpty == true)
        #expect(sut.store.lastLoadError == nil)
        #expect(sut.store.lastRefreshResult == .reloadedSnapshot)
    }

    @Test func supersededRefreshWaitsForReplacementWithoutClearingLoadingState() async throws {
        let gate = SequencedCatalogServiceLoadGate(
            scriptedOutcomes: [
                .failure(CatalogServiceControlledFailure()),
                .success
            ]
        )
        defer { for call in gate.calls { call.cancel() } }
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                switch try await gate.nextOutcome() {
                case .success:
                    return []
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [505] }
        )
        sut.store.hasScreenCapturePermission = true

        let firstRefresh = Task { await sut.submitRefresh(intent: .permissionChanged) }
        try await gate.calls[0].waitForEntry()

        let secondRefresh = Task { await sut.submitRefresh(intent: .userForcedRefresh) }
        try await gate.calls[1].waitForEntry()
        #expect(sut.store.isLoadingDisplays == true)

        #expect(sut.discardedLoadCount == 0)
        #expect(gate.calls[0].release())
        try #require(await waitUntil { sut.discardedLoadCount == 1 })

        #expect(sut.store.isLoadingDisplays == true)
        #expect(sut.store.lastLoadError == nil)
        #expect(sut.store.lastRefreshResult == nil)
        try #require(await waitUntil { sut.inFlightLoadWaiterCount == 1 })

        #expect(gate.calls[1].release())

        #expect(await secondRefresh.value.result == .reloadedSnapshot)
        #expect(await firstRefresh.value.result == .reloadedSnapshot)
        #expect(sut.store.isLoadingDisplays == false)
        #expect(sut.store.lastRefreshResult == .reloadedSnapshot)
    }

    @Test func supersededRefreshReturnsWhenReplacementSettlesEvenIfCancelledLoaderDoesNotReturn() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success, .success])
        defer { for call in gate.calls { call.cancel() } }
        let firstRefreshCompleted = CatalogServiceAsyncCallFlag()
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                switch try await gate.nextOutcome() {
                case .success:
                    return []
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [506] }
        )
        sut.store.hasScreenCapturePermission = true

        let firstRefresh = Task {
            let result = await sut.submitRefresh(intent: .permissionChanged)
            await firstRefreshCompleted.markCalled()
            return result
        }
        try await gate.calls[0].waitForEntry()

        let replacementRefresh = Task {
            await sut.submitRefresh(intent: .userForcedRefresh)
        }
        try await gate.calls[1].waitForEntry()

        #expect(gate.calls[1].release())
        #expect(await replacementRefresh.value.result == .reloadedSnapshot)
        #expect(await waitUntil {
            await firstRefreshCompleted.wasCalled()
        })

        #expect(sut.discardedLoadCount == 0)
        #expect(gate.calls[0].release())
        try #require(await waitUntil { sut.discardedLoadCount == 1 })
        #expect(await firstRefresh.value.result == .reloadedSnapshot)
    }

    @Test func matchingCachedTopologyJoinsInFlightRefreshInsteadOfReusingStaleSnapshot() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success])
        defer { for call in gate.calls { call.cancel() } }
        let staleDisplay = SharedMockSCDisplay.make(displayID: 707, width: 1280, height: 720)
        let refreshedDisplay = SharedMockSCDisplay.make(displayID: 808, width: 1920, height: 1080)
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                switch try await gate.nextOutcome() {
                case .success:
                    return [refreshedDisplay]
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [707] }
        )
        sut.store.hasScreenCapturePermission = true
        sut.store.displays = [staleDisplay]
        sut.store.lastLoadedActiveDisplayTopologySignature = makeTestDisplayTopologySignature([707])

        let firstRefresh = Task {
            await sut.submitRefresh(intent: .userForcedRefresh)
        }
        try await gate.calls[0].waitForEntry()

        let joinedRefresh = Task {
            await sut.submitRefresh(intent: .serviceBecameRunning)
        }

        try #require(await waitUntil { sut.inFlightLoadWaiterCount == 2 })
        #expect(sut.store.isLoadingDisplays == true)

        #expect(gate.calls[0].release())

        #expect(await firstRefresh.value.result == .reloadedSnapshot)
        #expect(await joinedRefresh.value.result == .reloadedSnapshot)
        #expect(await gate.currentCallCount() == 1)
        #expect(sut.store.displays?.map(\.displayID) == [808])
        #expect(sut.store.lastRefreshResult == .reloadedSnapshot)
    }

    @Test func deniedPermissionInvalidationCancelsInFlightRefreshBeforeClearingSnapshot() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success])
        defer { for call in gate.calls { call.cancel() } }
        let store = ScreenCaptureCatalogStore()
        let sut = ScreenCaptureCatalogService(
            store: store,
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                #expect(store.isLoadingDisplays)
                switch try await gate.nextOutcome() {
                case .success:
                    return []
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [606] }
        )
        sut.store.hasScreenCapturePermission = true

        let refresh = Task { await sut.submitRefresh(intent: .userForcedRefresh) }
        try await gate.calls[0].waitForEntry()
        #expect(sut.store.isLoadingDisplays == true)

        let clearSettlement = sut.clearSnapshotForDeniedPermission(
            loadErrorMessage: "permission denied"
        )
        #expect(clearSettlement.result == .clearedSnapshot)
        #expect(clearSettlement.catalog.hasScreenCapturePermission == false)
        #expect(clearSettlement.catalog.loadedDisplays.isEmpty)
        #expect(sut.store.displays == nil)
        #expect(sut.store.hasScreenCapturePermission == false)
        #expect(sut.store.lastRefreshResult == .clearedSnapshot)
        #expect(sut.store.loadErrorMessage == "permission denied")

        #expect(sut.discardedLoadCount == 0)
        #expect(gate.calls[0].release())
        try #require(await waitUntil { sut.discardedLoadCount == 1 })
        #expect(await refresh.value == clearSettlement)
        #expect(!sut.store.isLoadingDisplays)
        #expect(sut.store.displays == nil)
        #expect(sut.store.hasScreenCapturePermission == false)
        #expect(sut.store.lastRefreshResult == .clearedSnapshot)
        #expect(sut.store.loadErrorMessage == "permission denied")
    }

    @Test func changedDisplayConfigurationReloadsEvenWhenDisplayIDIsUnchanged() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success])
        defer { for call in gate.calls { call.cancel() } }
        let displayID = CGDirectDisplayID(909)
        let signatureBox = CatalogServiceSignatureBox([
            makeTestDisplayTopologySignatureEntry(
                displayID: displayID,
                pixelWidth: 1920,
                pixelHeight: 1080
            )
        ])
        let refreshedDisplay = SharedMockSCDisplay.make(
            displayID: displayID,
            width: 2560,
            height: 1440
        )
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                switch try await gate.nextOutcome() {
                case .success:
                    return [refreshedDisplay]
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [displayID] },
            displayTopologySignatureProvider: { signatureBox.value }
        )
        sut.store.hasScreenCapturePermission = true
        sut.store.displays = [
            SharedMockSCDisplay.make(displayID: displayID, width: 1920, height: 1080)
        ]
        sut.store.lastLoadedActiveDisplayTopologySignature = signatureBox.value

        signatureBox.value = [
            makeTestDisplayTopologySignatureEntry(
                displayID: displayID,
                pixelWidth: 2560,
                pixelHeight: 1440
            )
        ]

        let refresh = Task { await sut.submitRefresh(intent: .topologyChanged) }
        try await gate.calls[0].waitForEntry()
        #expect(gate.calls[0].release())

        #expect(await refresh.value.result == .reloadedSnapshot)
        #expect(sut.store.displays?.map(\.displayID) == [displayID])
        #expect(sut.store.lastLoadedActiveDisplayTopologySignature == signatureBox.value)
    }

    @Test func topologyMismatchBeforeCommitRetriesAndCommitsLatestSnapshot() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success, .success])
        defer { for call in gate.calls { call.cancel() } }
        let initialSignature = makeTestDisplayTopologySignature([1001])
        let retriedSignature = makeTestDisplayTopologySignature([1002])
        let signatureBox = CatalogServiceSignatureBox(initialSignature)
        let firstDisplay = SharedMockSCDisplay.make(displayID: 1001, width: 1280, height: 720)
        let retriedDisplay = SharedMockSCDisplay.make(displayID: 1002, width: 1920, height: 1080)
        var loadCallIndex = 0
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                loadCallIndex += 1
                switch try await gate.nextOutcome() {
                case .success:
                    return loadCallIndex == 1 ? [firstDisplay] : [retriedDisplay]
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [1002] },
            displayTopologySignatureProvider: { signatureBox.value }
        )
        sut.store.hasScreenCapturePermission = true

        let refresh = Task { await sut.submitRefresh(intent: .topologyChanged) }
        try await gate.calls[0].waitForEntry()

        signatureBox.value = retriedSignature
        #expect(gate.calls[0].release())

        try await gate.calls[1].waitForEntry()
        #expect(gate.calls[1].release())

        #expect(await refresh.value.result == .reloadedSnapshot)
        #expect(await gate.currentCallCount() == 2)
        #expect(sut.store.displays?.map(\.displayID) == [1002])
        #expect(sut.store.lastLoadedActiveDisplayTopologySignature == retriedSignature)
    }

    @Test func topologySignatureJitterRetriesUntilCommitMatchesLatestSample() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success, .success, .success])
        defer { for call in gate.calls { call.cancel() } }
        let signatureA = makeTestDisplayTopologySignature([1101])
        let signatureB = makeTestDisplayTopologySignature([1102])
        let finalSignature = makeTestDisplayTopologySignature([1103])
        let signatureBox = CatalogServiceSignatureBox(signatureA)
        let displays = [
            SharedMockSCDisplay.make(displayID: 1101, width: 1280, height: 720),
            SharedMockSCDisplay.make(displayID: 1102, width: 1920, height: 1080),
            SharedMockSCDisplay.make(displayID: 1103, width: 2560, height: 1440)
        ]
        var loadCallIndex = 0
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                loadCallIndex += 1
                switch try await gate.nextOutcome() {
                case .success:
                    return [displays[loadCallIndex - 1]]
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [1103] },
            displayTopologySignatureProvider: { signatureBox.value }
        )
        sut.store.hasScreenCapturePermission = true

        let refresh = Task { await sut.submitRefresh(intent: .topologyChanged) }
        try await gate.calls[0].waitForEntry()

        signatureBox.value = signatureB
        #expect(gate.calls[0].release())

        try await gate.calls[1].waitForEntry()
        signatureBox.value = finalSignature
        #expect(gate.calls[1].release())

        try await gate.calls[2].waitForEntry()
        #expect(gate.calls[2].release())

        #expect(await refresh.value.result == .reloadedSnapshot)
        #expect(await gate.currentCallCount() == 3)
        #expect(sut.store.displays?.map(\.displayID) == [1103])
        #expect(sut.store.lastLoadedActiveDisplayTopologySignature == finalSignature)
    }

    @Test func repeatedTopologyMismatchFailsWithoutOverwritingStableSnapshot() async throws {
        let gate = SequencedCatalogServiceLoadGate(scriptedOutcomes: [.success, .success, .success, .success])
        defer { for call in gate.calls { call.cancel() } }
        let stableSignature = makeTestDisplayTopologySignature([1200])
        let signatureBox = CatalogServiceSignatureBox(makeTestDisplayTopologySignature([1201]))
        let stableDisplay = SharedMockSCDisplay.make(displayID: 1200, width: 1440, height: 900)
        var loadCallIndex = 0
        let retrySignatures = [
            makeTestDisplayTopologySignature([1202]),
            makeTestDisplayTopologySignature([1203]),
            makeTestDisplayTopologySignature([1204]),
            makeTestDisplayTopologySignature([1205])
        ]
        let refreshedDisplays = [
            SharedMockSCDisplay.make(displayID: 1201, width: 1280, height: 720),
            SharedMockSCDisplay.make(displayID: 1202, width: 1600, height: 900),
            SharedMockSCDisplay.make(displayID: 1203, width: 1920, height: 1080),
            SharedMockSCDisplay.make(displayID: 1204, width: 2560, height: 1440)
        ]
        let sut = ScreenCaptureCatalogService(
            permissionProvider: MockScreenCapturePermissionProvider(preflightResult: true, requestResult: true),
            loadShareableDisplays: {
                loadCallIndex += 1
                switch try await gate.nextOutcome() {
                case .success:
                    return [refreshedDisplays[loadCallIndex - 1]]
                case .failure(let error):
                    throw error
                }
            },
            activeDisplayIDsProvider: { [1205] },
            displayTopologySignatureProvider: { signatureBox.value }
        )
        sut.store.hasScreenCapturePermission = true
        sut.store.displays = [stableDisplay]
        sut.store.lastLoadedActiveDisplayTopologySignature = stableSignature
        sut.store.lastRefreshResult = .reusedSnapshot

        let refresh = Task { await sut.submitRefresh(intent: .topologyChanged) }

        for (index, retrySignature) in retrySignatures.enumerated() {
            try await gate.calls[index].waitForEntry()
            signatureBox.value = retrySignature
            #expect(gate.calls[index].release())
        }

        #expect(await refresh.value.result == .failed)
        #expect(await gate.currentCallCount() == 4)
        #expect(sut.store.displays?.map(\.displayID) == [1200])
        #expect(sut.store.lastLoadedActiveDisplayTopologySignature == stableSignature)
        #expect(sut.store.lastRefreshResult == .failed)
        #expect(sut.store.lastLoadError == nil)
    }
}
