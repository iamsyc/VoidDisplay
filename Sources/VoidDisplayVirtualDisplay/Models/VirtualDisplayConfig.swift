import VoidDisplayCapabilities
import VoidDisplayFoundation
import VoidDisplayObservability
//
//  VirtualDisplayConfig.swift
//  VoidDisplay
//
//  Independent display settings and login restoration preference
//

import CryptoKit
import Foundation
import CoreGraphics

package struct VirtualDisplayRendering: Equatable, Codable, Sendable {
    package var colorMode: VirtualDisplayColorMode
    package var automaticHiDPI: Bool
    package var targetPixels: VirtualDisplaySize?

    package init(
        colorMode: VirtualDisplayColorMode = .sRGB, automaticHiDPI: Bool = false,
        targetPixels: VirtualDisplaySize? = nil
    ) {
        self.colorMode = colorMode
        self.automaticHiDPI = automaticHiDPI
        self.targetPixels = targetPixels
    }

    // Reserve space for 2× candidates before CoreDisplay computes the descriptor density.
    func pixelBounds(_ modes: [ResolutionSelection]) throws(VirtualDisplayModeBounds.ValidationError) -> (width: UInt32, height: UInt32) {
        try VirtualDisplayModeBounds.resolve(modes.map {
            .init(width: $0.width, height: $0.height, refreshRate: $0.refreshRate, isHiDPI: $0.enableHiDPI)
        }, automaticHiDPI: automaticHiDPI)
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
    package var rendering: VirtualDisplayRendering

    package var effectiveModes: [ModeConfig] {
        rendering.effectiveModes(modes, physicalSize: physicalSize)
    }

    /// Only consulted during startup. Runtime state belongs to the live instance.
    package var restoreOnLogin: Bool
    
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
        restoreOnLogin: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.serialNum = serialNum
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.modes = modes
        self.restoreOnLogin = restoreOnLogin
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
            "v2",
            "id=\(id.uuidString.lowercased())",
            "displayName=\(lengthPrefixed(displayName))",
            "serialNumber=\(serialNum)",
            "restoreOnLogin=\(restoreOnLogin ? 1 : 0)",
            "physicalWidthMillimeters=\(UInt32(clamping: physicalWidth))",
            "physicalHeightMillimeters=\(UInt32(clamping: physicalHeight))",
            "maximumPixelWidth=\(maxPixels.width)",
            "maximumPixelHeight=\(maxPixels.height)",
            "targetPixels=\(rendering.targetPixels.map { "\($0.width)x\($0.height)" } ?? "unknown")",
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

extension VirtualDisplayConfig.ModeConfig {
    package func matches(_ actual: Self) -> Bool {
        width == actual.width && height == actual.height && enableHiDPI == actual.enableHiDPI
            && refreshRate.rounded() == actual.refreshRate.rounded()
    }
}

extension VirtualDisplayConfig {
    func runtimeDescriptor(
        maximumPixelDimensions: (width: UInt32, height: UInt32)? = nil
    ) -> VirtualDisplayRuntimeDescriptor {
        let dimensions = maximumPixelDimensions ?? maxPixelDimensions
        return .init(
            name: displayName, serialNumber: serialNum, physicalSize: physicalSize,
            maximumPixelDimensions: .init(width: dimensions.width, height: dimensions.height),
            modes: effectiveModes.map {
                .init(width: $0.width, height: $0.height, refreshRate: $0.refreshRate, isHiDPI: $0.enableHiDPI)
            },
            colorMode: rendering.colorMode, automaticHiDPI: rendering.automaticHiDPI
        )
    }

    package func updatePlan(
        from active: VirtualDisplayConfig?, descriptor: VirtualDisplayRuntimeDescriptor? = nil
    ) -> VirtualDisplayUpdatePlan {
        guard var active else { return .replaceHost }
        active.restoreOnLogin = restoreOnLogin
        if active == self { return .unchanged }
        return (descriptor ?? active.runtimeDescriptor()).canUpdateModes(to: runtimeDescriptor()) ? .updateModes : .replaceHost
    }
}
