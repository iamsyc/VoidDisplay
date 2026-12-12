import CoreGraphics
import Foundation
@testable import SkyLightPrivate
import Testing
import VoidDisplayCapabilities

/// These tests instantiate system model objects in memory. They never create or configure a display.
@Suite("SkyLight virtual display models")
struct SkyLightDisplayTests {
    private let native: SkyLightDisplayMode

    init() throws {
        native = try SkyLightDisplayMode(sizeInPoints: .init(width: 3840, height: 2160), scale: 1, refreshRate: 60)
    }

    @Test(arguments: [2400, 2880, 3360])
    func independentPixelAndPointSizesSurviveSystemParsing(width: UInt32) throws {
        let mode = try SkyLightDisplayMode(
            sizeInPixels: .init(width: width, height: width / 16 * 9),
            sizeInPoints: .init(width: 1920, height: 1080),
            refreshRate: 59.94, eotf: 1, options: 3
        )
        let actual = try mode.systemRepresentation()
        #expect(actual["SLVirtualDisplayModeSizeInPixels"] as? [String: UInt32] == ["Width": width, "Height": width / 16 * 9])
        #expect(actual["SLVirtualDisplayModeSizeInPoints"] as? [String: UInt32] == ["Width": 1920, "Height": 1080])
        #expect(actual["SLVirtualDisplayModeRefreshRate"] as? Float == mode.refreshRate)
        #expect(actual["SLVirtualDisplayModeEOTF"] as? UInt == 1)
        #expect(actual["SLVirtualDisplayModeOptions"] as? UInt == 3)
    }

    @Test func nativePreferredAndOptionalModesRemainDistinct() throws {
        let preferred = try SkyLightDisplayMode(
            sizeInPixels: .init(width: 2880, height: 1620), sizeInPoints: .init(width: 1920, height: 1080),
            refreshRate: 60, eotf: 1, options: 3, refreshDeadline: 0.008
        )
        let optional = try SkyLightDisplayMode(
            sizeInPixels: .init(width: 1280, height: 720), sizeInPoints: .init(width: 1280, height: 720), refreshRate: 30
        )
        let settings = SkyLightDisplaySettings(nativeMode: native, preferredMode: preferred, optionalModes: [optional], rotations: 7)
        let actual = try settings.systemRepresentation()
        #expect(actual["SLVirtualDisplayNativeMode"] as? Int == 0)
        #expect(actual["SLVirtualDisplayPreferredMode"] as? Int == 1)
        #expect(actual["SLVirtualDisplayRotations"] as? UInt == 7)
        let modes = try #require(actual["SLVirtualDisplayModes"] as? [[String: Any]])
        #expect(modes.compactMap { ($0["SLVirtualDisplayModeSizeInPixels"] as? [String: Int])?["Width"] } == [3840, 2880, 1280])
        #expect(modes.compactMap { $0["SLVirtualDisplayModeOptions"] as? Int } == [0, 3, 0])
        let request = try #require(settings.dictionaryRepresentation["SLVirtualDisplayModes"] as? [[String: Any]])
        #expect(request[1]["SLVirtualDisplayModeRefreshDeadline"] as? Double == 0.008)
        // macOS 27.2.1 discards 0.008 on reimport. Report the OS value, never the request as a substitute.
        let reparsed = try preferred.systemRepresentation()
        let deadline = try #require(reparsed["SLVirtualDisplayModeRefreshDeadline"] as? Double)
        #expect(modes[1]["SLVirtualDisplayModeRefreshDeadline"] as? Double == deadline)
    }

    @Test func identicalPreferredModeUsesTheNativeIndex() throws {
        let settings = SkyLightDisplaySettings(nativeMode: native, preferredMode: native)
        let actual = try settings.systemRepresentation()
        #expect(actual["SLVirtualDisplayNativeMode"] as? Int == 0)
        #expect(actual["SLVirtualDisplayPreferredMode"] as? Int == 0)
        #expect((actual["SLVirtualDisplayModes"] as? [Any])?.count == 1)
        #expect(actual["SLVirtualDisplayRotations"] as? UInt == 0)
    }

    @Test func deviceMetadataAndChromaticitiesRoundTripIndependentlyOfModeOptions() throws {
        var config = SkyLightDisplayConfiguration(
            name: "Model test", vendorID: 0x3456, productID: 0x1234, serialNumber: 41,
            sizeInMillimeters: CGSize(width: 310, height: 174),
            maximumSizeInPixels: .init(width: 3840, height: 2160), chromaticities: .displayP3
        )
        #expect(config.dictionaryRepresentation["SLVirtualDisplayUTI"] == nil)
        config.type = 2
        config.subtype = 3
        config.uti = "public.display"
        config.options = 4
        let actual = try config.systemRepresentation()
        #expect(actual["SLVirtualDisplayOptions"] as? Int == 4)
        #expect(actual["SLVirtualDisplaySubType"] as? Int == 3)
        #expect(actual["SLVirtualDisplayUTI"] as? String == "public.display")
        #expect(NSDictionary(dictionary: actual).isEqual(to: config.dictionaryRepresentation))
    }

