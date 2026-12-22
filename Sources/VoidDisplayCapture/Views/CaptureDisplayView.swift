import Foundation
import VoidDisplayObservability
import AppKit
import SwiftUI

// MARK: - Capture Display View
package struct CaptureDisplayView: View {
    package let previewID: CapturePreviewID
    private let previewActions: CapturePreviewActions
    private let sharingStatusProvider: CaptureSharingStatusProvider

    @Environment(\.dismiss) private var dismiss

    @State private var renderer = ZeroCopyPreviewRenderer()
    @State private var windowCoordinator = CapturePreviewWindowCoordinator()
    @State private var hasAppliedInitialSize = false
    @State private var scaleMode: CapturePreviewScaleMode = .fit
    @State private var capturesCursor = false
    @State private var isFloatingPinned = false
    @State private var isUpdatingCursorCapture = false
    @State private var previewState: CapturePreviewState
    @State private var isRetrying = false

    package init(
        previewID: CapturePreviewID,
        previewActions: CapturePreviewActions,
        sharingStatusProvider: CaptureSharingStatusProvider
    ) {
        self.previewID = previewID
        self.previewActions = previewActions
        self.sharingStatusProvider = sharingStatusProvider
        _previewState = State(initialValue: previewActions.previewState(previewID))
    }

    package var body: some View {
        let session = previewActions.previewSession(previewID)
        let isSharing = session.map { sharingStatusProvider.isDisplaySharing($0.displayID) } ?? false
        let title = windowTitle(for: session)
        let aspect = CapturePreviewGeometry.preferredAspect(
            resolutionText: session?.resolutionText, framePixelSize: renderer.framePixelSize
        )
        ZStack {
            if previewState == .active { Color.black } else { Color(nsColor: .windowBackgroundColor) }
            switch previewState {
            case .active:
                CapturePreviewSurface(
                    hasSession: session != nil,
                    renderer: renderer,
                    scaleMode: scaleMode,
                    aspect: aspect
                )
            case .restarting, .failed:
                CapturePreviewRecoveryView(
                    state: previewState,
                    isRetrying: isRetrying,
                    retry: retryPreview,
                    close: closePreview
                )
            case .released:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("capture_preview_content")
        .navigationTitle(title)
        .toolbar {
            if previewState == .active {
                CapturePreviewToolbar(
                    scaleMode: $scaleMode,
                    cursorCapture: cursorCaptureBinding(isSharing: isSharing),
                    isFloatingPinned: $isFloatingPinned,
                    isUpdatingCursorCapture: isUpdatingCursorCapture,
                    isSharingDisplay: isSharing
                )
            }
        }
        .toolbarTitleDisplayMode(.inline)
        .onAppear {
            capturesCursor = session?.capturesCursor ?? false
            windowCoordinator.setFloatingPinned(isFloatingPinned)
        }
        .onChange(of: isFloatingPinned) { _, pinned in
            windowCoordinator.setFloatingPinned(pinned)
        }
        .onChange(of: previewActions.sessions().map(\.id)) { _, _ in
            previewState = previewActions.previewState(previewID)
        }
        .onChange(of: previewActions.previewState(previewID)) { _, newState in
            previewState = newState
        }
        .onChange(of: session?.capturesCursor ?? false) { _, newValue in
            if !isUpdatingCursorCapture {
                capturesCursor = newValue
            }
        }
        .task(id: session?.id) {
            guard session != nil else { return }
            renderer.flush()
            previewActions.attachPreviewSink(renderer, previewID)
            previewActions.activatePreviewSession(previewID)
        }
        .task(id: previewState) {
            switch previewState {
            case .restarting:
                previewState = await previewActions.waitForPreviewResolution(previewID)
            case .released:
                dismiss()
            case .active, .failed:
                break
            }
        }
        .onDisappear {
            Task { await previewActions.closePreview(previewID) }
            windowCoordinator.tearDown()
            renderer.flush()
        }
        .overlay {
            CapturePreviewWindowSizingHost(
                hasAppliedInitialSize: $hasAppliedInitialSize,
                coordinator: windowCoordinator,
                scaleMode: scaleMode,
                framePixelSize: renderer.framePixelSize,
                aspect: aspect,
                targetContentWidth: nil
            )
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Window Sizing

package extension CaptureDisplayView {
    private func cursorCaptureBinding(isSharing: Bool) -> Binding<Bool> {
        Binding(
            get: { capturesCursor || isSharing },
            set: { newValue in
                guard let session = previewActions.previewSession(previewID),
                      !sharingStatusProvider.isDisplaySharing(session.displayID) else { return }
                let previousValue = capturesCursor
                capturesCursor = newValue

                isUpdatingCursorCapture = true
                Task {
                    do {
                        try await previewActions.setPreviewCapturesCursor(previewID, newValue)
                        isUpdatingCursorCapture = false
                    } catch {
                        AppErrorMapper.logFailure(
                            "Update cursor capture",
                            error: error,
                            logger: AppLog.capture
                        )
                        capturesCursor = previousValue
                        isUpdatingCursorCapture = false
                    }
                }
            }
        )
    }

    private func retryPreview() {
        guard !isRetrying else { return }
        isRetrying = true
        previewState = .restarting
        Task {
            let state = await previewActions.retryPreview(previewID)
            previewState = state
            isRetrying = false
        }
    }

    private func closePreview() {
        Task {
            await previewActions.closePreview(previewID)
            previewState = .released
        }
    }

    private func windowTitle(for session: ScreenPreviewSession?) -> String {
        guard let session else {
            return String(localized: "Preview")
        }
        return String(
            format: String(localized: "Preview: %@ · %@"),
            locale: .current,
            session.displayName,
            session.resolutionText
        )
    }
}
