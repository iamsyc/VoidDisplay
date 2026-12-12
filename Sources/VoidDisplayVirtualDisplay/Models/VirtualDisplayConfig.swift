import VoidDisplayCapabilities
import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
//
//  VirtualDisplayConfig.swift
//  VoidDisplay
//
//  Configuration model for virtual displays (used for enable/disable functionality)
//

import CryptoKit
import Foundation
import CoreGraphics

package struct VirtualDisplayRendering: Equatable, Codable, Sendable {
    package var colorMode: VirtualDisplayColorMode
    package var automaticHiDPI: Bool

    package init(colorMode: VirtualDisplayColorMode = .sRGB, automaticHiDPI: Bool = false) {
        self.colorMode = colorMode
        self.automaticHiDPI = automaticHiDPI
    }

    // Reserve space for 2× candidates before CoreDisplay computes the descriptor density.
    func pixelBounds(_ modes: [ResolutionSelection]) throws(VirtualDisplayModeBounds.ValidationError) -> (width: UInt32, height: UInt32) {
        try VirtualDisplayModeBounds.resolve(modes, automaticHiDPI: automaticHiDPI)
    }

    package func validates(_ modes: [VirtualDisplayConfig.ModeConfig]) -> Bool {
        (try? pixelBounds(modes.map { $0.toResolutionSelection() })) != nil
    }

    package func effectiveModes(
        _ modes: [VirtualDisplayConfig.ModeConfig], physicalSize: CGSize
    ) -> [VirtualDisplayConfig.ModeConfig] {
        guard automaticHiDPI,
              let pixels = try? pixelBounds(modes.map { $0.toResolutionSelection() }) else { return modes }
        let highDensity = VirtualDisplaySize(width: pixels.width, height: pixels.height)
            .supportsAutomaticHiDPI(physicalSize: physicalSize)
        return modes.map { mode in
            var result = mode
            result.enableHiDPI = highDensity && VirtualDisplayModeBounds.canDouble(width: mode.width, height: mode.height)
            return result
        }
    }
}

/// Stores the configuration of a virtual display for later restoration
package struct VirtualDisplayConfig: Identifiable, Codable, Equatable {
    package let id: UUID
    package var displayName: String
    package var serialNum: UInt32
    package var physicalWidth: Int  // in millimeters
    package var physicalHeight: Int // in millimeters
    package var modes: [ModeConfig]
    private var renderingOverride: VirtualDisplayRendering?
    package var rendering: VirtualDisplayRendering {
        get { renderingOverride ?? .init() }
        set { renderingOverride = newValue == .init() ? nil : newValue }
    }

    package var effectiveModes: [ModeConfig] {
        rendering.effectiveModes(modes, physicalSize: physicalSize)
    }

    /// Persisted user intent: whether this config should be enabled (auto-restored) by default.
    package var desiredEnabled: Bool
    
    /// Mode configuration
    package struct ModeConfig: Codable, Hashable {
        package var width: Int
        package var height: Int
        package var refreshRate: Double
        package var enableHiDPI: Bool

        package init(width: Int, height: Int, refreshRate: Double, enableHiDPI: Bool) {
            self.width = width
            self.height = height
            self.refreshRate = refreshRate
            self.enableHiDPI = enableHiDPI
        }
        
        func toResolutionSelection() -> ResolutionSelection {
            ResolutionSelection(
                width: width,
                height: height,
                refreshRate: refreshRate,
                enableHiDPI: enableHiDPI
            )
        }
    }
    
    package init(
        id: UUID = UUID(),
        displayName: String,
        serialNum: UInt32,
        physicalWidth: Int,
        physicalHeight: Int,
        modes: [ModeConfig],
        rendering: VirtualDisplayRendering = .init(),
        desiredEnabled: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.serialNum = serialNum
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.modes = modes
        self.desiredEnabled = desiredEnabled
        self.rendering = rendering
    }

    /// Get resolution selections from stored modes
    package var resolutionModes: [ResolutionSelection] {
        modes.map { $0.toResolutionSelection() }
    }
    
    /// Get max pixel dimensions
    package var maxPixelDimensions: (width: UInt32, height: UInt32) {
        do {
            return try rendering.pixelBounds(resolutionModes)
        } catch {
            preconditionFailure("VirtualDisplayConfig contains invalid modes: \(error.rawValue)")
        }
    }

    package var editRebuildFingerprint: String {
        let maxPixels = maxPixelDimensions
        let canonical = [
            "v1",
            "id=\(id.uuidString.lowercased())",
            "displayName=\(lengthPrefixed(displayName))",
            "serialNumber=\(serialNum)",
            "desiredEnabled=\(desiredEnabled ? 1 : 0)",
            "physicalWidthMillimeters=\(UInt32(clamping: physicalWidth))",
            "physicalHeightMillimeters=\(UInt32(clamping: physicalHeight))",
            "maximumPixelWidth=\(maxPixels.width)",
            "maximumPixelHeight=\(maxPixels.height)",
            "colorMode=\(rendering.colorMode.rawValue)",
            "automaticHiDPI=\(rendering.automaticHiDPI ? 1 : 0)",
            "modes=\(modes.map(Self.modeFingerprintComponent).joined(separator: ";"))"
        ].joined(separator: "|")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func lengthPrefixed(_ value: String) -> String {
        "\(value.utf8.count):\(value)"
    }

    private static func modeFingerprintComponent(_ mode: ModeConfig) -> String {
        [
            "\(mode.width)",
            "\(mode.height)",
            "\(mode.refreshRate.bitPattern)",
            mode.enableHiDPI ? "1" : "0"
        ].joined(separator: ",")
    }
    
    /// Physical size as CGSize
    package var physicalSize: CGSize {
        CGSize(width: physicalWidth, height: physicalHeight)
    }
}
