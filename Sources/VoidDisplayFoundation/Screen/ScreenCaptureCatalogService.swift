import AppKit
import CoreGraphics
import Foundation
import Observation
import OSLog
@preconcurrency import ScreenCaptureKit

package typealias ScreenCaptureDisplayTopologySignature = [ScreenCaptureDisplayTopologySignatureEntry]
package struct ScreenCaptureDisplayTopologySignatureEntry: Sendable, Equatable, Hashable {
    package let displayID: CGDirectDisplayID
    package let isMain: Bool
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let refreshRateMilliHertz: Int?
    package let mirrorsDisplayID: CGDirectDisplayID?

    package let physicalDisplay: PhysicalDisplaySnapshot?
    let isActiveForCapture: Bool

    package init(
        displayID: CGDirectDisplayID,
        isMain: Bool = false,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        refreshRateMilliHertz: Int? = nil,
        mirrorsDisplayID: CGDirectDisplayID? = nil,
        physicalDisplay: PhysicalDisplaySnapshot? = nil,
        isActiveForCapture: Bool = true
    ) {
        self.displayID = displayID
        self.isMain = isMain
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRateMilliHertz = refreshRateMilliHertz
        self.physicalDisplay = physicalDisplay
        self.isActiveForCapture = isActiveForCapture
        self.mirrorsDisplayID = mirrorsDisplayID
    }

    init(_ display: PhysicalDisplaySnapshot, isActiveForCapture: Bool) {
        self.init(
            displayID: display.displayID, isMain: display.isMain,
            pixelWidth: display.pixelWidth, pixelHeight: display.pixelHeight,
            refreshRateMilliHertz: display.refreshRateMilliHertz, mirrorsDisplayID: display.mirrorsDisplayID,
            physicalDisplay: display, isActiveForCapture: isActiveForCapture
        )
    }
}

package enum ScreenCaptureCatalogRefreshIntent: Sendable, Equatable {
    case permissionChanged
    case topologyChanged
    case serviceBecameRunning
    case userForcedRefresh

}
package enum ScreenCaptureCatalogRefreshResult: Sendable, Equatable {
    case reloadedSnapshot
    case reusedSnapshot
    case clearedSnapshot
    case superseded
    case failed
}

package struct ScreenCaptureCatalogDisplaySnapshot: Sendable, Equatable {
    package let displayID: CGDirectDisplayID
    package let pixelWidth: Int
    package let pixelHeight: Int
}

package struct ScreenCaptureCatalogStateSnapshot: Sendable, Equatable {
    package let hasScreenCapturePermission: Bool?
    package let lastPreflightPermission: Bool?
    package let lastRequestPermission: Bool?
    package let isLoadingDisplays: Bool
    package let hasLoadError: Bool
    package let lastLoadError: ScreenCaptureDisplayCatalogLoadErrorInfo?
    package let loadedDisplays: [ScreenCaptureCatalogDisplaySnapshot]
    package let topologySignature: ScreenCaptureDisplayTopologySignature
}

package struct ScreenCaptureCatalogRefreshSettlement: Sendable, Equatable {
    package let id: UInt64
    package let result: ScreenCaptureCatalogRefreshResult
    package let catalog: ScreenCaptureCatalogStateSnapshot
}

@MainActor
@Observable
package final class ScreenCaptureCatalogStore {
    package var displays: [SCDisplay]?
    package var hasScreenCapturePermission: Bool?
    package var lastPreflightPermission: Bool?
    package var lastRequestPermission: Bool?
    package var lastLoadedActiveDisplayTopologySignature: ScreenCaptureDisplayTopologySignature?
    package var isLoadingDisplays = false
    package var loadErrorMessage: String?
    package var lastLoadError: ScreenCaptureDisplayCatalogLoadErrorInfo?
    package var showDebugInfo = false
    package var lastRefreshResult: ScreenCaptureCatalogRefreshResult?

    package var activeShareableDisplays: [SCDisplay]? {
        guard let displays else { return nil }
        let activeDisplayIDs = Set(
            (lastLoadedActiveDisplayTopologySignature ?? []).filter(\.isActiveForCapture).map(\.displayID)
        )
        return displays.filter { activeDisplayIDs.contains($0.displayID) }
    }

    package init() {}
}