    @Test(arguments: [1.0, 1.2, 1.25, 4.0 / 3.0, 1.5, 1.75, 2.0, 2.25, 2.5, 3.0, 4.0])
    func scaledModesPairEachRatioWithItsNativeTiming(_ scale: Double) throws {
        let points = VirtualDisplaySize(width: 960, height: 540)
        let mode = try SkyLightDisplayMode(sizeInPoints: points, scale: scale, refreshRate: 60)
        let settings = try SkyLightDisplaySettings.scaled(preferred: mode, alternatives: [], limit: native.sizeInPixels)
        #expect(settings.preferredMode.sizeInPoints == points)
        #expect(settings.preferredMode.sizeInPixels.width == UInt32(960 * scale))
        #expect(settings.preferredMode.sizeInPixels.height == UInt32(540 * scale))
        #expect(settings.nativeMode.sizeInPoints == mode.sizeInPixels)
        #expect(settings.nativeMode.sizeInPixels == mode.sizeInPixels)
        #expect(settings.nativeMode.refreshRate == 60)
        #expect(settings.optionalModes.isEmpty)
        let actual = try settings.systemRepresentation()
        #expect(actual["SLVirtualDisplayPreferredMode"] as? Int == (scale == 1 ? 0 : 1))
    }

    @Test func strictModeListBelongsToDeviceAndReusesExistingTimings() throws {
        var config = SkyLightDisplayConfiguration(
            name: "Test", vendorID: 1, productID: 2, serialNumber: 3,
            sizeInMillimeters: .init(width: 310, height: 174),
            maximumSizeInPixels: native.sizeInPixels, chromaticities: .displayP3
        )
        config.options = 4
        let strict = config.strictModeList()
        #expect(config.options == 4)
        #expect(try strict.systemRepresentation()["SLVirtualDisplayOptions"] as? UInt == 0x204)
        let first = try SkyLightDisplayMode(sizeInPoints: .init(width: 1920, height: 1080), scale: 1.5, refreshRate: 60)
        let samePixels = try SkyLightDisplayMode(sizeInPoints: .init(width: 1440, height: 810), scale: 2, refreshRate: 60)
        let samePoints = try SkyLightDisplayMode(sizeInPoints: first.sizeInPoints, scale: 1.25, refreshRate: 60)
        let settings = try SkyLightDisplaySettings.scaled(
            preferred: first, alternatives: [samePixels, samePoints, samePoints, first], limit: native.sizeInPixels
        )
        let timing = try SkyLightDisplayMode(sizeInPixels: samePoints.sizeInPixels, sizeInPoints: samePoints.sizeInPixels, refreshRate: 60)
        #expect(settings.optionalModes == [samePixels, samePoints, timing])
        let values = try settings.systemRepresentation()
        let modes = try #require(values["SLVirtualDisplayModes"] as? [[String: Any]])
        #expect(modes.count == 5)
        #expect(modes.allSatisfy { $0["SLVirtualDisplayModeOptions"] as? Int == 0 })
    }

    @Test func windowScalePolicyStartsAtOne() {
        #expect(SkyLightDisplayMode.windowScaleRange.lowerBound == 1)
        #expect(SkyLightDisplayMode.windowScaleRange.contains(1))
    }

    @Test(arguments: [1.001, 4.01])
    func scaleInitializerRejectsUnsupportedOrNonIntegralDimensions(_ scale: Double) {
        #expect(throws: SkyLightModelError.self) {
            try SkyLightDisplayMode(sizeInPoints: .init(width: 1920, height: 1080), scale: scale, refreshRate: 60)
        }
    }

    @Test func rawModesRejectInconsistentGeometryAndRefreshRates() {
        let limit = native.sizeInPixels
        #expect(throws: SkyLightModelError.self) {
            try SkyLightDisplayMode(sizeInPixels: .init(width: 2400, height: 1351),
                                    sizeInPoints: .init(width: 1920, height: 1080), refreshRate: 60)
        }
        #expect(throws: SkyLightModelError.self) {
            try SkyLightDisplayMode(sizeInPixels: limit, sizeInPoints: .init(width: 768, height: 432), refreshRate: 60)
        }
        for rate in [Float.nan, 23] {
            #expect(throws: SkyLightModelError.self) {
                try SkyLightDisplayMode(sizeInPixels: limit, sizeInPoints: limit, refreshRate: rate)
            }
        }
    }

    @Test func pixelLimitAppliesToPreferredAndOptionalModes() throws {
        let limit = native.sizeInPixels
        let larger = try SkyLightDisplayMode(sizeInPixels: .init(width: 5120, height: 2880), sizeInPoints: limit, refreshRate: 60)
        #expect(throws: SkyLightModelError.self) {
            try SkyLightDisplaySettings.scaled(preferred: larger, alternatives: [], limit: limit)
        }
        #expect(throws: SkyLightModelError.self) {
            try SkyLightDisplaySettings.scaled(preferred: native, alternatives: [larger], limit: limit)
        }
    }
}
