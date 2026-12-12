import VoidDisplayCapabilities
import CoreGraphics
import Foundation
import Testing
import VoidDisplayVirtualDisplay
@testable import VoidDisplayVirtualDisplayHost

/// Only build descriptors and settings here. Creating a CGVirtualDisplay is a signed acceptance action.
@MainActor
@Suite("Virtual display host settings")
struct VirtualDisplayHostSettingsTests {
    private func descriptor(
        color: VirtualDisplayColorMode = .sRGB, auto: Bool = false,
        width: UInt32 = 5120, height: UInt32 = 2880,
        timing: VirtualDisplayTiming = .init(), info: VirtualDisplayInfo = .init()
    ) -> VirtualDisplayRuntimeDescriptor {
        .init(name: "Test", serialNumber: 41, physicalSize: CGSize(width: 310, height: 174),
              maximumPixelDimensions: .init(width: width, height: height),
              modes: [.init(width: 1200, height: 800, refreshRate: 60, isHiDPI: true)],
              colorMode: color, automaticHiDPI: auto, timing: timing, displayInfo: info)
    }

    @Test func immutablePixelBoundsStayFixedAcrossManualChangesAndDriveAutomaticDensity() {
        let original = descriptor()
        let smaller = descriptor(width: 2400, height: 1600)
        #expect(original.canUpdateModes(to: smaller))
        #expect(!smaller.canUpdateModes(to: original))
        #expect(original.canUpdateModes(to: descriptor(auto: true)))
        #expect(!original.canUpdateModes(to: descriptor(auto: true, width: 2400, height: 1600)))
        #expect(!original.canUpdateModes(to: descriptor(color: .displayP3)))
        #expect(original.applying(.init(smaller)).maximumPixelDimensions == original.maximumPixelDimensions)
    }

    @Test(arguments: [false, true])
    func mixedModeEnvelopeUsesTheResolvedScalePerEntry(automatic: Bool) {
        let request = VirtualDisplayRuntimeDescriptor(
            name: "Mixed", serialNumber: 42, physicalSize: CGSize(width: 310, height: 174),
            maximumPixelDimensions: .init(width: 5120, height: 2880),
            modes: [.init(width: 5120, height: 2880, refreshRate: 30, isHiDPI: false),
                    .init(width: 1200, height: 800, refreshRate: 60, isHiDPI: true)],
            automaticHiDPI: automatic
        )
        let settings = VirtualDisplayHost.makeSettings(.init(request), color: request.colorMode)
        #expect(settings.hiDPI == (automatic ? 2 : 1))
        #expect(settings.modes.map(\.width) == [5120, 2400, 1200])
        #expect(settings.modes.map(\.height) == [2880, 1600, 800])
        #expect(settings.modes.map(\.refreshRate) == [30, 60, 60])
    }

    @Test func displayInfoCrossesCreationPipeAndCannotChangeInPlace() throws {
        let request = descriptor(info: .init(manufactureYear: 2025, manufactureWeek: 19))
        let message = VirtualDisplayHostRequest(descriptor: request, preservedModes: [])
        let decoded = try JSONDecoder().decode(VirtualDisplayHostRequest.self, from: JSONEncoder().encode(message))
        let native = try VirtualDisplayHost.makeDescriptor(decoded.descriptor)
        #expect(native.displayInfo["DisplayYearManufacture"] as? Int == 2025)
        #expect(native.displayInfo["DisplayWeekManufacture"] as? Int == 19)
        #expect(!request.canUpdateModes(to: descriptor()))
        #expect(request.canUpdateModes(to: descriptor(timing: .init(rotation: .allowed), info: request.displayInfo)))
    }

    @Test func mutableTimingSurvivesUpdateAndCanBeResetWithoutLosingIdentity() throws {
        let original = descriptor(info: .init(manufactureYear: 2025))
        let next = descriptor(timing: .init(rotation: .allowed, refreshDeadline: 0.008), info: original.displayInfo)
        let data = try JSONEncoder().encode(VirtualDisplayHostModeUpdate(next))
        let decoded = try JSONDecoder().decode(VirtualDisplayHostModeUpdate.self, from: data)
        let native = VirtualDisplayHost.makeSettings(decoded, color: next.colorMode)
        #expect(native.rotation == 1)
        #expect(native.refreshDeadline == 0.008)
        #expect(original.applying(decoded) == next)
        let reset = VirtualDisplayHostModeUpdate(original)
        let defaults = VirtualDisplayHost.makeSettings(reset, color: original.colorMode)
        #expect(defaults.rotation == 0)
        #expect(defaults.refreshDeadline == 0)
        #expect(next.applying(reset) == original)
    }

    @Test func displayP3SpecifiesPrimariesAndD65() throws {
        let p3 = try VirtualDisplayHost.makeDescriptor(descriptor(color: .displayP3))
        #expect(p3.redPrimary == CGPoint(x: 0.680, y: 0.320))
        #expect(p3.greenPrimary == CGPoint(x: 0.265, y: 0.690))
        #expect(p3.bluePrimary == CGPoint(x: 0.150, y: 0.060))
        #expect(p3.whitePoint == CGPoint(x: 0.3127, y: 0.3290))
    }
}
