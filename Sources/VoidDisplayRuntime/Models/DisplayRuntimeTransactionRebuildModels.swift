import Foundation

package nonisolated struct DisplayRuntimeVirtualDisplayRebuildRequest: Codable, Equatable, Sendable {
    package let transactionID: DisplayRuntimeTransactionID
    package let configID: UUID
    package let source: DisplayRuntimeTransactionSource

    package init(
        transactionID: DisplayRuntimeTransactionID = DisplayRuntimeTransactionID(),
        configID: UUID,
        source: DisplayRuntimeTransactionSource
    ) {
        self.transactionID = transactionID
        self.configID = configID
        self.source = source
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayRebuildCommandResult: Codable, Equatable, Sendable {
    package let configID: UUID
    package let preDisplayID: DisplayRuntimeDisplayID?
    package let postDisplayID: DisplayRuntimeDisplayID?

    package init(
        configID: UUID,
        preDisplayID: DisplayRuntimeDisplayID?,
        postDisplayID: DisplayRuntimeDisplayID?
    ) {
        self.configID = configID
        self.preDisplayID = preDisplayID
        self.postDisplayID = postDisplayID
    }
}

package nonisolated struct DisplayRuntimeVirtualDisplayRebuildTransactionResult: Codable, Equatable, Sendable {
    package let transactionID: DisplayRuntimeTransactionID
    package let kind: DisplayRuntimeTransactionKind
    package let status: DisplayRuntimeTransactionStatus
    package let virtualDisplayCommandSucceeded: Bool
    package var hasRecoveryFailures: Bool { status == .completedWithRecoveryFailures || status == .recoveryFailed }
    package let isRunning: Bool?

    package init(
        transactionID: DisplayRuntimeTransactionID,
        kind: DisplayRuntimeTransactionKind = .virtualDisplayRebuild,
        status: DisplayRuntimeTransactionStatus,
        virtualDisplayCommandSucceeded: Bool,
        isRunning: Bool? = nil
    ) {
        self.transactionID = transactionID
        self.kind = kind
        self.status = status
        self.virtualDisplayCommandSucceeded = virtualDisplayCommandSucceeded
        self.isRunning = isRunning
    }
}
