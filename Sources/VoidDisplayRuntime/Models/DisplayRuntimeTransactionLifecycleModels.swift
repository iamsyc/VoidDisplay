import Foundation

package nonisolated struct DisplayRuntimeVirtualDisplayLifecycleCommandRequest: Codable, Equatable, Sendable {
    package let configID: UUID
    package let targetPreDisplayID: DisplayRuntimeDisplayID?

    package init(
        configID: UUID,
        targetPreDisplayID: DisplayRuntimeDisplayID?
    ) {
        self.configID = configID
        self.targetPreDisplayID = targetPreDisplayID
    }
}

package nonisolated struct DisplayRuntimeUpdatePlanChanged: Error {
    package init() {}
}

package nonisolated enum DisplayRuntimeVirtualDisplayUpdatePlan: Codable, Hashable, Sendable {
    case unchanged
    case updateModes
    case replaceHost
}

package nonisolated struct DisplayRuntimeVirtualDisplayLifecycleCommandResult: Codable, Equatable, Sendable {
    package let configID: UUID
    package let isRunning: Bool
    package let preDisplayID: DisplayRuntimeDisplayID?
    package let postDisplayID: DisplayRuntimeDisplayID?

    package init(
        configID: UUID,
        isRunning: Bool,
        preDisplayID: DisplayRuntimeDisplayID?,
        postDisplayID: DisplayRuntimeDisplayID?
    ) {
        self.configID = configID
        self.isRunning = isRunning
        self.preDisplayID = preDisplayID
        self.postDisplayID = postDisplayID
    }
}
