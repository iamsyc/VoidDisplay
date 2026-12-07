import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
import Foundation
import ScreenCaptureKit
import OSLog
import CoreGraphics
package enum SharingStartError: LocalizedError, Equatable {
    case displayNotRegistered(CGDirectDisplayID)

    package var errorDescription: String? {
        switch self {
        case .displayNotRegistered:
            String(localized: "Selected display is no longer available for sharing.")
        }
    }
}

@MainActor
package protocol SharingServiceProtocol: AnyObject {
    var webServicePortValue: UInt16 { get }
    var onWebServiceLifecycleStateChanged: (@MainActor @Sendable (WebServiceLifecycleState) -> Void)? { get set }
    var webServiceLifecycleState: WebServiceLifecycleState { get }
    var isWebServiceRunning: Bool { get }
    var sharingStateSnapshot: SharingStateSnapshot { get }
    var activeStreamClientCount: Int { get }
    var hasAnyActiveSharing: Bool { get }
    var activeSharingDisplayIDs: Set<CGDirectDisplayID> { get }
    func isStarting(displayID: CGDirectDisplayID) -> Bool
    func subscribeSharingState(
        _ observer: @escaping @MainActor @Sendable (SharingStateSnapshot) -> Void
    ) -> SharingStateSubscription

    @discardableResult
    func startWebService(requestedPort: UInt16) async -> WebServiceStartResult
    func stopWebService()
    func registerShareableDisplays(
        _ displays: [SCDisplay],
        virtualSerialResolver: (CGDirectDisplayID) -> UInt32?
    )
    func startSharing(display: SCDisplay) async throws -> DisplayStartOutcome<Void>
    func stopSharing(displayID: CGDirectDisplayID)
    func stopAllSharing()
    func isSharing(displayID: CGDirectDisplayID) -> Bool
    func shareID(for displayID: CGDirectDisplayID) -> UInt32?
    func sharePagePath(for displayID: CGDirectDisplayID) -> String?
    @discardableResult
    func rotateShareCapability(for displayID: CGDirectDisplayID) throws -> String?
    func shareTarget(for displayID: CGDirectDisplayID) -> ShareTarget?
    func streamClientCount(for target: ShareTarget) -> Int
}

