import SwiftUI

package struct DisplayMode: Hashable, Sendable {
    package var width: Int
    package var height: Int
    package var refreshRate: Double
    package var enableHiDPI: Bool

    package var displayString: String {
        let w = width > 0 ? String(width) : "—"
        let h = height > 0 ? String(height) : "—"
        let hz = refreshRate > 0 ? refreshRate.formatted() : "—"
        return "\(w) × \(h) · \(hz) Hz"
    }

    package init(width: Int, height: Int, refreshRate: Double, enableHiDPI: Bool) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.enableHiDPI = enableHiDPI
    }
}

package enum DisplayColorMode: String, CaseIterable, Sendable {
    case sRGB, displayP3, hdr, referenceHDR
}

package struct DisplayTargetPixels: Equatable, Sendable {
    package var width: Int
    package var height: Int

    package init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

package struct DisplayRendering: Equatable, Sendable {
    package var colorMode: DisplayColorMode
    package var automaticHiDPI: Bool

    package var targetPixels: DisplayTargetPixels?

    package init(
        colorMode: DisplayColorMode = .sRGB, automaticHiDPI: Bool = false, targetPixels: DisplayTargetPixels? = nil
    ) {
        self.colorMode = colorMode
        self.automaticHiDPI = automaticHiDPI
        self.targetPixels = targetPixels
    }

    mutating func transposeTarget() {
        if let targetPixels {
            self.targetPixels = .init(width: targetPixels.height, height: targetPixels.width)
        }
    }
}

/// The fingerprint travels unchanged from the saved configuration to the eventual edit command.
package struct DisplayConfiguration: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let displayName: String
    package let serialNum: UInt32
    package let physicalWidth: Int
    package let physicalHeight: Int
    package let modes: [DisplayMode]
    package let rendering: DisplayRendering
    package let restoreOnLogin: Bool
    package let fingerprint: String

    package init(
        id: UUID, displayName: String, serialNum: UInt32, physicalWidth: Int, physicalHeight: Int,
        modes: [DisplayMode], rendering: DisplayRendering = .init(), restoreOnLogin: Bool, fingerprint: String
    ) {
        self.id = id
        self.displayName = displayName
        self.serialNum = serialNum
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.modes = modes
        self.rendering = rendering
        self.restoreOnLogin = restoreOnLogin
        self.fingerprint = fingerprint
    }
}

package struct DisplayDraftEvaluation: Sendable {
    package let physicalSizeMillimeters: (width: Int, height: Int)?
    package let effectiveModes: [DisplayMode]
    package let renderResolutionText: String
    package let canAddMode: Bool
    package let suggestions: [DisplayMode]
    package let unavailableReason: String?
    package var interruptedDisplayName: String?
    package var validationMessage: String?
    package var addModeMessage: String?

    package var effectiveHiDPI: Bool { effectiveModes.first?.enableHiDPI == true }

    package init(
        physicalSizeMillimeters: (width: Int, height: Int)?, effectiveModes: [DisplayMode],
        renderResolutionText: String, canAddMode: Bool,
        suggestions: [DisplayMode] = [], unavailableReason: String? = nil
    ) {
        self.physicalSizeMillimeters = physicalSizeMillimeters
        self.effectiveModes = effectiveModes
        self.renderResolutionText = renderResolutionText
        self.canAddMode = canAddMode
        self.suggestions = suggestions
        self.unavailableReason = unavailableReason
    }
}

package protocol DisplayDraftEvaluating: Sendable {
    func evaluate(_ draft: StudioCreateDraft) -> DisplayDraftEvaluation
    @MainActor func evaluate(_ draft: StudioEditDraft) -> DisplayDraftEvaluation
}

private struct OfflineDraftEvaluator: DisplayDraftEvaluating {
    func evaluate(_ draft: StudioCreateDraft) -> DisplayDraftEvaluation {
        .init(physicalSizeMillimeters: nil, effectiveModes: [draft.mode], renderResolutionText: "—", canAddMode: false)
    }

    func evaluate(_ draft: StudioEditDraft) -> DisplayDraftEvaluation {
        .init(physicalSizeMillimeters: nil, effectiveModes: draft.modes, renderResolutionText: "—", canAddMode: false)
    }
}

package extension EnvironmentValues {
    @Entry var displayDraftEvaluator: any DisplayDraftEvaluating = OfflineDraftEvaluator()
}

package struct StudioDevicePreset: Identifiable, Equatable, Sendable {
    package let id: String
    package let shortLabel: String
    package let inches: Double
    package let defaultName: String
    package let width: Int
    package let height: Int
    package let refreshRateHz: Double
    package let isCustom: Bool

    package static let all: [StudioDevicePreset] = [
        .init(id: "13", shortLabel: "13\"", inches: 13.3, defaultName: String(localized: "13\" Remote Display"), width: 1440, height: 900, refreshRateHz: 60, isCustom: false),
        .init(id: "14", shortLabel: "14\"", inches: 14.0, defaultName: String(localized: "14\" Sharp Display"), width: 1920, height: 1080, refreshRateHz: 60, isCustom: false),
        .init(id: "16", shortLabel: "16\"", inches: 16.2, defaultName: String(localized: "16\" Remote Display"), width: 1728, height: 1117, refreshRateHz: 60, isCustom: false),
        .init(id: "24", shortLabel: "24\"", inches: 24.0, defaultName: String(localized: "24\" Desktop Display"), width: 1920, height: 1080, refreshRateHz: 60, isCustom: false),
        .init(id: "27", shortLabel: "27\"", inches: 27.0, defaultName: String(localized: "27\" Extended Display"), width: 2560, height: 1440, refreshRateHz: 60, isCustom: false),
        .init(id: "custom", shortLabel: String(localized: "Custom"), inches: 15.6, defaultName: String(localized: "Custom Virtual Display"), width: 1920, height: 1080, refreshRateHz: 60, isCustom: true)
    ]
}

