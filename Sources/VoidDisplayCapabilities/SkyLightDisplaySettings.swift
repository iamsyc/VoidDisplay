import CoreGraphics
import Foundation

package enum SkyLightModelError: Error, Equatable {
    case unavailable(String)
    case rejected(String)
}

/// A SkyLight mode describes points and backing pixels independently. These values never
/// enter the CG host protocol, which expands a desktop mode into 1× and 2× candidates.
package struct SkyLightDisplayMode: Equatable, Sendable {
    package let sizeInPixels: VirtualDisplaySize
    package let sizeInPoints: VirtualDisplaySize
    package let refreshRate: Float
    package var eotf: UInt
    package var options: UInt
    package var refreshDeadline: TimeInterval

    package init(
        sizeInPixels: VirtualDisplaySize, sizeInPoints: VirtualDisplaySize, refreshRate: Float,
        eotf: UInt = 0, options: UInt = 0, refreshDeadline: TimeInterval = 0
    ) throws {
        // Validate before either dictionary parsing or display creation. The mode's dimensions
        // are immutable, so native, preferred and optional entries share the same invariant.
        guard sizeInPoints.width > 0, sizeInPoints.height > 0,
              Self.windowScaleRange.contains(Double(sizeInPixels.width) / Double(sizeInPoints.width)),
              UInt64(sizeInPixels.width) * UInt64(sizeInPoints.height) == UInt64(sizeInPixels.height) * UInt64(sizeInPoints.width),
              refreshRate.isFinite, refreshRate >= 24 else {
            throw SkyLightModelError.rejected("Invalid point size, pixel size or refresh rate")
        }
        self.sizeInPixels = sizeInPixels
        self.sizeInPoints = sizeInPoints
        self.refreshRate = refreshRate
        self.eotf = eotf
        self.options = options
        self.refreshDeadline = refreshDeadline
    }

    /// Use exact integer pixel dimensions for both axes. A fractional pixel would change
    /// the requested point geometry when the server derives both dimensions from the width.
    package init(sizeInPoints points: VirtualDisplaySize, scale: Double, refreshRate: Float) throws {
        func pixels(_ length: UInt32) throws -> UInt32 {
            let value = Double(length) * scale
            guard let result = UInt32(exactly: value.rounded()), result > 0,
                  abs(value.rounded() - value) <= value.ulp else {
                throw SkyLightModelError.rejected("Scale requires integral pixel dimensions")
            }
            return result
        }
        guard Self.windowScaleRange.contains(scale) else {
            throw SkyLightModelError.rejected("Scale outside supported range")
        }
        let size = try VirtualDisplaySize(width: pixels(points.width), height: pixels(points.height))
        try self.init(sizeInPixels: size, sizeInPoints: points, refreshRate: refreshRate)
    }

    /// SLSTransactionSetWindowResolution can abort other apps below 1×. Applies to in-memory models too.
    package static let windowScaleRange: ClosedRange<Double> = 1...4
}

/// The preferred mode can differ from the native mode. Other choices belong in optionalModes.
/// This in-memory representation alone cannot select or activate a display mode.
package struct SkyLightDisplaySettings: Equatable, Sendable {
    package let nativeMode: SkyLightDisplayMode
    package let preferredMode: SkyLightDisplayMode
    package let optionalModes: [SkyLightDisplayMode]
    /// SkyLight bit mask. CG's rotation request maps to 7 when enabled and 0 otherwise.
    package let rotations: UInt

    package init(
        nativeMode: SkyLightDisplayMode, preferredMode: SkyLightDisplayMode,
        optionalModes: [SkyLightDisplayMode] = [], rotations: UInt = 0
    ) {
        self.nativeMode = nativeMode
        self.preferredMode = preferredMode
        self.optionalModes = optionalModes
        self.rotations = rotations
    }
}

/// Device configuration. Its options belong to the
/// whole device, independently of the options on each SkyLightDisplayMode.
package struct SkyLightDisplayConfiguration: Sendable {
    package let name: String
    package let vendorID: UInt
    package let productID: UInt
    package let serialNumber: UInt
    package let sizeInMillimeters: CGSize
    package let maximumSizeInPixels: VirtualDisplaySize
    package let chromaticities: VirtualDisplayChromaticities
    package var type: UInt = 0
    package var subtype: UInt = 0
    package var uti: String?
    package var options: UInt = 0

    package init(
        name: String, vendorID: UInt, productID: UInt, serialNumber: UInt, sizeInMillimeters: CGSize,
        maximumSizeInPixels: VirtualDisplaySize, chromaticities: VirtualDisplayChromaticities
    ) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.sizeInMillimeters = sizeInMillimeters
        self.maximumSizeInPixels = maximumSizeInPixels
        self.chromaticities = chromaticities
    }
}
