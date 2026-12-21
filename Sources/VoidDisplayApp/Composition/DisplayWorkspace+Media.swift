import Foundation
import ScreenCaptureKit
import VoidDisplayCapture
import VoidDisplayFoundation
import VoidDisplayInterface
import VoidDisplayRuntime
import VoidDisplaySharing

struct MediaOperation: Hashable {
    enum Kind { case preview, sharing }
    let target: DisplayTarget
    let kind: Kind
}

struct PendingMediaRequest {
    let retry: DisplayRetry
    let reference: DisplayReference
    let kind: MediaOperation.Kind
}

extension DisplayWorkspace {
    private var previewActions: CapturePreviewActions {
        CaptureUIComposition.previewActions(
            capture: environment.capture, displayRuntime: runtime,
            capturePerformancePreferences: environment.capturePerformancePreferences
        )
    }

    func shareAddress(for reference: DisplayReference) -> String? {
        try? shareResolution(for: reference).get().absoluteString
    }

    private func shareResolution(for reference: DisplayReference) -> Result<URL, SharingController.SharePageURLFailure> {
        if case .independent(let id) = reference.target, displays.getConfig(id) == nil { return .failure(.displayUnavailable) }
        guard let id = output(for: reference), environment.sharing.isDisplaySharing(displayID: id) else {
            return .failure(.displayUnavailable)
        }
        return environment.sharing.sharePageURLResolution(for: id)
    }

    func handleLink(_ intent: DisplayIntent, for reference: DisplayReference) throws -> DisplayOutcome {
        let sharing = environment.sharing
        guard let id = output(for: reference), sharing.isDisplaySharing(displayID: id) else { return .init(.cancelled) }
        if case .rotateLink = intent { _ = try sharing.rotateShareCapability(for: id) }
        guard let url = sharing.sharePageURL(for: id) else {
            return .init(.failed, message: String(localized: "No LAN IPv4 address available"))
        }
        if case .openLink = intent {
            openURL(url)
            return .init(.applied)
        }
        copyLink(url.absoluteString)
        return .init(.applied, message: intent == .rotateLink(reference)
                     ? String(localized: "Rotated access link and copied to clipboard")
                     : String(localized: "Copied share link"))
    }

    func retryMedia(_ id: UUID, origin: DisplayOrigin) async throws -> DisplayOutcome {
        guard let request = pendingMedia, request.retry.id == id else { return .init(.cancelled) }
        return try await media(request.kind, request.reference, true, origin, retryID: id)
    }

