package nonisolated struct ExternalHiDPILogicalScale: Codable, Equatable, Hashable, Sendable {
    package let logicalWidth: Int
    package let logicalHeight: Int

    package init(logicalWidth: Int, logicalHeight: Int) {
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
    }

    package static let recommendedScales: [Self] = [
        .init(logicalWidth: 1920, logicalHeight: 1080),
        .init(logicalWidth: 1600, logicalHeight: 900),
        .init(logicalWidth: 1440, logicalHeight: 810)
    ]

    package var backingPixelWidth: Int { logicalWidth * 2 }
    package var backingPixelHeight: Int { logicalHeight * 2 }
    package var label: String { "\(logicalWidth) × \(logicalHeight)" }
    package var backingLabel: String { "\(backingPixelWidth) × \(backingPixelHeight)" }
}

package nonisolated struct ExternalDisplayEnhancementProfile: Codable, Equatable, Sendable {
    package let fingerprint: String
    package var isEnabled: Bool
    package var preferredScale: ExternalHiDPILogicalScale
    package var rememberOnReconnect: Bool

    package init(fingerprint: String, isEnabled: Bool, preferredScale: ExternalHiDPILogicalScale, rememberOnReconnect: Bool) {
        self.fingerprint = fingerprint
        self.isEnabled = isEnabled
        self.preferredScale = preferredScale
        self.rememberOnReconnect = rememberOnReconnect
    }
}
