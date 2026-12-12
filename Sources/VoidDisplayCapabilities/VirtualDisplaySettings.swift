import CoreGraphics
import Foundation

/// Mutable CG settings. A rotation request advertises support and does not set a display angle.
package struct VirtualDisplayTiming: Codable, Equatable, Sendable {
    package enum Rotation: UInt32, Codable, Sendable {
        case disabled = 0
        case allowed = 1
    }

    package let rotation: Rotation
    /// Seconds. Zero leaves the compositor at its default. The observed upper limit is 1/60 s.
    package let refreshDeadline: TimeInterval

    package init(rotation: Rotation = .disabled, refreshDeadline: TimeInterval = 0) {
        self.rotation = rotation
        self.refreshDeadline = refreshDeadline
    }
}

/// These values belong to the creation descriptor. CoreDisplay can filter them before publication.
package struct VirtualDisplayInfo: Codable, Equatable, Sendable {
    package let manufactureYear: UInt16?
    package let manufactureWeek: UInt8?

    package init(manufactureYear: UInt16? = nil, manufactureWeek: UInt8? = nil) {
        self.manufactureYear = manufactureYear
        self.manufactureWeek = manufactureWeek
    }
}

/// CIE xy coordinates. Both CG and SkyLight use the same primaries and white point.
package struct VirtualDisplayChromaticities: Equatable, Sendable {
    package let red: CGPoint
    package let green: CGPoint
    package let blue: CGPoint
    package let white: CGPoint

    package init(red: CGPoint, green: CGPoint, blue: CGPoint, white: CGPoint) {
        self.red = red
        self.green = green
        self.blue = blue
        self.white = white
    }

    package static let displayP3 = Self(
        red: CGPoint(x: 0.680, y: 0.320), green: CGPoint(x: 0.265, y: 0.690),
        blue: CGPoint(x: 0.150, y: 0.060), white: CGPoint(x: 0.3127, y: 0.3290)
    )
}