    func media(
        _ kind: MediaOperation.Kind, _ ref: DisplayReference, _ enable: Bool,
        _ origin: DisplayOrigin, retryID: UUID? = nil
    ) async throws -> DisplayOutcome {
        if enable, let authorize = environment.authorizeCapture {
            // Reject a stale or physical selection before refreshing permissions, starting a
            // listener or auto-enabling an output. Stopping a lease must remain possible.
            guard case .independent = ref.target, let id = output(for: ref),
                  (try? authorize(id)) != nil else { return .init(.cancelled) }
        }
        if kind == .preview, enable, let id = output(for: ref), let existing = previewActions.previewIDForDisplayID(id) {
            if let retryID, pendingMedia?.retry.id == retryID { pendingMedia = nil }
            openPreview(existing)
            return .init(.applied)
        }
        guard let original = item(for: ref) else {
            if let retryID, pendingMedia?.retry.id == retryID { pendingMedia = nil }
            return .init(.cancelled)
        }
        if enable, case .physical = ref.target, !original.isEnabled {
            if let retryID, pendingMedia?.retry.id == retryID { pendingMedia = nil }
            return .init(.failed, message: original.unavailableReason)
        }
        let key = MediaOperation(target: ref.target, kind: kind)
        let sharing = environment.sharing
        let adapter = environment.sharingAdapter
        if let earlier = mediaInFlight[key], enable {
            // A terminated acquisition can still be unwinding after its lease has been released.
            guard earlier != retryID, acquiringShares.contains(earlier), let id = output(for: ref),
                  !runtime.currentConsumerLeaseSnapshot().contains(where: {
                      $0.kind == .lanWebView && $0.resolvedDisplayID == id && $0.state != .failed && $0.state != .released
                  }) else { return .init(.cancelled) }
        }
        let requestID = retryID ?? UUID()
        mediaInFlight[key] = requestID
        func isCurrent() -> Bool {
            mediaInFlight[key] == requestID && !Task.isCancelled
                && (retryID == nil || pendingMedia?.retry.id == retryID)
        }
        if kind == .sharing && enable { adapter.reserveSharingStart() }
        defer {
            if mediaInFlight[key] == requestID { mediaInFlight[key] = nil }
            if kind == .sharing && enable { adapter.finishSharingStart(runtime: runtime) }
        }
        if !enable {
            if pendingMedia?.reference == ref && pendingMedia?.kind == kind { pendingMedia = nil }
            if kind == .preview {
                guard let displayID = output(for: ref), let id = previewActions.previewIDForDisplayID(displayID) else { return .init(.cancelled) }
                await previewActions.closePreview(id)
                return .init(.applied, message: String(localized: "Closed floating preview"))
            }
            if case .physical(let connection) = ref.target {
                let result = await runtime.detachLANWebViewConsumer(surfaceIdentity: .physicalConnection(connection))
                guard result.releasedLease != nil else { return .init(.cancelled) }
            } else {
                guard let displayID = output(for: ref) else { return .init(.cancelled) }
                await adapter.stopLANWebViewSharing(displayID: displayID, runtime: runtime)
            }
            adapter.stopIdleService(runtime: runtime)
            return .init(.applied, message: String(localized: "Stopped sharing and revoked access link"))
        }
        await runtime.refreshCatalogPermission(source: .capturePage)
        guard isCurrent(), item(for: ref) != nil else {
            if let retryID, pendingMedia?.retry.id == retryID { pendingMedia = nil }
            return .init(.cancelled)
        }
        guard runtime.currentCatalogSnapshot().hasScreenCapturePermission == true else {
            pendingMedia = PendingMediaRequest(
                retry: .init(id: retryID ?? UUID(), itemID: original.id), reference: ref, kind: kind
            )
            return .init(.needsPermission)
        }
        // Keep the retry cancellable across activation and asynchronous media acquisition.
        defer {
            if let retryID, pendingMedia?.retry.id == retryID { pendingMedia = nil }
        }
        if retryID == nil, pendingMedia?.reference == ref, pendingMedia?.kind == kind { pendingMedia = nil }
        showsPermissionGuide = false
        var current = ref
        if !original.isEnabled {
            let activation = try await setRunning(ref, true, origin)
            guard activation.status == .applied else { return activation }
            guard let live = presentation.items.first(where: { $0.reference.target == ref.target && $0.isEnabled }) else {
                return .init(.cancelled)
            }
            current = live.reference
        }
        guard isCurrent(), let id = output(for: current) else { return .init(.cancelled) }
        if kind == .sharing, sharing.isDisplaySharing(displayID: id) { return .init(.applied) }
        if shareableDisplay(id) == nil { _ = await runtime.forceRefreshCatalog(source: .capturePage) }
        guard isCurrent(), output(for: current) == id else { return .init(.cancelled) }
        guard let display = shareableDisplay(id) else {
            return .init(.failed, message: kind == .preview ? String(localized: "Display is not available for preview.")
                         : String(localized: "Display is not available for sharing."))
        }
        if kind == .preview {
            let metadata = CapturePreviewDisplayMetadata(
                displayName: original.name, resolutionText: original.logicalResolutionText, isVirtualDisplay: original.kind.isVirtual
            )
            guard case .started(let previewID) = try await previewActions.startPreview(display, metadata) else {
                return .init(.cancelled)
            }
            guard isCurrent(), output(for: current) == id else {
                await previewActions.closePreview(previewID)
                return .init(.cancelled)
            }
            openPreview(previewID)
        } else {
            if let failure = await adapter.ensureSharingService(runtime: runtime) {
                return .init(.failed, message: failure.userMessage)
            }
            guard isCurrent(), output(for: current) == id, let actual = shareableDisplay(id) else { return .init(.cancelled) }
            acquiringShares.insert(requestID)
            defer { acquiringShares.remove(requestID) }
            guard case .started(let leaseID) = try await adapter.beginLANWebViewSharing(display: actual, runtime: runtime) else {
                return .init(.cancelled)
            }
            guard isCurrent(), output(for: current) == id else {
                _ = await runtime.detachLANWebViewConsumer(leaseID: leaseID)
                return .init(.cancelled)
            }
            let resolution = shareResolution(for: current)
            onShareStarted?(id, resolution)
            if case .success(let address) = resolution {
                copyLink(address.absoluteString)
                return .init(.applied, message: String(localized: "Sharing started and link copied"))
            }
        }
        return .init(.applied)
    }

    private func shareableDisplay(_ id: CGDirectDisplayID) -> SCDisplay? {
        environment.capture.displayCatalogState.activeShareableDisplays?.first { $0.displayID == id }
    }
}