@MainActor
package final class SharingService: SharingServiceProtocol {
    private let sharingCoordinator: DisplaySharingCoordinator
    private let webServiceController: any WebServiceControllerProtocol
    private let sharingStateAggregator: SharingStateAggregator
    private var externalWebServiceLifecycleStateChanged: (@MainActor @Sendable (WebServiceLifecycleState) -> Void)?

    package init(
        webServiceController: (any WebServiceControllerProtocol)? = nil,
        sharingCoordinator: DisplaySharingCoordinator,
        sharingStateAggregator: SharingStateAggregator = SharingStateAggregator()
    ) {
        self.webServiceController = webServiceController ?? WebServiceController()
        self.sharingCoordinator = sharingCoordinator
        self.sharingStateAggregator = sharingStateAggregator
        self.webServiceController.onLifecycleStateChanged = { [weak self] state in
            self?.handleWebServiceLifecycleStateChanged(state)
        }
    }

    package var webServicePortValue: UInt16 {
        webServiceController.portValue
    }

    package var onWebServiceLifecycleStateChanged: (@MainActor @Sendable (WebServiceLifecycleState) -> Void)? {
        get { externalWebServiceLifecycleStateChanged }
        set { externalWebServiceLifecycleStateChanged = newValue }
    }

    package var webServiceLifecycleState: WebServiceLifecycleState {
        webServiceController.lifecycleState
    }

    package var isWebServiceRunning: Bool {
        webServiceController.isRunning
    }

    package var sharingStateSnapshot: SharingStateSnapshot {
        sharingStateAggregator.currentSnapshot
    }

    package var activeStreamClientCount: Int {
        sharingStateAggregator.currentSnapshot.streamingPeers
    }

    package func streamClientCount(for target: ShareTarget) -> Int {
        sharingStateAggregator.currentSnapshot.streamingPeersByTarget[target] ?? 0
    }

    package var hasAnyActiveSharing: Bool {
        sharingCoordinator.hasAnyActiveSharing
    }

    package var activeSharingDisplayIDs: Set<CGDirectDisplayID> {
        sharingCoordinator.activeSharingDisplayIDs
    }

    package func isStarting(displayID: CGDirectDisplayID) -> Bool {
        sharingCoordinator.isStarting(displayID: displayID)
    }

    package func subscribeSharingState(
        _ observer: @escaping @MainActor @Sendable (SharingStateSnapshot) -> Void
    ) -> SharingStateSubscription {
        sharingStateAggregator.subscribe(observer)
    }

    @discardableResult
    package func startWebService(requestedPort: UInt16) async -> WebServiceStartResult {
        let shouldResetBeforeStart = !webServiceController.isRunning
        if shouldResetBeforeStart {
            sharingStateAggregator.reset()
        }
        let result = await webServiceController.start(
            requestedPort: requestedPort,
            authorizationResolver: { [weak self] target, capability in
                self?.sharingCoordinator.authorize(target: target, capability: capability)
            },
            sharingEventSink: { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.recordSharingEvent(event)
                }
            }
        )
        if case .failed(let failure) = result {
            AppLog.sharing.error(
                "Failed to start web sharing service (requestedPort: \(requestedPort, privacy: .public), reason: \(String(describing: failure), privacy: .public))."
            )
            sharingStateAggregator.reset()
        }
        return result
    }

    package func stopWebService() {
        stopAllSharing()
        webServiceController.stop()
        sharingStateAggregator.reset()
    }

    package func registerShareableDisplays(
        _ displays: [SCDisplay],
        virtualSerialResolver: (CGDirectDisplayID) -> UInt32?
    ) {
        let invalidatedTargets = sharingCoordinator.registerShareableDisplays(
            displays,
            virtualSerialResolver: virtualSerialResolver
        )
        guard !invalidatedTargets.isEmpty else { return }
        webServiceController.disconnectStreamClients(for: invalidatedTargets)
    }

    package func startSharing(display: SCDisplay) async throws -> DisplayStartOutcome<Void> {
        AppLog.sharing.info("Begin sharing stream for display \(display.displayID, privacy: .public).")
        return try await sharingCoordinator.startSharing(display: display)
    }

    package func stopSharing(displayID: CGDirectDisplayID) {
        let target = sharingCoordinator.target(for: displayID)
        sharingCoordinator.stopSharing(displayID: displayID)
        if let target {
            webServiceController.disconnectStreamClients(for: [target])
        }
    }

    package func stopAllSharing() {
        sharingCoordinator.stopAllSharing()
        webServiceController.disconnectAllStreamClients()
    }

    package func isSharing(displayID: CGDirectDisplayID) -> Bool {
        sharingCoordinator.isSharing(displayID: displayID)
    }

    package func shareID(for displayID: CGDirectDisplayID) -> UInt32? {
        sharingCoordinator.shareID(for: displayID)
    }

    package func sharePagePath(for displayID: CGDirectDisplayID) -> String? {
        sharingCoordinator.sharePagePath(for: displayID)
    }

    @discardableResult
    package func rotateShareCapability(for displayID: CGDirectDisplayID) throws -> String? {
        let target = sharingCoordinator.target(for: displayID)
        guard try sharingCoordinator.rotateAccessCapability(for: displayID) != nil else { return nil }
        if let target {
            webServiceController.disconnectStreamClients(for: [target])
        }
        return sharingCoordinator.sharePagePath(for: displayID)
    }

    package func shareTarget(for displayID: CGDirectDisplayID) -> ShareTarget? {
        sharingCoordinator.target(for: displayID)
    }

    private func recordSharingEvent(_ event: SharingSessionEvent) {
        sharingStateAggregator.record(event)
    }

    private func handleWebServiceLifecycleStateChanged(_ state: WebServiceLifecycleState) {
        if case .failed = state {
            stopAllSharing()
            sharingStateAggregator.reset()
        }
        externalWebServiceLifecycleStateChanged?(state)
    }
}
