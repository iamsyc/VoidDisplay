import Foundation
import Testing
@testable import VoidDisplayApp
import VoidDisplayInterface
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

@MainActor
struct ViewingTargetTests {
    @Test func exactModeAndViewingPixelsRoundTripIndependentlyThroughRuntime() throws {
        let evaluator = AppDisplayDraftEvaluator()
        var draft = StudioCreateDraft(preset: StudioDevicePreset.all[1])
        draft.width = 1600
        draft.height = 900
        let request = try evaluator.createRequest(draft, serial: 101, enableImmediately: false)
        #expect(request.rendering.targetPixels?.width == 1920)
        #expect(request.rendering.targetPixels?.height == 1080)
        #expect(request.physicalWidthMillimeters == 310 && request.physicalHeightMillimeters == 174)
        #expect(request.modes.first?.width == 1600 && request.modes.first?.height == 900)
        #expect(request.maximumPixelWidth == 3200 && request.maximumPixelHeight == 1800)
        let dto = DisplayRuntimeRenderingDTO(request.rendering)
        #expect(VirtualDisplayRendering(dto) == request.rendering)
        let config = VirtualDisplayConfig(
            displayName: "R14", serialNum: 14, physicalWidth: 310, physicalHeight: 174,
            modes: [.init(width: 1600, height: 900, refreshRate: 60, enableHiDPI: true)],
            rendering: request.rendering
        )
        let reopened = try JSONDecoder().decode(VirtualDisplayConfig.self, from: JSONEncoder().encode(config))
        #expect(DisplayConfiguration(reopened).rendering == draft.rendering)
        var edit = StudioEditDraft(config: .init(reopened))
        edit.rendering.targetPixels = .init(width: 1920, height: 1200)
        let changed = try evaluator.editedConfig(edit, configs: [reopened])
        #expect(changed.editRebuildFingerprint != reopened.editRebuildFingerprint)
        #expect(changed.modes == reopened.modes)
        edit.transpose()
        #expect(edit.rendering.targetPixels == .init(width: 1200, height: 1920))
        #expect(evaluator.evaluate(edit).suggestions.allSatisfy { $0.height > $0.width })
    }

    @Test func noRecommendationExplainsIssueAndValidManualChoiceSurvives() throws {
        let evaluator = AppDisplayDraftEvaluator()
        var draft = StudioCreateDraft()
        draft.rendering.targetPixels = nil
        draft.width = 1756
        draft.height = 980
        draft.refreshRateHz = 59.94
        #expect(evaluator.evaluate(draft).suggestions.isEmpty)
        #expect(evaluator.evaluate(draft).unavailableReason?.isEmpty == false)
        let command = try evaluator.createRequest(draft, serial: 1, enableImmediately: true)
        #expect(command.modes.first?.width == 1756 && command.modes.first?.height == 980)
        #expect(command.rendering.targetPixels == nil)
        #expect(command.modes.first?.refreshRate == 59.94)
        draft.rendering.targetPixels = .init(width: Int.max, height: Int.max)
        #expect(throws: VirtualDisplayOperationError.self) {
            try evaluator.createRequest(draft, serial: 1, enableImmediately: false)
        }
        draft.rendering.targetPixels = .init(width: 0, height: 1200)
        #expect(throws: VirtualDisplayOperationError.self) {
            try evaluator.createRequest(draft, serial: 1, enableImmediately: false)
        }
    }
}
