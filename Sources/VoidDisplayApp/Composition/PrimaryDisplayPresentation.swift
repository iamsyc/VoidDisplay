import Foundation
import VoidDisplayFoundation
import VoidDisplayInterface
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

/// The system's current output and the user's preference may temporarily differ.
extension DisplayTarget {
    var runtimeTarget: DisplayRuntimePrimaryTarget {
        switch self {
        case .independent(let id): .independent(id)
        case .physical(let id): .physical(id)
        }
    }
}

extension PrimaryDisplayPresentation {
    package init(independent id: UUID, snapshot: DisplayRuntimeSnapshot) {
        let target = DisplayTarget.independent(id)
        let isCurrent = snapshot.surfaces.contains {
            $0.identity == .managedVirtualDisplay(configID: id) && $0.isManagedOutputRunning && $0.catalog?.isMain == true
        }
        let isPreferred = snapshot.virtualDisplay.preferredPrimary == .independent(id)
        let isSessionOnly = false
        self.init(target: target, isCurrent: isCurrent, isPreferred: isPreferred,
                  canSelect: snapshot.canSelectPrimary(target.runtimeTarget) && !(isCurrent && isPreferred),
                  isSessionOnly: isSessionOnly)
    }

    package init(physical: PhysicalDisplaySnapshot, snapshot: DisplayRuntimeSnapshot) {
        let target = DisplayTarget.physical(physical.connectionID)
        let output = snapshot.output(for: physical)
        let isCurrent = physical.isMain || (physical.mirrorsDisplayID != nil && output?.catalog?.isMain == true)
        let isPreferred = physical.preferenceKey.map { snapshot.virtualDisplay.preferredPrimary == .physical($0) } ?? false
        let isSessionOnly = physical.preferenceKey == nil
        self.init(target: target, isCurrent: isCurrent, isPreferred: isPreferred,
                  canSelect: output != nil && snapshot.canSelectPrimary(target.runtimeTarget) && !(isCurrent && isPreferred),
                  isSessionOnly: isSessionOnly)
    }
}

@MainActor
enum PrimaryDisplayAction {
    static func failureAlert(for result: DisplayRuntimePrimaryResult) -> UserFacingAlertState? {
        guard let failure = result.failure else { return nil }
        var message: String = switch failure {
        case .unavailable: String(localized: "This display is no longer available. Check its connection and try again.")
        case .systemRejected: String(localized: "macOS rejected the primary display change.")
        case .readbackMismatch: String(localized: "macOS reported a different display layout than requested.")
        case .persistenceFailed: String(localized: "Could not save the primary display preference.")
        }
        if result.compensation == .degraded {
            message += " " + String(localized: "The previous layout could not be fully restored. Check Displays in System Settings.")
        } else if result.compensation == .completed {
            message += " " + String(localized: "The previous display layout was restored.")
        }
        return UserFacingAlertState(title: String(localized: "Set Primary Failed"), message: message)
    }
}
