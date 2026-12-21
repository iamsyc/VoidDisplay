import Foundation

struct DisplayRuntimeExecutorError: LocalizedError {
    enum Operation: Equatable {
        case rebuild
        case setRunning(Bool)
        case editAndRebuild
        case create
        case delete
    }

    let operation: Operation
    let reason: String
    let underlyingError: (any Error)?

    init(operation: Operation, reason: String, underlyingError: (any Error)? = nil) {
        self.operation = operation
        self.reason = reason
        self.underlyingError = underlyingError
    }

    var errorDescription: String? {
        switch operation {
        case .create:
            String(localized: "Create failed.")
        case .delete:
            String(localized: "Delete failed.")
        case .setRunning(let enabled):
            enabled ? String(localized: "Enable failed.") : String(localized: "Disable failed.")
        case .rebuild, .editAndRebuild:
            String(localized: "Failed to rebuild virtual display.")
        }
    }
}

/// The request reached persistence. Its UUID lets the caller distinguish retained data from a successful rollback.
struct DisplayCreationFailure: LocalizedError {
    let configID: UUID
    let recoveryFailed: Bool
    let errorDescription: String?
}
