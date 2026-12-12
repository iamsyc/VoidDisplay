import CoreGraphics
import Foundation

package enum VirtualDisplayColorMode: String, Codable, CaseIterable, Sendable {
    case sRGB, displayP3, hdr, referenceHDR

    package var isHDR: Bool { self == .hdr || self == .referenceHDR }
}

package struct VirtualDisplaySize: Equatable, Codable, Sendable {
    package let width: UInt32
    package let height: UInt32

    package init(width: UInt32, height: UInt32) {
        self.width = width
        self.height = height
    }

    /// Call on the immutable pixel limit, not on the current desktop dimensions.
    package func supportsAutomaticHiDPI(physicalSize: CGSize) -> Bool {
        let diagonalInches = hypot(physicalSize.width, physicalSize.height) / 25.4
        return hypot(Double(width), Double(height)) > 160 * diagonalInches
    }
}

/// The requested desktop dimensions are in points. HiDPI requests a 2× backing surface.
package struct VirtualDisplayRuntimeMode: Equatable, Codable, Sendable {
    package let width: Int
    package let height: Int
    package let refreshRate: Double
    package let isHiDPI: Bool

    package init(width: Int, height: Int, refreshRate: Double, isHiDPI: Bool) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.isHiDPI = isHiDPI
    }
}

/// Input to the VoidDisplay host. Constructing this value never changes display topology.
package struct VirtualDisplayRuntimeDescriptor: Equatable, Codable, Sendable {
    package let name: String
    package let serialNumber: UInt32
    package let physicalSize: CGSize
    package let maximumPixelDimensions: VirtualDisplaySize
    package let modes: [VirtualDisplayRuntimeMode]
    package let colorMode: VirtualDisplayColorMode
    package let automaticHiDPI: Bool
    package let timing: VirtualDisplayTiming
    package let displayInfo: VirtualDisplayInfo

    package init(
        name: String,
        serialNumber: UInt32,
        physicalSize: CGSize,
        maximumPixelDimensions: VirtualDisplaySize,
        modes: [VirtualDisplayRuntimeMode],
        colorMode: VirtualDisplayColorMode = .sRGB,
        automaticHiDPI: Bool = false,
        timing: VirtualDisplayTiming = .init(),
        displayInfo: VirtualDisplayInfo = .init()
    ) {
        self.name = name
        self.serialNumber = serialNumber
        self.physicalSize = physicalSize
        self.maximumPixelDimensions = maximumPixelDimensions
        self.modes = modes
        self.colorMode = colorMode
        self.automaticHiDPI = automaticHiDPI
        self.timing = timing
        self.displayInfo = displayInfo
    }

    package func canUpdateModes(to next: Self) -> Bool {
        guard name == next.name, serialNumber == next.serialNumber, physicalSize == next.physicalSize,
              colorMode == next.colorMode, displayInfo == next.displayInfo else { return false }
        // Auto derives the scale from the immutable pixel envelope, even after a mode update.
        if next.automaticHiDPI { return maximumPixelDimensions == next.maximumPixelDimensions }
        return next.maximumPixelDimensions.width <= maximumPixelDimensions.width &&
            next.maximumPixelDimensions.height <= maximumPixelDimensions.height
    }
}
