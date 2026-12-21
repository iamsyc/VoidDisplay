@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
import Testing
import VoidDisplayCapabilities

@MainActor
struct DisplayModePolicyTests {

    @Test func maxPixelDimensionsReflectsHiDPIAndRejectsInvalidValues() {
        let empty = DisplayModePolicy.maxPixelDimensions(for: [])
        #expect(empty == .invalidValues)

        let normal = DisplayModePolicy.maxPixelDimensions(
            for: [.init(width: 2560, height: 1440, refreshRate: 60, enableHiDPI: false)]
        )
        #expect(normal == .resolved(width: 2560, height: 1440))

        let hiDPI = DisplayModePolicy.maxPixelDimensions(
            for: [.init(width: 2560, height: 1440, refreshRate: 60, enableHiDPI: true)]
        )
        #expect(hiDPI == .resolved(width: 5120, height: 2880))

        let oversizedHiDPI = DisplayModePolicy.maxPixelDimensions(
            for: [.init(width: 5000, height: 3000, refreshRate: 60, enableHiDPI: true)]
        )
        #expect(oversizedHiDPI == .invalidValues)
    }

    @Test func maxPixelDimensionsRejectsEveryInvalidMode() {
        let valid = ResolutionSelection(width: 1920, height: 1080, enableHiDPI: false)
        let invalidModes: [ResolutionSelection] = [
            .init(width: 0, height: 1080),
            .init(width: -1, height: 1080),
            .init(width: 1920, height: 0),
            .init(width: Int.max, height: Int.max),
            .init(width: 8193, height: 1, enableHiDPI: false),
            .init(width: 1, height: 4097, enableHiDPI: true),
            .init(width: 1920, height: 1080, refreshRate: 0),
            .init(width: 1920, height: 1080, refreshRate: .infinity),
            .init(width: 1920, height: 1080, refreshRate: -.infinity),
            .init(width: 1920, height: 1080, refreshRate: .nan)
        ]
        for invalid in invalidModes {
            #expect(DisplayModePolicy.maxPixelDimensions(for: [valid, invalid]) == .invalidValues)
        }
    }

    @Test func customModeCanBeEditedAtNativeLimit() {
        var modes = [ResolutionSelection(width: 8192, height: 8192, refreshRate: 60)]
        #expect(DisplayModePolicy.maxPixelDimensions(for: modes) == .invalidValues)
        modes[0].enableHiDPI = false
        #expect(DisplayModePolicy.maxPixelDimensions(for: modes) == .resolved(width: 8192, height: 8192))
    }

    @Test func sameDiagonalHasDifferentWorkspacesForAspectAndOrientation() throws {
        let wide = recommendations(1920, 1080)
        let tall = recommendations(1920, 1200)
        let portrait = recommendations(1200, 1920)
        #expect(!wide.isEmpty && !tall.isEmpty)
        #expect(wide.first?.width == 1600 && wide.first?.height == 900)
        #expect(wide != tall)
        #expect(wide.allSatisfy { $0.width * 9 == $0.height * 16 })
        #expect(tall.allSatisfy { $0.width * 10 == $0.height * 16 })
        #expect(portrait.map(\.width) == tall.map(\.height))
        #expect(portrait.map(\.height) == tall.map(\.width))
        #expect(wide.allSatisfy { $0.enableHiDPI })
        #expect(Set(wide).count == wide.count)
        let first = try #require(wide.first)
        #expect(wide.contains { $0.width > first.width })
    }

    @Test func preciseSupportedPreferenceWinsAndOversizedOneCannotBypassLimits() {
        let target = VirtualDisplaySize(width: 3840, height: 2160)
        var preferred = VirtualDisplayConfig.ModeConfig(width: 1648, height: 927, refreshRate: 59.94, enableHiDPI: true)
        let choices = DisplayModePolicy.suggestions(
            target: target, diagonalInches: 27, refreshRate: 59.94, hiDPI: true, preferred: preferred
        )
        #expect(choices.first == preferred)
        var equivalent = preferred
        equivalent.refreshRate = 60
        #expect(!DisplayModePolicy.allows([preferred, equivalent], rendering: .init(), physicalSize: .zero))
        preferred.width = 8192
        preferred.height = 4608
        let limited = DisplayModePolicy.suggestions(
            target: target, diagonalInches: 27, refreshRate: 60, hiDPI: true, preferred: preferred,
            pixelLimit: .init(width: 4096, height: 2304)
        )
        #expect(!limited.isEmpty)
        #expect(!limited.contains(preferred))
        #expect(limited.allSatisfy { $0.width * 2 <= 4096 && $0.height * 2 <= 2304 })
    }

    @Test func unsupportedTargetsNeverSubstituteAnUnrelatedResolution() {
        #expect(recommendations(3840, 0).isEmpty)
        #expect(recommendations(320, 240).isEmpty)
        #expect(recommendations(8192, 256).isEmpty)
        #expect(recommendations(8192, 4608).allSatisfy { $0.width <= 4096 && $0.height <= 4096 })
        let unmeasured = DisplayModePolicy.suggestions(
            target: .init(width: 1920, height: 1080), diagonalInches: nil, refreshRate: 60, hiDPI: true
        )
        #expect(unmeasured.first?.width == 1920 && unmeasured.first?.height == 1080)
    }

    @Test func externalRecommendationsUseNativePanelEvenWhenMirroringAnotherAspect() {
        var panel = PhysicalDisplaySnapshot(
            displayID: 3, displayName: "Panel", vendorNumber: 1, modelNumber: 2, serialNumber: 3, isBuiltIn: false,
            isMain: false, hardwareFormFactor: .externalMonitor, clarityKind: .enhanceableNonRetina,
            logicalWidth: 1600, logicalHeight: 900, pixelWidth: 3200, pixelHeight: 1800, backingScaleFactor: 2,
            refreshRateMilliHertz: 60_000, physicalDiagonalInches: nil, mirrorsDisplayID: 7, stableFingerprint: "panel"
        )
        #expect(DisplayModePolicy.externalScales(for: panel, diagonalInches: 14, preferred: nil).isEmpty)
        panel.panelPixelWidth = 1920
        panel.panelPixelHeight = 1200
        #expect(DisplayModePolicy.externalScales(for: panel, diagonalInches: nil, preferred: nil).isEmpty)
        let preferred = ExternalHiDPILogicalScale(logicalWidth: 1440, logicalHeight: 900)
        let choices = DisplayModePolicy.externalScales(for: panel, diagonalInches: 14, preferred: preferred)
        #expect(choices.first == preferred)
        #expect(choices.allSatisfy { $0.logicalWidth * 10 == $0.logicalHeight * 16 })
        #expect(choices.allSatisfy { $0.backingPixelWidth == $0.logicalWidth * 2 })
    }

    private func recommendations(_ width: UInt32, _ height: UInt32) -> [VirtualDisplayConfig.ModeConfig] {
        DisplayModePolicy.suggestions(
            target: .init(width: width, height: height), diagonalInches: 14, refreshRate: 60, hiDPI: true
        )
    }
}
