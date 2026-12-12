/// Discover with VirtualDisplayCapability.allCases or swift run DisplayHostAcceptance --list-capabilities.
/// Access describes the repository's integration level. It does not predict support on a particular Mac.
package enum VirtualDisplayCapability: String, CaseIterable, Sendable {
    package enum Access: String, Sendable {
        /// Used by the application. Check the device and read back the selected mode.
        case application
        /// The host can submit a request. Its visible effect is unconfirmed.
        case hostRequest
        /// Internal SkyLight display lifecycle, exercised by opt-in native acceptance.
        case skyLightRuntime
        /// SkyLight fields with model-level evidence only.
        case skyLightModel
    }

    case liveModeUpdates, automaticHiDPI, portrait, displayP3, hdr, referenceHDR
    case rotationRequest, refreshDeadline, displayInfo
    case independentPixelAndPointSizes, nativeAndPreferredModes, customScale, liveScaleUpdates
    case rotationMask, modeOptions, displayConfiguration

    package var access: Access {
        switch self {
        case .liveModeUpdates, .automaticHiDPI, .portrait, .displayP3, .hdr, .referenceHDR: .application
        case .rotationRequest, .refreshDeadline, .displayInfo: .hostRequest
        case .independentPixelAndPointSizes, .nativeAndPreferredModes, .customScale, .liveScaleUpdates: .skyLightRuntime
        case .rotationMask, .modeOptions, .displayConfiguration: .skyLightModel
        }
    }

    /// Searchable Swift symbols in this package.
    package var entryPoint: String {
        switch self {
        case .liveModeUpdates: "VirtualDisplayRuntimeDescriptor.canUpdateModes(to:), VirtualDisplayRuntimeHandling.updateModes(_:)"
        case .automaticHiDPI: "VirtualDisplayRuntimeDescriptor.automaticHiDPI, VirtualDisplaySize.supportsAutomaticHiDPI(physicalSize:)"
        case .portrait: "VirtualDisplayRuntimeMode.width, height"
        case .displayP3: "VirtualDisplayColorMode.displayP3"
        case .hdr: "VirtualDisplayColorMode.hdr"
        case .referenceHDR: "VirtualDisplayColorMode.referenceHDR"
        case .rotationRequest: "VirtualDisplayTiming.rotation"
        case .refreshDeadline: "VirtualDisplayTiming.refreshDeadline"
        case .displayInfo: "VirtualDisplayInfo.manufactureYear, manufactureWeek"
        case .independentPixelAndPointSizes: "SkyLightDisplayMode.sizeInPixels, sizeInPoints"
        case .nativeAndPreferredModes: "SkyLightDisplaySettings.nativeMode, preferredMode, optionalModes"
        case .customScale: "SkyLightDisplayMode.init(sizeInPoints:scale:refreshRate:), SkyLightVirtualDisplay.init(configuration:preferred:alternatives:)"
        case .liveScaleUpdates: "SkyLightVirtualDisplay.apply(preferred:alternatives:)"
        case .rotationMask: "SkyLightDisplaySettings.rotations"
        case .modeOptions: "SkyLightDisplayMode.options, eotf, refreshDeadline"
        case .displayConfiguration: "SkyLightDisplayConfiguration.type, subtype, uti, options, chromaticities"
        }
    }
}
