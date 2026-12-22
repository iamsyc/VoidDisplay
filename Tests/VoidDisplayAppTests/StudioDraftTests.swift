import Foundation
import Testing
@testable import VoidDisplayApp
import VoidDisplayInterface
import VoidDisplayVirtualDisplay

@MainActor
@Suite("StudioDrafts")
struct StudioDraftTests {
    private let evaluator = AppDisplayDraftEvaluator()

    @Test func stageGeometryClampsAspectRatioAndPreservesProportions() {
        let wide = StudioStageGeometry.computeStageBox(
            width: 3440,
            height: 1440,
            inches: 34.0,
            formFactor: .externalMonitor
        )
        #expect(wide.width <= 300)
        #expect(wide.height <= 160)
        #expect(wide.width > wide.height)

        let portrait = StudioStageGeometry.computeStageBox(
            width: 1080,
            height: 1920,
            inches: 13.0,
            formFactor: .virtualCanvas
        )
        #expect(portrait.height <= 160)
        #expect(portrait.height > portrait.width)

        #expect(StudioStageGeometry.formatAspectRatio(width: 2560, height: 1440) == "16:9")
        #expect(StudioStageGeometry.formatAspectRatio(width: 1440, height: 900) == "16:10")
        #expect(StudioStageGeometry.formatAspectRatio(width: 1366, height: 1024) == "4:3")
    }

    @Test func createDraftAppliesPresetsAndComputesPhysicalMillimeters() throws {
        var draft = StudioCreateDraft()
        let preset = StudioDevicePreset.all[1]
        draft.applyPreset(preset)

        #expect(draft.presetID == preset.id)
        #expect(draft.width == preset.width)
        #expect(draft.height == preset.height)
        #expect(draft.refreshRateHz == preset.refreshRateHz)
        #expect(evaluator.evaluate(draft).renderResolutionText == "\(preset.width * 2) × \(preset.height * 2)")

        let mm = try #require(evaluator.evaluate(draft).physicalSizeMillimeters)
        #expect(mm.width > 200)
        #expect(mm.height > 140)
    }

    @Test func orientationAndEffectiveDensityFollowTheSelectedDevice() throws {
        var draft = StudioCreateDraft()
        draft.transpose()
        draft.applyPreset(StudioDevicePreset.all[1])
        #expect(draft.width == 1080 && draft.height == 1920)
        let portrait = try #require(evaluator.evaluate(draft).physicalSizeMillimeters)
        #expect(portrait.height > portrait.width)
        draft.rendering.automaticHiDPI = true
        draft.enableHiDPI = false
        #expect(evaluator.evaluate(draft).renderResolutionText == "2160 × 3840")
        draft.inches = 32
        #expect(evaluator.evaluate(draft).renderResolutionText == "1080 × 1920")
        #expect(!draft.enableHiDPI)
    }

