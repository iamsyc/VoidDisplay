import Foundation
import VoidDisplayInterface
import VoidDisplayRuntime

extension DisplaySurface {
    var isManagedOutputRunning: Bool {
        guard currentDisplayID != nil, let managedVirtualDisplay else { return false }
        return managedVirtualDisplay.isRunning || managedVirtualDisplay.isLiveRuntime
    }
}

/// A single projection of the current lease, lifecycle and failure state, shared by every layout.
struct DisplayActivityPresentation: Equatable {
    let isRunning: Bool
    let isStarting: Bool
    let isPreviewing: Bool
    let isSharing: Bool
    let isPreviewStarting: Bool
    let isWebViewStarting: Bool
    let viewerCount: Int
    let statusLabel: String
    let previewLabel: String
    let sharingLabel: String
    let unavailableReason: String?

    var accessibilitySummary: String {
        var labels = [
            statusLabel,
            "\(String(localized: "Preview")): \(previewLabel)",
            "\(String(localized: "Web Sharing")): \(sharingLabel)"
        ]
        if isSharing { labels.append(SharingConnectionText.status(viewerCount)) }
        if let unavailableReason, unavailableReason != statusLabel { labels.append(unavailableReason) }
        return labels.joined(separator: ", ")
    }

    init(surface: DisplaySurface?, snapshot: DisplayRuntimeSnapshot) {
        let identity = surface?.identity
        let leases = snapshot.consumerLeases.filter { $0.surfaceIdentity == identity }
        let aggregate = snapshot.aggregatedDemands.first { $0.surfaceIdentity == identity }
        let effective = snapshot.effectiveCaptureIntents.last { $0.intent.surfaceIdentity == identity }
        let requested = Set((aggregate?.consumerKinds ?? []) + (effective?.intent.aggregateDemand?.consumerKinds ?? []))
        let preview = leases.filter { $0.kind == .preview }
        let sharing = leases.filter { $0.kind == .lanWebView }
        isPreviewing = requested.contains(.preview) || preview.contains { $0.state.contributesDemand }
        isSharing = requested.contains(.lanWebView) || sharing.contains { $0.state.contributesDemand }
        isPreviewStarting = preview.contains { $0.state == .attaching || $0.state == .restarting }
            || surface?.capture?.isStarting == true
        isWebViewStarting = sharing.contains { $0.state == .attaching || $0.state == .restarting }
            || surface?.sharing?.isStarting == true
        viewerCount = max(surface?.sharing?.viewerCount ?? 0, aggregate?.activeViewerCount ?? 0)
        previewLabel = Self.consumerLabel(preview, active: isPreviewing, label: String(localized: "Previewing"))
        sharingLabel = Self.consumerLabel(sharing, active: isSharing, label: String(localized: "Sharing"))
        let state = surface?.managedVirtualDisplay
        isRunning = surface?.isManagedOutputRunning == true
        isStarting = state.map { Self.hasActiveVirtualDisplayAttempt(configID: $0.configID, snapshot: snapshot) } ?? false
        let failure = state.flatMap { Self.virtualDisplayFailureReason(state: $0, snapshot: snapshot) }
        if let state, state.restoreOnLogin == nil {
            statusLabel = String(localized: "Configuration Missing")
        } else if isStarting {
            statusLabel = String(localized: "Starting")
        } else if isRunning {
            statusLabel = String(localized: "Running")
        } else if failure != nil {
            statusLabel = String(localized: "Startup Failed")
        } else {
            statusLabel = String(localized: "Not Running")
        }
        if leases.contains(where: { $0.lastFailureCode != nil }) || effective?.lastFailureCode != nil
            || effective?.intent.lastFailureCode != nil || effective?.lastApplyResult?.failureCode != nil {
            unavailableReason = String(localized: "Failed")
        } else if failure != nil, !isStarting {
            unavailableReason = String(localized: "Startup Failed")
        } else if snapshot.sharing.lifecycle.phase == .failed, surface?.sharing != nil,
                  snapshot.sharing.lifecycle.failureReason != nil {
            unavailableReason = String(localized: "Failed")
        } else {
            unavailableReason = nil
        }
    }

    private static func consumerLabel(
        _ leases: [DisplayRuntimeConsumerLeaseSnapshot], active: Bool, label: String
    ) -> String {
        if leases.contains(where: { $0.state == .failed }) { return String(localized: "Failed") }
        if leases.contains(where: { $0.state == .restarting }) { return String(localized: "Restarting") }
        if leases.contains(where: { $0.state == .draining }) { return String(localized: "Draining") }
        return active ? label : String(localized: "Off")
    }

    private static func virtualDisplayFailureReason(
        state: DisplayRuntimeManagedVirtualDisplaySurfaceState,
        snapshot: DisplayRuntimeSnapshot
    ) -> String? {
        if state.isRunning || state.isLiveRuntime {
            return nil
        }
        if let trace = latestVirtualDisplayLifecycleTrace(configID: state.configID, snapshot: snapshot) {
            guard trace.status == .failed else { return nil }
            return trace.failure?.reason
                ?? trace.startupRestoreCommandResult?.failureReason
                ?? "virtual_display_transaction_failed"
        }
        return state.hasRestoreFailure ? "virtual_display_restore_failed" : nil
    }

    private static func hasActiveVirtualDisplayAttempt(
        configID: UUID,
        snapshot: DisplayRuntimeSnapshot
    ) -> Bool {
        snapshot.transactions.activeTransactions.contains { trace in
            guard trace.status == .active else { return false }
            switch trace.kind {
            case .virtualDisplayStartupRestore:
                return trace.startupRestoreIntent?.configID == configID
                    || trace.startupRestoreCommandResult?.configID == configID
                    || trace.affectedSurfaces.contains { $0.identity == .managedVirtualDisplay(configID: configID) }
            case .virtualDisplayRebuild, .virtualDisplayEnable:
                return trace.targetConfigID == configID
                    || trace.affectedSurfaces.contains { $0.identity == .managedVirtualDisplay(configID: configID) }
            case .virtualDisplayEditRebuild:
                return trace.targetConfigID == configID
                    || trace.affectedSurfaces.contains { $0.identity == .managedVirtualDisplay(configID: configID) }
            case .virtualDisplayDisable, .virtualDisplayCreate, .virtualDisplayDelete, .setPrimary, .switchMode, .externalEnhancement:
                return false
            }
        }
    }

    private static func latestVirtualDisplayLifecycleTrace(
        configID: UUID,
        snapshot: DisplayRuntimeSnapshot
    ) -> DisplayRuntimeTransactionTrace? {
        snapshot.transactions.recentTransactions.first { trace in
            switch trace.kind {
            case .virtualDisplayStartupRestore:
                return trace.startupRestoreCommandResult?.configID == configID
                    || trace.startupRestoreIntent?.configID == configID
                    || trace.affectedSurfaces.contains {
                        $0.identity == .managedVirtualDisplay(configID: configID)
                    }
            case .virtualDisplayRebuild, .virtualDisplayEnable, .virtualDisplayEditRebuild:
                return trace.targetConfigID == configID
                    || trace.affectedSurfaces.contains {
                        $0.identity == .managedVirtualDisplay(configID: configID)
                    }
            case .virtualDisplayDisable:
                return trace.targetConfigID == configID
                    && (trace.status == .completed || trace.status == .completedWithRecoveryFailures)
            case .virtualDisplayCreate, .virtualDisplayDelete, .setPrimary, .switchMode, .externalEnhancement:
                return false
            }
        }
    }
}
