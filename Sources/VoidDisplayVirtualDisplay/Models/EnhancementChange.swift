import Foundation

package enum EnhancementChange: Equatable, Sendable {
    case enhance(connectionID: UUID, width: Int, height: Int)
    case disableEnhancement(connectionID: UUID)
    case remember(connectionID: UUID, enabled: Bool)
    case reconnect(connectionID: UUID)

    var connectionID: UUID {
        switch self {
        case .enhance(let id, _, _), .disableEnhancement(let id), .remember(let id, _), .reconnect(let id): id
        }
    }
}

package struct EnhancementResult: Equatable, Sendable {
    package enum Status: Sendable { case applied, restored, cancelled, failed, recoveryFailed }
    package let status: Status
    package let reason: String?
    package let unrestored: [String]

    package init(status: Status, reason: String? = nil, unrestored: [String] = []) {
        self.status = status
        self.reason = reason
        self.unrestored = unrestored
    }
}

extension ExternalHiDPILogicalScale {
    var isValid: Bool {
        DisplayModePolicy.allows(
            [.init(width: logicalWidth, height: logicalHeight, refreshRate: 60, enableHiDPI: true)],
            rendering: .init(), physicalSize: .zero
        )
    }
}