    @Test func incompleteTargetsAndInvalidModesPreventSavingBeforeSubmission() throws {
        var draft = StudioCreateDraft()
        draft.rendering.targetPixels?.height = 0
        let partial = evaluator.evaluate(draft)
        #expect(partial.validationMessage != nil)
        #expect(partial.physicalSizeMillimeters == nil)
        #expect(throws: VirtualDisplayOperationError.self) {
            try evaluator.createRequest(draft, serial: 3, enableImmediately: false)
        }
        draft.rendering.targetPixels = nil
        #expect(evaluator.evaluate(draft).validationMessage == nil)
        draft.refreshRateHz = 241
        #expect(evaluator.evaluate(draft).validationMessage != nil)
        #expect(evaluator.evaluate(draft).renderResolutionText == "—")
        draft.refreshRateHz = 60
        #expect(evaluator.evaluate(draft).validationMessage == nil)
        let request = try evaluator.createRequest(draft, serial: 3, enableImmediately: false)
        #expect(request.rendering.targetPixels == nil)
    }

    @Test func editKeepsPhysicalSizeAcrossModeChangesAndTransposesAllModes() {
        let config = VirtualDisplayConfig(
            displayName: "Remote", serialNum: 12, physicalWidth: 310, physicalHeight: 174,
            modes: [.init(width: 1440, height: 900, refreshRate: 60, enableHiDPI: false)],
            rendering: .init(colorMode: .referenceHDR, automaticHiDPI: true)
        )
        var draft = StudioEditDraft(config: DisplayConfiguration(config))
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters?.width == 310)
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters?.height == 174)
        #expect(draft.rendering == DisplayRendering(config.rendering))
        #expect(evaluator.evaluate(draft).canAddMode)
        draft.modes.append(draft.newMode)
        #expect(!evaluator.evaluate(draft).canAddMode)
        draft.transpose()
        #expect(evaluator.evaluate(draft).effectiveHiDPI)
        #expect(draft.modes.map(\.height) == [1440, 1920])
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters?.width == 174)
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters?.height == 310)
        draft.transpose()
        #expect(draft.modes[0] == DisplayMode(config.modes[0]))
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters?.width == 310)
    }

    @Test func editDraftTracksRunningConfigAndCustomMode() {
        let config = VirtualDisplayConfig(
            displayName: "iPad Pro",
            serialNum: 42,
            physicalWidth: 280,
            physicalHeight: 210,
            modes: [
                .init(width: 1366, height: 1024, refreshRate: 60, enableHiDPI: true),
                .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true)
            ],
            restoreOnLogin: true
        )
        let draft = StudioEditDraft(config: DisplayConfiguration(config))
        #expect(draft.configID == config.id)
        #expect(draft.name == "iPad Pro")
        #expect(draft.serialNumber == 42)
        #expect(draft.modes.count == 2)
        #expect(draft.inches > 12.0 && draft.inches < 15.0)
    }

    @Test func presetAndCustomNamesSurviveChangesToSizeAndDensity() throws {
        var draft = StudioCreateDraft()
        let fourteen = try #require(StudioDevicePreset.all.first { $0.id == "14" })
        let custom = try #require(StudioDevicePreset.all.first { $0.isCustom })
        draft.applyPreset(fourteen)
        let text = try evaluator.createRequest(draft, serial: 5, enableImmediately: true)
        #expect(text.displayName == fourteen.defaultName)
        #expect(text.serialNumber == 5)
        #expect(text.physicalWidthMillimeters == 310)
        #expect(text.physicalHeightMillimeters == 174)
        #expect(text.modes.first?.width == 1920 && text.modes.first?.height == 1080)
        #expect(text.modes.first?.refreshRate == 60 && text.modes.first?.enableHiDPI == true)
        #expect(text.maximumPixelWidth == 3840 && text.maximumPixelHeight == 2160)
        draft.name = "My slides"
        draft.nameEdited = true
        draft.applyPreset(custom)
        draft.applyPreset(fourteen)
        draft.enableHiDPI = false
        let slides = try evaluator.createRequest(draft, serial: 8, enableImmediately: false)
        #expect(slides.displayName == "My slides" && slides.serialNumber == 8)
        #expect(slides.modes.first?.width == 1920 && slides.modes.first?.height == 1080)
        #expect(slides.modes.first?.enableHiDPI == false && slides.modes.first?.refreshRate == 60)
        #expect(slides.maximumPixelWidth == 1920 && slides.maximumPixelHeight == 1080)
        #expect(DisplayMode(width: 1920, height: 1080, refreshRate: 59.94, enableHiDPI: true).displayString.contains(59.94.formatted()))
    }

    @Test(arguments: [0.0, -14.0, 0.001, 1e30, Double.infinity, Double.nan])
    func invalidPhysicalSizeCannotReachCreateOrEdit(_ diagonal: Double) {
        var draft = StudioCreateDraft()
        draft.inches = diagonal
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters == nil)
        #expect(throws: VirtualDisplayOperationError.self) {
            try evaluator.createRequest(draft, serial: 1, enableImmediately: true)
        }
        let config = sample()
        var edit = StudioEditDraft(config: .init(config))
        edit.inches = diagonal
        #expect(evaluator.evaluate(edit).physicalSizeMillimeters == nil)
        #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(edit, configs: [config]) }
    }

    @Test func editorPreservesExactMillimetersAndRejectsStaleEdits() throws {
        let config = sample()
        var draft = StudioEditDraft(config: .init(config))
        #expect(draft.originalConfig.fingerprint == config.editRebuildFingerprint)
        #expect(try evaluator.editedConfig(draft, configs: [config]) == config)
        let projected = try #require(evaluator.evaluate(draft).physicalSizeMillimeters)
        #expect(projected.width == 310 && projected.height == 174)
        let missing = #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(draft, configs: []) }
        #expect(missing?.errorDescription == String(localized: "Display configuration not found."))
        var newer = config
        newer.restoreOnLogin.toggle()
        #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try evaluator.editedConfig(draft, configs: [newer])
        }
        draft.inches = 16
        let resized = try evaluator.editedConfig(draft, configs: [config])
        #expect(resized.physicalWidth != 310 && resized.physicalHeight != 174)
        #expect(resized.physicalWidth == evaluator.evaluate(draft).physicalSizeMillimeters?.width)
        #expect(resized.restoreOnLogin == config.restoreOnLogin)
    }

    @Test func editorRejectsConflictingSerialEmptyNameAndInvalidModes() {
        let config = sample()
        var draft = StudioEditDraft(config: .init(config))
        var duplicate = sample()
        duplicate.serialNum = 9
        draft.serialNumber = 9
        let error = #expect(throws: VirtualDisplayOperationError.self) {
            try evaluator.editedConfig(draft, configs: [config, duplicate])
        }
        #expect(error?.errorDescription == VirtualDisplayOperationError.duplicateSerialNumber(9).errorDescription)
        for number in [0, -1, Int(UInt32.max) + 1] {
            draft.serialNumber = number
            #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(draft, configs: [config]) }
        }
        draft.serialNumber = 12
        draft.name = "   "
        #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(draft, configs: [config]) }
        draft.name = "Valid"
        draft.modes = []
        #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(draft, configs: [config]) }
        draft.modes = [.init(width: 5000, height: 3000, refreshRate: 60, enableHiDPI: true)]
        #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(draft, configs: [config]) }
    }

    @Test func clearingARequiredFieldCannotSubmitThePreviousValue() throws {
        var draft = StudioCreateDraft()
        for field in [\StudioCreateDraft.width, \.height] {
            draft[keyPath: field] = 0
            let state = evaluator.evaluate(draft)
            let size = draft.width == 0 ? "— × 900" : "1440 × —"
            #expect(state.effectiveModes.first?.displayString == "\(size) · 60 Hz")
            #expect(state.renderResolutionText == "—")
            #expect(state.validationMessage == String(localized: "Use a workspace of at least 640 × 480 or 480 × 640."))
            #expect(throws: VirtualDisplayOperationError.self) {
                try evaluator.createRequest(draft, serial: 1, enableImmediately: false)
            }
            draft.applyPreset(StudioDevicePreset.all[0])
            #expect(draft.width > draft.height)
        }
        draft.refreshRateHz = 0
        #expect(draft.mode.displayString == "1440 × 900 · — Hz")
        #expect(evaluator.evaluate(draft).validationMessage == String(localized: "Enter a refresh rate between 15 and 240 Hz."))
        draft.refreshRateHz = 59.94
        #expect(evaluator.evaluate(draft).validationMessage == nil)
        draft.inches = 0
        #expect(evaluator.evaluate(draft).physicalSizeMillimeters == nil)
    }

    @Test func editAdmitsRegisteredAndCustomModesOncePerEffectiveMode() throws {
        let config = sample()
        var draft = StudioEditDraft(config: .init(config))
        draft.addEnableHiDPI = false
        #expect(!evaluator.evaluate(draft).canAddMode)
        draft.addRefreshRateHz = 59.94
        let duplicate = evaluator.evaluate(draft)
        #expect(duplicate.addModeMessage == String(localized: "This resolution mode already exists."))
        #expect(duplicate.validationMessage == nil)
        draft.addWidth = 2560
        draft.addHeight = 1440
        draft.addEnableHiDPI = true
        #expect(evaluator.evaluate(draft).canAddMode)
        #expect(evaluator.evaluate(draft).addModeMessage == nil)
        draft.modes.append(draft.newMode)
        #expect(!evaluator.evaluate(draft).canAddMode)
        let edited = try evaluator.editedConfig(draft, configs: [config])
        #expect(edited.maxPixelDimensions.width == 5120 && edited.maxPixelDimensions.height == 2880)
        draft.modes.append(draft.newMode)
        #expect(evaluator.evaluate(draft).validationMessage == duplicate.addModeMessage)
        #expect(throws: VirtualDisplayOperationError.self) { try evaluator.editedConfig(draft, configs: [config]) }
        draft.modes.removeLast()
        for width in [0, 9000] {
            draft.addWidth = width
            #expect(!evaluator.evaluate(draft).canAddMode)
        }
        draft.addWidth = 8192
        draft.addHeight = 8192
        #expect(!evaluator.evaluate(draft).canAddMode)
        draft.addEnableHiDPI = false
        #expect(evaluator.evaluate(draft).canAddMode)
    }

    @Test(arguments: [true, false])
    func createOptionsAndRenderingRoundTrip(_ immediately: Bool) throws {
        for color in DisplayColorMode.allCases {
            var draft = StudioCreateDraft()
            draft.rendering.colorMode = color
            draft.restoreOnLogin = !immediately
            let request = try evaluator.createRequest(draft, serial: 2, enableImmediately: immediately)
            #expect(request.enableImmediately == immediately)
            #expect(request.restoreOnLogin == !immediately)
            #expect(DisplayRendering(request.rendering) == draft.rendering)
        }
    }

    private func sample() -> VirtualDisplayConfig {
        .init(displayName: "Remote", serialNum: 7, physicalWidth: 310, physicalHeight: 174,
              modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
              restoreOnLogin: false)
    }
}