@MainActor
package final class ScreenCaptureCatalogService {
    private enum CommitResolution {
        case completed(ScreenCaptureCatalogRefreshResult)
        case retry
    }
    package typealias LoadShareableDisplays = @MainActor () async throws -> [SCDisplay]
    package typealias ActiveDisplayIDsProvider = @MainActor () -> Set<CGDirectDisplayID>
    package struct Dependencies {
        var permissionProvider: any ScreenCapturePermissionProvider
        var loadShareableDisplays: LoadShareableDisplays
        var displayTopologySignatureProvider: @MainActor () -> ScreenCaptureDisplayTopologySignature
        var loadFailureMessage: String
        var logOperation: String
        var logger: Logger
    }

    package let store: ScreenCaptureCatalogStore

    nonisolated private static let maxCommitSignatureRetryCount = 3

    private let dependencies: Dependencies
    private let coordinator: CatalogRefreshCoordinator
    private var scopedTopology: ScreenCaptureDisplayTopologySignature?
    #if DEBUG
    var inFlightLoadWaiterCount: Int {
        coordinator.activeWaiterCount
    }

    var discardedLoadCount: Int {
        coordinator.discardedLoadCount
    }
    #endif
    private var activeRefreshSubmissionCount = 0
    private var refreshSettlementVersion: UInt64 = 0
    private var lastRefreshSettlement: ScreenCaptureCatalogRefreshSettlement?
    private var refreshSettlementWaiters: [UUID: RefreshSettlementWaiter] = [:]

    private struct RefreshSettlementWaiter {
        let afterSettlementID: UInt64
        let continuation: CheckedContinuation<ScreenCaptureCatalogRefreshSettlement?, Never>
    }

    package init(
        store: ScreenCaptureCatalogStore? = nil,
        dependencies: Dependencies
    ) {
        self.store = store ?? ScreenCaptureCatalogStore()
        self.dependencies = dependencies
        coordinator = CatalogRefreshCoordinator(loadShareableDisplays: dependencies.loadShareableDisplays)
    }

    package convenience init(
        store: ScreenCaptureCatalogStore? = nil,
        permissionProvider: (any ScreenCapturePermissionProvider)? = nil,
        loadShareableDisplays: LoadShareableDisplays? = nil,
        activeDisplayIDsProvider: ActiveDisplayIDsProvider? = nil,
        physicalDisplayProvider: (any PhysicalDisplayCatalogProviding)? = nil,
        displayTopologySignatureProvider: (@MainActor () -> ScreenCaptureDisplayTopologySignature)? = nil,
        loadFailureMessage: String = String(localized: "Failed to load displays. Check permission and try again."),
        logOperation: String = "Load shareable displays",
        logger: Logger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "com.developerchen.voiddisplay",
            category: "capture"
        )
    ) {
        let activeIDs = activeDisplayIDsProvider ?? ScreenCaptureActiveDisplayIDsProviderFactory.makeDefault()
        let usesFixtureIDs = activeDisplayIDsProvider != nil || UITestRuntime.isEnabled
        let panels = physicalDisplayProvider ?? (usesFixtureIDs ? nil : SystemPhysicalDisplayCatalogProvider())
        self.init(
            store: store,
            dependencies: .init(
                permissionProvider: permissionProvider ?? ScreenCapturePermissionProviderFactory.makeDefault(),
                loadShareableDisplays: loadShareableDisplays
                    ?? ScreenCaptureShareableDisplayLoaderFactory.makeDefault(),
                displayTopologySignatureProvider: displayTopologySignatureProvider ?? {
                    let active = activeIDs()
                    let online = panels?.currentPhysicalDisplays() ?? []
                    var entries = online.map {
                        ScreenCaptureDisplayTopologySignatureEntry($0, isActiveForCapture: active.contains($0.displayID))
                    }
                    if usesFixtureIDs {
                        let missing = active.subtracting(online.map(\.displayID))
                        entries += missing.sorted().map { .init(displayID: $0) }
                    }
                    return entries
                },
                loadFailureMessage: loadFailureMessage,
                logOperation: logOperation,
                logger: logger
            )
        )
    }

    package func openScreenCapturePrivacySettings(openURL: (URL) -> Void) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            openURL(url)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            openURL(url)
        }
    }

    @discardableResult
    package func requestPermission() -> Bool {
        let requestResult = dependencies.permissionProvider.request()
        store.lastRequestPermission = requestResult

        let preflightResult = dependencies.permissionProvider.preflight()
        store.hasScreenCapturePermission = preflightResult
        store.lastPreflightPermission = preflightResult
        return preflightResult
    }

    @discardableResult
    package func refreshPermission() -> Bool {
        let granted = dependencies.permissionProvider.preflight()
        store.hasScreenCapturePermission = granted
        store.lastPreflightPermission = granted
        return granted
    }

    package func currentActiveDisplayTopologySignature() -> ScreenCaptureDisplayTopologySignature {
        scopedTopology ?? dependencies.displayTopologySignatureProvider()
    }

    /// A synchronous projection can read the runtime graph and the full panel metadata
    /// from one hardware observation. Never retain a reading across an event or await.
    package func withCurrentTopology<Result>(
        _ project: (ScreenCaptureDisplayTopologySignature) -> Result
    ) -> Result {
        if let scopedTopology { return project(scopedTopology) }
        let topology = currentActiveDisplayTopologySignature()
        scopedTopology = topology
        defer { scopedTopology = nil }
        return project(topology)
    }

    @discardableResult
    package func clearSnapshotForDeniedPermission(
        loadErrorMessage: String? = nil
    ) -> ScreenCaptureCatalogRefreshSettlement {
        coordinator.cancelActiveRefresh()
        applyClearedSnapshot(signature: currentActiveDisplayTopologySignature())
        store.loadErrorMessage = loadErrorMessage
        return recordRefreshSettlement(result: .clearedSnapshot)
    }

    @discardableResult
    package func submitRefresh(
        intent: ScreenCaptureCatalogRefreshIntent
    ) async -> ScreenCaptureCatalogRefreshSettlement {
        let startingSettlementVersion = refreshSettlementVersion
        activeRefreshSubmissionCount += 1
        let result = await executeRefresh(intent: intent)
        let terminalSettlement = result == .superseded
            ? nil
            : recordRefreshSettlement(result: result)
        if result != .superseded {
            precondition(terminalSettlement != nil)
        }
        activeRefreshSubmissionCount -= 1
        resumeRefreshSettlementWaitersIfIdle()

        if let terminalSettlement {
            return terminalSettlement
        }
        if let replacementSettlement = await waitForRefreshSettlement(after: startingSettlementVersion) {
            return replacementSettlement
        }
        return makeRefreshSettlement(id: refreshSettlementVersion, result: .superseded)
    }

    private func executeRefresh(
        intent: ScreenCaptureCatalogRefreshIntent
    ) async -> ScreenCaptureCatalogRefreshResult {
        var staleCommitRetryCount = 0

        while true {
            let permissionGranted = refreshPermission()
            let requestSignature = currentActiveDisplayTopologySignature()
            let request = CatalogRefreshCoordinator.Request(
                intent: intent,
                permissionGranted: permissionGranted,
                currentTopologySignature: requestSignature,
                cachedTopologySignature: store.lastLoadedActiveDisplayTopologySignature,
                hasCachedDisplays: store.displays != nil
            )

            let plan = coordinator.prepare(request: request)
            switch plan {
            case .reusedSnapshot:
                store.lastRefreshResult = .reusedSnapshot
                return .reusedSnapshot
            case .clearedSnapshot:
                applyClearedSnapshot(signature: requestSignature)
                return .clearedSnapshot
            case .awaitInFlight, .execute:
                store.isLoadingDisplays = true
                if case .execute = plan {
                    store.loadErrorMessage = nil
                    store.lastLoadError = nil
                }
                let execution = await coordinator.executeLoad()
                switch resolveCommit(
                    execution: execution,
                    requestSignature: requestSignature,
                    staleCommitRetryCount: &staleCommitRetryCount
                ) {
                case .completed(let result):
                    return result
                case .retry:
                    continue
                }
            }
        }
    }

    package func makeCatalogStateSnapshot() -> ScreenCaptureCatalogStateSnapshot {
        let topologySignature = currentActiveDisplayTopologySignature()
        let activeIDs = Set(topologySignature.filter(\.isActiveForCapture).map(\.displayID))
        let loadedDisplays = (store.displays ?? []).filter { activeIDs.contains($0.displayID) }
        return ScreenCaptureCatalogStateSnapshot(
            hasScreenCapturePermission: store.hasScreenCapturePermission,
            lastPreflightPermission: store.lastPreflightPermission,
            lastRequestPermission: store.lastRequestPermission,
            isLoadingDisplays: store.isLoadingDisplays,
            hasLoadError: store.loadErrorMessage != nil || store.lastLoadError != nil,
            lastLoadError: store.lastLoadError,
            loadedDisplays: displaySnapshots(loadedDisplays),
            topologySignature: topologySignature
        )
    }

    private func recordRefreshSettlement(
        result: ScreenCaptureCatalogRefreshResult
    ) -> ScreenCaptureCatalogRefreshSettlement {
        refreshSettlementVersion &+= 1
        let settlement = makeRefreshSettlement(id: refreshSettlementVersion, result: result)
        lastRefreshSettlement = settlement

        let readyWaiterIDs = refreshSettlementWaiters.compactMap { waiterID, waiter in
            waiter.afterSettlementID < settlement.id ? waiterID : nil
        }
        for waiterID in readyWaiterIDs {
            refreshSettlementWaiters.removeValue(forKey: waiterID)?.continuation.resume(returning: settlement)
        }
        return settlement
    }

    private func waitForRefreshSettlement(
        after settlementID: UInt64
    ) async -> ScreenCaptureCatalogRefreshSettlement? {
        if let lastRefreshSettlement, lastRefreshSettlement.id > settlementID {
            return lastRefreshSettlement
        }
        guard activeRefreshSubmissionCount > 0 else { return nil }
        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            if let lastRefreshSettlement, lastRefreshSettlement.id > settlementID {
                continuation.resume(returning: lastRefreshSettlement)
                return
            }
            guard activeRefreshSubmissionCount > 0 else {
                continuation.resume(returning: nil)
                return
            }
            refreshSettlementWaiters[waiterID] = RefreshSettlementWaiter(
                afterSettlementID: settlementID,
                continuation: continuation
            )
        }
    }

    private func resumeRefreshSettlementWaitersIfIdle() {
        guard activeRefreshSubmissionCount == 0 else { return }
        let waiters = refreshSettlementWaiters.values
        refreshSettlementWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(returning: nil)
        }
    }

    private func makeRefreshSettlement(
        id: UInt64,
        result: ScreenCaptureCatalogRefreshResult
    ) -> ScreenCaptureCatalogRefreshSettlement {
        ScreenCaptureCatalogRefreshSettlement(
            id: id,
            result: result,
            catalog: makeCatalogStateSnapshot()
        )
    }

    private func displaySnapshots(
        _ displays: [SCDisplay]
    ) -> [ScreenCaptureCatalogDisplaySnapshot] {
        displays.map {
            ScreenCaptureCatalogDisplaySnapshot(
                displayID: $0.displayID,
                pixelWidth: $0.width,
                pixelHeight: $0.height
            )
        }
    }

    private func applyClearedSnapshot(signature: ScreenCaptureDisplayTopologySignature) {
        store.displays = nil
        store.hasScreenCapturePermission = false
        store.lastPreflightPermission = false
        store.lastLoadedActiveDisplayTopologySignature = signature
        store.isLoadingDisplays = false
        store.loadErrorMessage = nil
        store.lastLoadError = nil
        store.lastRefreshResult = .clearedSnapshot
    }

    private func resolveCommit(
        execution: CatalogRefreshCoordinator.ExecutionResult,
        requestSignature: ScreenCaptureDisplayTopologySignature,
        staleCommitRetryCount: inout Int
    ) -> CommitResolution {
        switch execution {
        case .reloadedSnapshot(let displays):
            let commitSignature = currentActiveDisplayTopologySignature()
            guard commitSignature == requestSignature else {
                dependencies.logger.warning(
                    "Discarding stale display snapshot before commit because topology changed during refresh."
                )
                guard staleCommitRetryCount < Self.maxCommitSignatureRetryCount else {
                    dependencies.logger.error(
                        "Abandoning display refresh after repeated topology changes prevented a stable commit."
                    )
                    store.isLoadingDisplays = false
                    store.lastRefreshResult = .failed
                    return .completed(.failed)
                }
                staleCommitRetryCount += 1
                return .retry
            }
            store.displays = displays
            store.hasScreenCapturePermission = true
            store.lastPreflightPermission = true
            store.lastLoadedActiveDisplayTopologySignature = commitSignature
            store.isLoadingDisplays = false
            store.loadErrorMessage = nil
            store.lastLoadError = nil
            store.lastRefreshResult = .reloadedSnapshot
            return .completed(.reloadedSnapshot)
        case .failed(let error):
            let nsError = error as NSError
            self.dependencies.logger.error(
                "\(self.dependencies.logOperation, privacy: .public) failed: \(String(describing: error), privacy: .public)"
            )
            store.isLoadingDisplays = false
            store.loadErrorMessage = dependencies.loadFailureMessage
            store.lastLoadError = .init(
                domain: nsError.domain,
                code: nsError.code,
                description: nsError.localizedDescription,
                failureReason: nsError.localizedFailureReason,
                recoverySuggestion: nsError.localizedRecoverySuggestion
            )
            store.lastRefreshResult = .failed
            return .completed(.failed)
        case .failedSuperseded:
            return .completed(.superseded)
        }
    }
}

