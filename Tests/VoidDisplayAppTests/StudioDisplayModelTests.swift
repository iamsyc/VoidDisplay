import Foundation
import Testing
@testable import VoidDisplayApp
import VoidDisplayFoundation
import VoidDisplayVirtualDisplay

@Suite("StudioDisplayModel")
struct StudioDisplayModelTests {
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

    @Test func createDraftAppliesPresetsAndComputesPhysicalMillimeters() {
        var draft = StudioCreateDraft()
        let preset = StudioDevicePreset.all[1]
        draft.applyPreset(preset)

        #expect(draft.presetID == preset.id)
        #expect(draft.width == preset.width)
        #expect(draft.height == preset.height)
        #expect(draft.refreshRateHz == preset.refreshRateHz)
        #expect(draft.renderResolutionText == "\(preset.width * 2) × \(preset.height * 2)")

        let mm = draft.physicalSizeMillimeters
        #expect(mm.width > 200)
        #expect(mm.height > 140)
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
            desiredEnabled: true
        )
        let draft = StudioEditDraft(config: config)
        #expect(draft.configID == config.id)
        #expect(draft.name == "iPad Pro")
        #expect(draft.serialNumber == 42)
        #expect(draft.modes.count == 2)
        #expect(draft.inches > 12.0 && draft.inches < 15.0)
    }
}