package struct StudioCreateDraft: Equatable, Sendable {
    package var presetID: String
    package var name: String
    package var nameEdited = false
    package var inches: Double
    package var width: Int
    package var height: Int
    package var refreshRateHz: Double
    package var enableHiDPI: Bool = true
    package var restoreOnLogin = false
    package var rendering = DisplayRendering()

    package init(preset: StudioDevicePreset = StudioDevicePreset.all[0]) {
        presetID = preset.id
        name = preset.defaultName
        inches = preset.inches
        width = preset.width
        height = preset.height
        refreshRateHz = preset.refreshRateHz
        rendering.targetPixels = preset.isCustom ? nil : .init(width: width, height: height)
    }

    var selectedPresetID: String {
        guard let preset = StudioDevicePreset.all.first(where: { $0.id == presetID }),
              let panel = rendering.targetPixels, inches == preset.inches,
              max(panel.width, panel.height) == preset.width, min(panel.width, panel.height) == preset.height
        else { return "custom" }
        return preset.id
    }

    package var mode: DisplayMode {
        .init(width: width, height: height, refreshRate: refreshRateHz, enableHiDPI: enableHiDPI)
    }

    var isPortrait: Bool {
        if let target = rendering.targetPixels, target.width > 0, target.height > 0 {
            return target.height > target.width
        }
        return width > 0 && height > width
    }

    package mutating func transpose() {
        rendering.transposeTarget()
        (width, height) = (height, width)
    }

    package mutating func applyPreset(_ preset: StudioDevicePreset) {
        presetID = preset.id
        inches = preset.inches
        let portrait = isPortrait
        width = portrait ? preset.height : preset.width
        height = portrait ? preset.width : preset.height
        rendering.targetPixels = preset.isCustom ? nil : .init(width: width, height: height)
        refreshRateHz = preset.refreshRateHz
        if !nameEdited {
            name = preset.defaultName
        }
    }
}

package struct StudioEditDraft: Equatable, Sendable {
    package let originalConfig: DisplayConfiguration
    package var configID: UUID { originalConfig.id }
    package var name: String
    package var inches: Double
    package var serialNumber: Int
    package var modes: [DisplayMode]
    package var rendering: DisplayRendering
    private var transposed = false
    package let originalInches: Double
    package var originalSize: (width: Int, height: Int) {
        transposed
            ? (originalConfig.physicalHeight, originalConfig.physicalWidth)
            : (originalConfig.physicalWidth, originalConfig.physicalHeight)
    }
    package var addWidth: Int = 1920
    package var addHeight: Int = 1080
    package var addRefreshRateHz: Double = 60
    package var addEnableHiDPI: Bool = true

    package init(config: DisplayConfiguration) {
        originalConfig = config
        name = config.displayName
        serialNumber = Int(config.serialNum)
        modes = config.modes
        rendering = config.rendering
        if config.physicalHeight > config.physicalWidth {
            (addWidth, addHeight) = (addHeight, addWidth)
        }
        let diagMM = hypot(Double(max(1, config.physicalWidth)), Double(max(1, config.physicalHeight)))
        originalInches = (diagMM / 25.4 * 10).rounded() / 10
        inches = originalInches
    }

    package mutating func transpose() {
        rendering.transposeTarget()
        transposed.toggle()
        for index in modes.indices {
            let mode = modes[index]
            modes[index].width = mode.height
            modes[index].height = mode.width
        }
        (addWidth, addHeight) = (addHeight, addWidth)
    }

    package var newMode: DisplayMode {
        .init(width: addWidth, height: addHeight, refreshRate: addRefreshRateHz, enableHiDPI: addEnableHiDPI)
    }
}

package enum StudioStageGeometry {
    package static func formatAspectRatio(width: Int, height: Int) -> String {
        let w = Double(max(1, width))
        let h = Double(max(1, height))
        let ratio = w / h
        let standard: [(Double, String)] = [
            (16.0 / 9.0, "16:9"),
            (16.0 / 10.0, "16:10"),
            (3.0 / 2.0, "3:2"),
            (21.0 / 9.0, "21:9"),
            (32.0 / 9.0, "32:9"),
            (4.0 / 3.0, "4:3"),
            (9.0 / 16.0, "9:16"),
            (10.0 / 16.0, "10:16"),
            (1.0, "1:1")
        ]
        for (value, label) in standard where abs(ratio - value) < 0.045 {
            return label
        }
        return String(format: "%.2f:1", ratio)
    }

    package static func computeStageBox(
        width: Int,
        height: Int,
        inches: Double,
        formFactor: DisplayFormFactor
    ) -> CGSize {
        let aspect = Double(max(1, width)) / Double(max(1, height))
        let clampedInches = max(8.0, min(38.0, inches))
        let inchScale = max(0.86, min(1.0, 0.88 + ((clampedInches - 11.0) / 22.0) * 0.12))
        let maxW = 292.0 * inchScale
        let maxH = (formFactor == .virtualCanvas ? 158.0 : 144.0) * inchScale
        var boxW = maxW
        var boxH = boxW / aspect
        if boxH > maxH {
            boxH = maxH
            boxW = boxH * aspect
        }
        return CGSize(width: max(76, boxW.rounded()), height: max(76, boxH.rounded()))
    }
}