// Keep preparation and cancellation on the store's actor. The loader must see
// the loading state, and cancelled callers must see the replacement settlement.
@MainActor
private final class CatalogRefreshCoordinator {
    struct Request: Sendable {
        let intent: ScreenCaptureCatalogRefreshIntent
        let permissionGranted: Bool
        let currentTopologySignature: ScreenCaptureDisplayTopologySignature
        let cachedTopologySignature: ScreenCaptureDisplayTopologySignature?
        let hasCachedDisplays: Bool
    }
    enum PrepareResult {
        case execute
        case awaitInFlight
        case reusedSnapshot
        case clearedSnapshot
    }
    enum ExecutionResult {
        case reloadedSnapshot([SCDisplay])
        case failed(any Error)
        case failedSuperseded
    }

    private let loadShareableDisplays: ScreenCaptureCatalogService.LoadShareableDisplays
    private var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?
    private var waiters: [CheckedContinuation<ExecutionResult, Never>] = []

    init(loadShareableDisplays: @escaping ScreenCaptureCatalogService.LoadShareableDisplays) {
        self.loadShareableDisplays = loadShareableDisplays
    }

    func prepare(request: Request) -> PrepareResult {
        guard request.permissionGranted else {
            cancelActiveRefresh()
            return .clearedSnapshot
        }

        let isForcedRefresh: Bool
        switch request.intent {
        case .userForcedRefresh:
            isForcedRefresh = true
        case .permissionChanged, .topologyChanged, .serviceBecameRunning:
            isForcedRefresh = false
        }

        let canReuseSnapshot =
            !isForcedRefresh &&
            request.hasCachedDisplays &&
            request.cachedTopologySignature == request.currentTopologySignature

        if canReuseSnapshot {
            return activeTask == nil ? .reusedSnapshot : .awaitInFlight
        }

        cancelActiveRefresh()
        return .execute
    }

