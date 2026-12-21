import Foundation

/// A command resolves an independent display at execution time, or addresses exactly one physical connection.
package nonisolated enum DisplayRuntimePrimaryTarget: Codable, Equatable, Hashable, Sendable {
    case independent(UUID)
    case physical(UUID)
}

/// Only a reliable hardware identity may survive a physical disconnect.
package nonisolated enum DisplayRuntimePreferredPrimary: Codable, Equatable, Sendable {
    case independent(UUID)
    case physical(String)
}

package nonisolated enum DisplayRuntimePrimaryFailure: String, Codable, Equatable, Sendable {
    case unavailable
    case systemRejected
    case readbackMismatch
    case persistenceFailed
}

package nonisolated struct DisplayRuntimePrimaryResult: Codable, Equatable, Sendable {
    package let failure: DisplayRuntimePrimaryFailure?
    package let compensation: DisplayRuntimeCompensationStatus
    package let actual: DisplayRuntimePrimaryTarget?
    package let persistence: DisplayRuntimePersistenceOutcome
    package var succeeded: Bool { failure == nil }

    package init(
        failure: DisplayRuntimePrimaryFailure? = nil,
        compensation: DisplayRuntimeCompensationStatus = .notRequired,
        actual: DisplayRuntimePrimaryTarget? = nil,
        persistence: DisplayRuntimePersistenceOutcome = .notAttempted
    ) {
        self.failure = failure
        self.compensation = compensation
        self.actual = actual
        self.persistence = persistence
    }
}
