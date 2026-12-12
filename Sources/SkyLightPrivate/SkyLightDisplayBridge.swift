import CoreGraphics
import Foundation
import VoidDisplayCapabilities

extension SkyLightDisplayMode {
    /// Ask the current OS to construct and re-export just the mode, without creating a display.
    package func systemRepresentation() throws -> [String: Any] {
        try SkyLightModel.mode.readBack(dictionaryRepresentation)
    }

    /// Input for SLVirtualDisplayMode. A system round trip can discard the deadline.
    package var dictionaryRepresentation: [String: Any] {
        [
            "SLVirtualDisplayModeSizeInPixels": sizeInPixels.dimensions,
            "SLVirtualDisplayModeSizeInPoints": sizeInPoints.dimensions,
            "SLVirtualDisplayModeRefreshRate": refreshRate,
            "SLVirtualDisplayModeEOTF": eotf,
            "SLVirtualDisplayModeOptions": options,
            "SLVirtualDisplayModeRefreshDeadline": refreshDeadline
        ]
    }
}

extension SkyLightDisplaySettings {
    /// Read the settings accepted by the OS in memory. WindowServer is never asked to apply them.
    package func systemRepresentation() throws -> [String: Any] {
        try SkyLightModel.settings.readBack(dictionaryRepresentation)
    }

    package var dictionaryRepresentation: [String: Any] {
        var modes = [nativeMode]
        if nativeMode != preferredMode { modes.append(preferredMode) }
        let preferredIndex = modes.count - 1
        modes.append(contentsOf: optionalModes)
        return [
            "SLVirtualDisplayModes": modes.map(\.dictionaryRepresentation),
            "SLVirtualDisplayNativeMode": 0,
            "SLVirtualDisplayPreferredMode": preferredIndex,
            "SLVirtualDisplayRotations": rotations
        ]
    }
}

extension SkyLightDisplayConfiguration {
    /// Read the device configuration accepted by the OS in memory.
    package func systemRepresentation() throws -> [String: Any] {
        try SkyLightModel.configuration.readBack(dictionaryRepresentation)
    }

    package var dictionaryRepresentation: [String: Any] {
        func xy(_ point: CGPoint) -> [String: Float] { ["X": Float(point.x), "Y": Float(point.y)] }
        var result: [String: Any] = [
            "SLVirtualDisplayName": name, "SLVirtualDisplayVendorID": vendorID,
            "SLVirtualDisplayProductID": productID, "SLVirtualDisplaySerialNumber": serialNumber,
            "SLVirtualDisplaySizeInMillimeters": ["Width": Float(sizeInMillimeters.width), "Height": Float(sizeInMillimeters.height)],
            "SLVirtualDisplayMaximumSizeInPixels": maximumSizeInPixels.dimensions,
            "SLVirtualDisplayRedPrimary": xy(chromaticities.red),
            "SLVirtualDisplayGreenPrimary": xy(chromaticities.green),
            "SLVirtualDisplayBluePrimary": xy(chromaticities.blue),
            "SLVirtualDisplayWhitePoint": xy(chromaticities.white),
            "SLVirtualDisplayType": type, "SLVirtualDisplaySubType": subtype,
            "SLVirtualDisplayOptions": options
        ]
        result["SLVirtualDisplayUTI"] = uti
        return result
    }
}

private extension VirtualDisplaySize {
    var dimensions: [String: UInt32] { ["Width": width, "Height": height] }
}

/// Both model readback and display creation use the same native factories.
enum SkyLightModel: String {
    case mode, settings, configuration

    private var name: String { "SLVirtualDisplay" + rawValue.capitalized }

    func make(_ dictionary: [String: Any]) throws -> NSObject {
        let factory = NSSelectorFromString(rawValue + "WithDictionaryRepresentation:")
        guard let type = NSClassFromString(name) as? NSObject.Type, type.responds(to: factory) else {
            throw SkyLightModelError.unavailable(name)
        }
        guard let object = type.perform(factory, with: dictionary)?.takeUnretainedValue() as? NSObject else {
            throw SkyLightModelError.rejected(name)
        }
        return object
    }

    func readBack(_ dictionary: [String: Any]) throws -> [String: Any] {
        let object = try make(dictionary)
        let getter = NSSelectorFromString("dictionaryRepresentation")
        guard object.responds(to: getter) else { throw SkyLightModelError.unavailable(name) }
        guard let result = object.perform(getter)?.takeUnretainedValue() as? [String: Any] else {
            throw SkyLightModelError.rejected(name)
        }
        return result
    }
}
