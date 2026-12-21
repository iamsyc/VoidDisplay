/// Physical pixel envelope shared by creation, persistence and runtime descriptors.
package enum VirtualDisplayModeBounds {
    package static let maxPixelWidth = 8_192
    package static let maxPixelHeight = 8_192
    package static let maxPixelCount: UInt64 = 67_108_864

    package enum ValidationError: String, Error {
        case noModes = "at least one resolution mode is required"
        case invalidDimensions = "resolution dimensions must be greater than 0"
        case invalidRefreshRate = "refresh rate must be finite and greater than 0"
        case dimensionsExceeded = "maximum pixel dimensions exceed the supported limit"
        case pixelCountExceeded = "maximum pixel count exceeds the supported limit"
    }

    package static func canDouble(width: Int, height: Int) -> Bool {
        width <= maxPixelWidth / 2 && height <= maxPixelHeight / 2
    }

    package static func resolve(_ modes: [VirtualDisplayRuntimeMode], automaticHiDPI: Bool = false) throws(ValidationError) -> (width: UInt32, height: UInt32) {
        guard !modes.isEmpty else { throw .noModes }
        var width = 0
        var height = 0
        for mode in modes {
            guard mode.width > 0, mode.height > 0 else { throw .invalidDimensions }
            guard mode.refreshRate.isFinite, mode.refreshRate > 0 else { throw .invalidRefreshRate }
            let double = automaticHiDPI ? canDouble(width: mode.width, height: mode.height) : mode.isHiDPI
            let scale = double ? 2 : 1
            guard mode.width <= maxPixelWidth / scale,
                  mode.height <= maxPixelHeight / scale else { throw .dimensionsExceeded }
            width = max(width, mode.width * scale)
            height = max(height, mode.height * scale)
        }
        guard UInt64(width) * UInt64(height) <= maxPixelCount else { throw .pixelCountExceeded }
        return (UInt32(width), UInt32(height))
    }
}
