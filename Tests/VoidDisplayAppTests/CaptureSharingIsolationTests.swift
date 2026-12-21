@testable import VoidDisplayApp
@testable import VoidDisplayCapture
@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
@testable import VoidDisplaySharingTestingSupport
import CoreGraphics
import Foundation
import Testing

@MainActor
private final class IsolationPortPreferences: SharingPortPreferencesProtocol {
    var preferredPort: UInt16 = 8081

    func savePreferredPort(_ port: UInt16) {
        preferredPort = port
    }
}

@Suite(.serialized)
@MainActor
struct CaptureSharingIsolationTests {
    @Test func terminatedCaptureRemovesOnlyAffectedPreviewAndShare() async {
        let captureService = MockCapturePreviewService()
        captureService.currentSessions = [
            makeSession(id: UUID(), displayID: 1001),
            makeSession(id: UUID(), displayID: 1002)
        ]
        let capture = CaptureController(capturePreviewService: captureService)
        let sharingService = MockSharingService()
        sharingService.activeSharingDisplayIDs = [1001, 1002]
        sharingService.hasAnyActiveSharing = true
        let sharing = SharingController(sharingService: sharingService, portPreferences: IsolationPortPreferences())
        let adapter = DisplayRuntimeCaptureAdapter(controller: capture, sharingController: sharing)
        #expect(capture.screenPreviewSessions.count == 2)
        #expect(sharing.activeSharingDisplayIDs == [1001, 1002])

        adapter.captureSessionDidTerminate(displayID: 1001)

        #expect(capture.screenPreviewSessions.map(\.displayID) == [1002])
        #expect(sharing.activeSharingDisplayIDs == [1002])
        #expect(captureService.removedDisplayIDs == [1001])
        #expect(sharingService.stopSharingCallCount == 1)
        // A late termination of the removed capture cannot release the other lease.
        adapter.captureSessionDidTerminate(displayID: 1001)
        #expect(capture.screenPreviewSessions.map(\.displayID) == [1002])
        #expect(sharing.activeSharingDisplayIDs == [1002])
        adapter.captureSessionDidTerminate(displayID: 1002)
        #expect(capture.screenPreviewSessions.isEmpty)
        #expect(sharing.activeSharingDisplayIDs.isEmpty)
    }

    @Test func captureMutationsDoNotRewriteSharingSnapshot() async throws {
        let sharingService = MockSharingService()
        let sharedDisplay: CGDirectDisplayID = 901
        sharingService.activeSharingDisplayIDs = [sharedDisplay]
        sharingService.activeStreamClientCount = 3
        sharingService.hasAnyActiveSharing = true
        sharingService.startResult = .started(
            WebServiceBinding(requestedPort: 8081, boundPort: 8081)
        )
        let sharingController = SharingController(
            sharingService: sharingService,
            portPreferences: IsolationPortPreferences()
        )
        let startResult = await sharingController.startWebService(requestedPort: 8081)

        let captureService = MockCapturePreviewService()
        let captureSession = makeSession(id: UUID(), displayID: 777)
        captureService.currentSessions = [captureSession]
        let captureController = CaptureController(capturePreviewService: captureService)

        captureController.activatePreviewSession(id: captureSession.id)
        try await captureController.setPreviewSessionCapturesCursor(
            id: captureSession.id,
            capturesCursor: true
        )

        #expect(startResult == .started(WebServiceBinding(requestedPort: 8081, boundPort: 8081)))
        #expect(sharingController.isWebServiceRunning)
        #expect(sharingController.isSharing)
        #expect(sharingController.sharingClientCount == 3)
        #expect(sharingController.activeSharingDisplayIDs == [sharedDisplay])
        #expect(sharingService.stopSharingCallCount == 0)
        #expect(sharingService.stopAllSharingCallCount == 0)
    }

    @Test func sharingMutationsDoNotRewriteCaptureSessions() async {
        let captureService = MockCapturePreviewService()
        let first = makeSession(id: UUID(), displayID: 1001)
        let second = makeSession(id: UUID(), displayID: 1002)
        captureService.currentSessions = [first, second]
        let captureController = CaptureController(capturePreviewService: captureService)

        let sharingService = MockSharingService()
        sharingService.activeSharingDisplayIDs = [1001]
        sharingService.activeStreamClientCount = 2
        sharingService.hasAnyActiveSharing = true
        sharingService.startResult = .started(
            WebServiceBinding(requestedPort: 8081, boundPort: 8081)
        )
        let sharingController = SharingController(
            sharingService: sharingService,
            portPreferences: IsolationPortPreferences()
        )
        let startResult = await sharingController.startWebService(requestedPort: 8081)
        sharingController.stopAllSharing()
        sharingController.stopWebService()

        #expect(startResult == .started(WebServiceBinding(requestedPort: 8081, boundPort: 8081)))
        #expect(captureController.screenPreviewSessions.map(\.id) == [first.id, second.id])
        #expect(captureController.previewSession(for: first.id)?.displayID == 1001)
        #expect(captureController.previewSession(for: second.id)?.displayID == 1002)
        #expect(captureService.removeCallCount == 0)
        #expect(captureService.removeByDisplayCallCount == 0)
    }

    private func makeSession(id: UUID, displayID: CGDirectDisplayID) -> ScreenPreviewSession {
        ScreenPreviewSession(
            id: id,
            displayID: displayID,
            displayName: "Display \(displayID)",
            resolutionText: "1920 x 1080",
            isVirtualDisplay: false,
            previewSubscription: DisplayPreviewSubscription(
                displayID: displayID,
                resolutionText: "1920 x 1080",
                session: TestAppDisplayCaptureSession(),
                cancelClosure: {}
            ),
            capturesCursor: false,
            state: .starting
        )
    }
}
