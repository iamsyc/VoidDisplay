import CoreGraphics
import Foundation
import SkyLightObjC
import VoidDisplayCapabilities

extension SkyLightDisplayConfiguration {
    /// Configuration bit 9 selects the strict mode list. It is unrelated to per-mode options.
    func strictModeList() -> Self {
        var configuration = self
        configuration.options |= 0x200
        return configuration
    }
}

extension SkyLightDisplaySettings {
    /// CA generates timings from point sizes. Each distinct backing size needs a 1× timing
    /// before SkyLight can match that pixel size and apply the requested points-to-pixels ratio.
    static func scaled(
        preferred: SkyLightDisplayMode, alternatives: [SkyLightDisplayMode], limit: VirtualDisplaySize
    ) throws -> Self {
        func timing(_ mode: SkyLightDisplayMode) throws -> SkyLightDisplayMode {
            try .init(
                sizeInPixels: mode.sizeInPixels, sizeInPoints: mode.sizeInPixels, refreshRate: mode.refreshRate,
                eotf: mode.eotf, options: mode.options, refreshDeadline: mode.refreshDeadline
            )
        }
        guard ([preferred] + alternatives).allSatisfy({
            $0.sizeInPixels.width <= limit.width && $0.sizeInPixels.height <= limit.height
        }) else {
            throw SkyLightModelError.rejected("Mode exceeds the display pixel limit")
        }
        let native = try timing(preferred)
        var optional: [SkyLightDisplayMode] = []
        for mode in alternatives {
            for candidate in [mode, try timing(mode)] {
                if candidate != native && candidate != preferred && !optional.contains(candidate) {
                    optional.append(candidate)
                }
            }
        }
        return .init(nativeMode: native, preferredMode: preferred, optionalModes: optional)
    }
}

/// Opt-in, process-owned display. Successful submission still requires an independent mode readback.
@MainActor
package final class SkyLightVirtualDisplay {
    private let limit: VirtualDisplaySize
    private var display: (any VDSkyLightDisplay)?
    package let displayID: CGDirectDisplayID

    package init(
        configuration: SkyLightDisplayConfiguration, preferred: SkyLightDisplayMode,
        alternatives: [SkyLightDisplayMode] = []
    ) throws {
        limit = configuration.maximumSizeInPixels
        let settings = try Self.settings(preferred: preferred, alternatives: alternatives, limit: limit)
        guard VDHasSkyLightDisplayAPI() else { throw SkyLightModelError.unavailable("SLVirtualDisplay") }
        let device = try SkyLightModel.configuration.make(configuration.strictModeList().dictionaryRepresentation)
        var error: NSError?
        guard let display = VDCreateSkyLightDisplay(device, &error) else {
            if let error { throw error }
            throw SkyLightModelError.rejected("SLVirtualDisplay")
        }
        do {
            try display.applySettings(settings)
            guard display.displayID != kCGNullDirectDisplay else { throw SkyLightModelError.rejected("displayID") }
        } catch {
            display.destroy()
            throw error
        }
        self.display = display
        displayID = display.displayID
    }

    /// Replaces the mode list on this display. The creation-time pixel limit still applies.
    package func apply(preferred: SkyLightDisplayMode, alternatives: [SkyLightDisplayMode] = []) throws {
        guard let display else { throw SkyLightModelError.rejected("Display already destroyed") }
        try display.applySettings(Self.settings(preferred: preferred, alternatives: alternatives, limit: limit))
    }

    private static func settings(
        preferred: SkyLightDisplayMode, alternatives: [SkyLightDisplayMode], limit: VirtualDisplaySize
    ) throws -> NSObject {
        let settings = try SkyLightDisplaySettings.scaled(preferred: preferred, alternatives: alternatives, limit: limit)
        return try SkyLightModel.settings.make(settings.dictionaryRepresentation)
    }

    package func destroy() {
        display?.destroy()
        display = nil
    }

    isolated deinit { destroy() }
}
