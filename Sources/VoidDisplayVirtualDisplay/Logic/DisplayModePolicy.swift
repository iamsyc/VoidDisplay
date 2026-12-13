import Foundation
import VoidDisplayCapabilities
import VoidDisplayFoundation

/// One set of mode limits for creation, editing, manual requests and reconnection.
package enum DisplayModePolicy {
    package enum MaxPixelDimensionsResult: Equatable {
        case resolved(width: UInt32, height: UInt32)
        case invalidValues
    }

    package static func maxPixelDimensions(
        for modes: [ResolutionSelection], rendering: VirtualDisplayRendering = .init()
    ) -> MaxPixelDimensionsResult {
        guard let dimensions = try? rendering.pixelBounds(modes) else { return .invalidValues }
        return .resolved(width: dimensions.width, height: dimensions.height)
    }

    package typealias Mode = VirtualDisplayConfig.ModeConfig

    package static func physicalSize(
        diagonalInches: Double, width: Int, height: Int
    ) -> (width: Int, height: Int)? {
        guard width > 0, height > 0 else { return nil }
        let ratio = diagonalInches * 25.4 / hypot(Double(width), Double(height))
        guard let width = UInt32(exactly: (Double(width) * ratio).rounded()), width > 0,
              let height = UInt32(exactly: (Double(height) * ratio).rounded()), height > 0 else { return nil }
        return (Int(width), Int(height))
    }

    package static func allows(
        _ modes: [Mode], rendering: VirtualDisplayRendering, physicalSize: CGSize
    ) -> Bool {
        guard modes.allSatisfy({
            min($0.width, $0.height) >= 480 && max($0.width, $0.height) >= 640 && (15...240).contains($0.refreshRate)
        }), rendering.validates(modes) else { return false }
        // The driver exposes whole Hertz for identity, even for exact fractional requests.
        let effective = rendering.effectiveModes(modes, physicalSize: physicalSize).map { mode in
            var identity = mode
            identity.refreshRate = mode.refreshRate.rounded()
            return identity
        }
        return Set(effective).count == effective.count
    }

    /// The target describes the viewing panel, independently of the virtual framebuffer.
    /// Offer adjacent workspaces at the original aspect ratio, retaining a supported explicit choice.
    package static func suggestions(
        target: VirtualDisplaySize, diagonalInches: Double?, refreshRate: Double, hiDPI: Bool,
        rendering: VirtualDisplayRendering = .init(), preferred: Mode? = nil,
        pixelLimit: VirtualDisplaySize? = nil
    ) -> [Mode] {
        let width = Int(target.width)
        let height = Int(target.height)
        let longer = max(width, height)
        let shorter = min(width, height)
        guard shorter > 0, (15...240).contains(refreshRate) else { return [] }
        let diagonalPixels = hypot(Double(width), Double(height))
        let size: CGSize
        let desired: Double
        if let diagonalInches {
            guard let mm = physicalSize(diagonalInches: diagonalInches, width: width, height: height) else { return [] }
            size = CGSize(width: mm.width, height: mm.height)
            // ~125 desktop points per inch is an initial suggestion, never a mode limit.
            desired = 125 * diagonalInches * Double(longer) / diagonalPixels
        } else {
            guard !rendering.automaticHiDPI else { return [] }
            size = .zero
            desired = Double(longer)
        }

        func supported(_ mode: Mode) -> Mode? {
            guard allows([mode], rendering: rendering, physicalSize: size),
                  let resolved = rendering.effectiveModes([mode], physicalSize: size).first else { return nil }
            if let pixelLimit {
                let scale = resolved.enableHiDPI ? 2 : 1
                guard resolved.width * scale <= pixelLimit.width, resolved.height * scale <= pixelLimit.height else { return nil }
            }
            return resolved
        }

        var result: [Mode] = []
        if let preferred, let valid = supported(preferred),
           abs(Double(valid.width) * Double(height) - Double(valid.height) * Double(width)) <= Double(longer) {
            result.append(valid)
        }

        let scale = hiDPI && !rendering.automaticHiDPI ? 2 : 1
        let maximum = min(longer, VirtualDisplayModeBounds.maxPixelWidth / scale)
        let sides = Set([maximum, maximum * 5 / 6, maximum * 3 / 4, maximum * 2 / 3, maximum / 2])
        let ordered = sides.sorted { lhs, rhs in
            let left = abs(Double(lhs) - desired)
            let right = abs(Double(rhs) - desired)
            return left == right ? lhs > rhs : left < right
        }
        for long in ordered {
            let short = Int((Double(shorter) * Double(long) / Double(longer)).rounded())
            let candidate = Mode(width: width >= height ? long : short, height: width >= height ? short : long,
                                 refreshRate: refreshRate, enableHiDPI: hiDPI)
            guard let valid = supported(candidate), !result.contains(where: { $0.matches(valid) }) else { continue }
            result.append(valid)
        }
        return result
    }

    package static func externalScales(
        for panel: PhysicalDisplaySnapshot, diagonalInches: Double?, preferred: ExternalHiDPILogicalScale?
    ) -> [ExternalHiDPILogicalScale] {
        guard panel.hardwareFormFactor == .externalMonitor,
              let inches = panel.physicalDiagonalInches ?? diagonalInches, let size = panelTarget(panel) else { return [] }
        let rate = Double(panel.refreshRateMilliHertz ?? 60_000) / 1000
        return suggestions(
            target: size, diagonalInches: inches,
            refreshRate: rate, hiDPI: true,
            preferred: preferred.map {
                .init(width: $0.logicalWidth, height: $0.logicalHeight, refreshRate: rate, enableHiDPI: true)
            }
        ).map { .init(logicalWidth: $0.width, logicalHeight: $0.height) }
    }

    /// Without a native flag only an unmirrored original mode is usable as an aspect-ratio hint.
    package static func panelTarget(_ panel: PhysicalDisplaySnapshot) -> VirtualDisplaySize? {
        let dimensions: (Int, Int)
        if let width = panel.panelPixelWidth, let height = panel.panelPixelHeight {
            dimensions = (width, height)
        } else if panel.mirrorsDisplayID == nil {
            dimensions = (panel.pixelWidth, panel.pixelHeight)
        } else {
            return nil
        }
        guard let width = UInt32(exactly: dimensions.0), let height = UInt32(exactly: dimensions.1),
              width > 0, height > 0 else { return nil }
        return .init(width: width, height: height)
    }
}
