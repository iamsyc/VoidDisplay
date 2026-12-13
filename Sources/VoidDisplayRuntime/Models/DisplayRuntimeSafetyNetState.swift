import Foundation

package nonisolated struct DisplayRuntimeRemovalConfirmation: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let configID: UUID
    package let kind: DisplayRuntimeTransactionKind
    package let generation: UInt64
    package let source: DisplayRuntimeTransactionSource
    package let displayID: DisplayRuntimeDisplayID
}

package nonisolated struct DisplayRuntimeSafetyNetState: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let target: DisplayRuntimePrimaryTarget
    package let kind: DisplayRuntimeTransactionKind
    package var phase: DisplayRuntimeTransactionPhase
    package var remainingSeconds: Int
    package let totalSeconds: Int
}

package nonisolated enum DisplayRuntimeChange: Codable, Equatable, Sendable {
    case mode(configID: UUID, generation: UInt64, mode: DisplayRuntimeVirtualDisplayMode)
    case enhance(connectionID: UUID, width: Int, height: Int)
    case disableEnhancement(connectionID: UUID)
    case remember(connectionID: UUID, enabled: Bool)
    case reconnect(connectionID: UUID)

    package var target: DisplayRuntimePrimaryTarget {
        switch self {
        case .mode(let id, _, _): .independent(id)
        case .enhance(let id, _, _), .disableEnhancement(let id), .remember(let id, _), .reconnect(let id):
            .physical(id)
        }
    }

    var kind: DisplayRuntimeTransactionKind {
        if case .mode = self { return .switchMode }
        return .externalEnhancement
    }

    var requiresTrial: Bool {
        switch self {
        case .mode, .enhance: true
        case .disableEnhancement, .remember, .reconnect: false
        }
    }
}

package nonisolated enum DisplayRuntimeChangeStatus: String, Codable, Equatable, Sendable {
    case applied
    case restored
    case cancelled
    case failed
    case recoveryFailed

    var transactionStatus: DisplayRuntimeTransactionStatus {
        switch self {
        case .applied: .completed
        case .restored: .restored
        case .cancelled: .cancelled
        case .failed: .failed
        case .recoveryFailed: .recoveryFailed
        }
    }
}

package nonisolated struct DisplayRuntimeChangeResult: Codable, Equatable, Sendable {
    package let status: DisplayRuntimeChangeStatus
    package let reason: String?
    package let unrestored: [String]

    package init(status: DisplayRuntimeChangeStatus, reason: String? = nil, unrestored: [String] = []) {
        self.status = status
        self.reason = reason
        self.unrestored = unrestored
    }
}

struct DisplayRuntimeTrialClock: Sendable {
    let now: @MainActor @Sendable () -> ContinuousClock.Instant
    let sleepUntil: @MainActor @Sendable (ContinuousClock.Instant) async throws -> Void

    static let continuous = Self(
        now: { .now }, sleepUntil: { try await ContinuousClock().sleep(until: $0) }
    )
}