    #if DEBUG
    private(set) var discardedLoadCount = 0
    var activeWaiterCount: Int { waiters.count }
    #endif

    func executeLoad() async -> ExecutionResult {
        let loadID = generation
        let result = await withCheckedContinuation { continuation in
            waiters.append(continuation)
            if activeTask == nil {
                startLoad(loadID: loadID)
            }
        }
        // Permission may have changed after the loader finished but before
        // this waiter resumed. Never publish the previous generation.
        return generation == loadID ? result : .failedSuperseded
    }

    func cancelActiveRefresh() {
        generation &+= 1
        activeTask?.cancel()
        resolve(.failedSuperseded)
    }

    private func startLoad(loadID: UInt64) {
        activeTask = Task { [loadShareableDisplays] in
            let result: ExecutionResult
            do {
                result = .reloadedSnapshot(try await loadShareableDisplays())
            } catch is CancellationError {
                result = .failedSuperseded
            } catch {
                result = .failed(error)
            }
            guard generation == loadID else {
                #if DEBUG
                discardedLoadCount += 1
                #endif
                return
            }
            resolve(result)
        }
    }

    private func resolve(_ result: ExecutionResult) {
        activeTask = nil
        for waiter in waiters {
            waiter.resume(returning: result)
        }
        waiters.removeAll()
    }
}
