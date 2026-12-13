import Foundation
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

enum DisplayChangeFeedback: Equatable {
    case none
    case applied
    case restored
    case failed
    case recoveryFailed

    init(_ result: DisplayRuntimeChangeResult) {
        switch result.status {
        case .applied: self = .applied
        case .failed: self = .failed
        case .cancelled: self = .none
        case .restored: self = .restored
        case .recoveryFailed: self = .recoveryFailed
        }
    }

    init(_ interruption: VirtualDisplayInterruption) {
        switch interruption {
        case .cancelled, .awaitingConfirmation: self = .none
        case .restored: self = .restored
        case .recoveryFailed: self = .recoveryFailed
        }
    }

    init(_ status: DisplayRuntimeTransactionStatus?) {
        switch status {
        case .completed: self = .applied
        case .completedWithRecoveryFailures, .recoveryFailed: self = .recoveryFailed
        case .failed: self = .failed
        case .restored: self = .restored
        case .active, .awaitingConfirmation, .cancelled, nil: self = .none
        }
    }

    var message: String? {
        switch self {
        case .none, .applied: nil
        case .restored:
            String(localized: "Reverted previous display setting")
        case .failed:
            String(localized: "Could not apply the display change. Check the display connection and try again.")
        case .recoveryFailed:
            String(localized: "Some display settings or sessions could not be restored. Check the display connection and review Runtime Diagnostics before retrying.")
        }
    }
}
