import CoreGraphics
import Testing
import VoidDisplayCapabilities

@Suite("Virtual display capability catalog")
struct VirtualDisplayCapabilityTests {
    @Test func onlyProductFeaturesAreListedAsApplicationControls() {
        let all = VirtualDisplayCapability.allCases
        #expect(all.filter { $0.access == .application } == [
            .liveModeUpdates, .automaticHiDPI, .portrait, .displayP3, .hdr, .referenceHDR
        ])
        #expect(all.filter { $0.access == .hostRequest } == [.rotationRequest, .refreshDeadline, .displayInfo])
        #expect(all.filter { $0.access == .skyLightRuntime } == [
            .independentPixelAndPointSizes, .nativeAndPreferredModes, .customScale, .liveScaleUpdates
        ])
        #expect(all.filter { $0.access == .skyLightModel } == [.rotationMask, .modeOptions, .displayConfiguration])
        #expect(all.allSatisfy { !$0.entryPoint.isEmpty })
    }

    @Test func automaticHiDPIUsesTheCreationLimitAndStrictDensityCutoff() {
        let pixels = VirtualDisplaySize(width: 2400, height: 1600)
        #expect(!pixels.supportsAutomaticHiDPI(physicalSize: CGSize(width: 381, height: 254)))
        #expect(pixels.supportsAutomaticHiDPI(physicalSize: CGSize(width: 378, height: 252)))
    }
}
