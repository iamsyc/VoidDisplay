import CoreGraphics
import Foundation
import VoidDisplayFoundation
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

package enum StudioDisplayKind: Equatable, Hashable {
    case externalEnhanceable
    case externalNativeRetina
    case builtInRetina
    case virtual(UUID)

    package var isVirtual: Bool {
        if case .virtual = self { return true }
        return false
    }

    package var virtualConfigID: UUID? {
        if case .virtual(let id) = self { return id }
        return nil
    }
}

package struct StudioDisplayItem: Identifiable, Equatable {
    package let id: String
    package let kind: StudioDisplayKind
    package let hardwareFormFactor: DisplayHardwareFormFactor
    package let name: String
    package let logicalWidth: Int
    package let logicalHeight: Int
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let refreshRateHz: Int
    package let diagonalInches: Double
    package let isHiDPI: Bool
    package let isEnabled: Bool
    package let isPrimary: Bool
    package let isPreviewing: Bool
    package let isSharing: Bool
    package let isTransitionBusy: Bool
    package let viewerCount: Int
    package let shareAddress: String?
    package let displayID: CGDirectDisplayID?
    package let virtualConfig: VirtualDisplayConfig?
    package let physicalSnapshot: PhysicalDisplaySnapshot?
    package let rememberOnReconnect: Bool
    package let hasRecentApplySuccess: Bool
    package let rebuildFailureMessage: String?

    package var logicalResolutionText: String {
        "\(logicalWidth) × \(logicalHeight)"
    }

    package var nativeResolutionText: String {
        "\(pixelWidth) × \(pixelHeight)"
    }

    package var specSummaryText: String {
        "\(logicalResolutionText) · \(refreshRateHz) Hz"
    }

    package let registeredModes: [VirtualDisplayConfig.ModeConfig]

    package var hasMultipleRegisteredModes: Bool {
        registeredModes.count > 1
    }
}

package enum StudioWindowMode: Equatable {
    case inspect
    case create
    case edit(UUID)
}

package struct StudioDevicePreset: Identifiable, Equatable {
    package let id: String
    package let shortLabel: String
    package let inches: Double
    package let defaultName: String
    package let width: Int
    package let height: Int
    package let refreshRateHz: Int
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

package struct StudioCreateDraft: Equatable {
    package var presetID: String = "13"
    package var name: String = StudioDevicePreset.all[0].defaultName
    package var nameEdited = false
    package var inches: Double = 13.3
    package var width: Int = 1440
    package var height: Int = 900
    package var refreshRateHz: Int = 60
    package var enableHiDPI: Bool = true
    package var rendering = VirtualDisplayRendering()

    package var effectiveHiDPI: Bool {
        let mm = physicalSizeMillimeters
        let mode = VirtualDisplayConfig.ModeConfig(
            width: width, height: height, refreshRate: Double(refreshRateHz), enableHiDPI: enableHiDPI
        )
        return rendering.effectiveModes([mode], physicalSize: CGSize(width: mm.width, height: mm.height))[0].enableHiDPI
    }

    package mutating func transpose() {
        (width, height) = (height, width)
    }

    package var physicalSizeMillimeters: (width: Int, height: Int) {
        StudioStageGeometry.physicalMillimeters(diagonalInches: inches, width: width, height: height)
    }

    package var renderResolutionText: String {
        guard (1...8192).contains(width), (1...8192).contains(height) else { return "—" }
        let scale = effectiveHiDPI ? 2 : 1
        return "\(width * scale) × \(height * scale)"
    }

    package mutating func applyPreset(_ preset: StudioDevicePreset) {
        presetID = preset.id
        inches = preset.inches
        let portrait = height > width
        width = portrait ? preset.height : preset.width
        height = portrait ? preset.width : preset.height
        refreshRateHz = preset.refreshRateHz
        if !nameEdited {
            name = preset.defaultName
        }
    }
}

package struct StudioEditDraft: Equatable {
    package let configID: UUID
    package var name: String
    package var inches: Double
    package var serialNumber: Int
    package var modes: [VirtualDisplayConfig.ModeConfig]
    package var rendering: VirtualDisplayRendering
    private var originalSize: CGSize
    private let originalInches: Double
    package var addWidth: Int = 1920
    package var addHeight: Int = 1080
    package var addRefreshRateHz: Int = 60
    package var addEnableHiDPI: Bool = true

    package init(config: VirtualDisplayConfig) {
        configID = config.id
        name = config.displayName
        serialNumber = Int(config.serialNum)
        modes = config.modes
        rendering = config.rendering
        originalSize = config.physicalSize
        if config.physicalHeight > config.physicalWidth {
            (addWidth, addHeight) = (addHeight, addWidth)
        }
        let diagMM = hypot(Double(max(1, config.physicalWidth)), Double(max(1, config.physicalHeight)))
        originalInches = (diagMM / 25.4 * 10).rounded() / 10
        inches = originalInches
    }

    package mutating func transpose() {
        originalSize = CGSize(width: originalSize.height, height: originalSize.width)
        for index in modes.indices {
            let mode = modes[index]
            modes[index].width = mode.height
            modes[index].height = mode.width
        }
        (addWidth, addHeight) = (addHeight, addWidth)
    }

    package var effectiveModes: [VirtualDisplayConfig.ModeConfig] {
        let mm = physicalSizeMillimeters
        return rendering.effectiveModes(modes, physicalSize: CGSize(width: mm.width, height: mm.height))
    }

    package var primaryMode: VirtualDisplayConfig.ModeConfig { effectiveModes[0] }

    package var newMode: VirtualDisplayConfig.ModeConfig {
        .init(width: addWidth, height: addHeight, refreshRate: Double(addRefreshRateHz), enableHiDPI: addEnableHiDPI)
    }

    package var canAddMode: Bool {
        guard (15...240).contains(addRefreshRateHz), min(addWidth, addHeight) >= 480,
              max(addWidth, addHeight) >= 640 else { return false }
        let mm = physicalSizeMillimeters
        let candidates = rendering.effectiveModes(modes + [newMode], physicalSize: CGSize(width: mm.width, height: mm.height))
        return rendering.validates(modes + [newMode]) && Set(candidates).count == candidates.count
    }

    package var physicalSizeMillimeters: (width: Int, height: Int) {
        // Editing modes alone must not recreate the host due to rounding the diagonal.
        if inches == originalInches {
            return (Int(originalSize.width), Int(originalSize.height))
        }
        return StudioStageGeometry.physicalMillimeters(
            diagonalInches: inches, width: Int(originalSize.width), height: Int(originalSize.height)
        )
    }
}

package enum StudioStageGeometry {
    package static func physicalMillimeters(diagonalInches: Double, width: Int, height: Int) -> (width: Int, height: Int) {
        let clampedDiag = max(4.0, diagonalInches)
        let w = Double(max(1, width))
        let h = Double(max(1, height))
        let hyp = hypot(w, h)
        let diagMM = clampedDiag * 25.4
        return (
            width: max(1, Int((diagMM * w / hyp).rounded())),
            height: max(1, Int((diagMM * h / hyp).rounded()))
        )
    }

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
        formFactor: DisplayHardwareFormFactor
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

package enum StudioDisplayMapper {
    @MainActor
    package static func buildItems(
        snapshot: DisplayRuntimeSnapshot,
        physicalDisplays: [PhysicalDisplaySnapshot],
        virtualDisplay: VirtualDisplayController,
        sharing: SharingController,
        capture: CaptureController,
        displayRuntime: DisplayRuntime
    ) -> [StudioDisplayItem] {
        var items: [StudioDisplayItem] = []
        let companionCoordinator = virtualDisplay.companionCoordinator
        let companionIDs = companionCoordinator?.activeCompanionDisplayIDs ?? []
        let managedDisplayIDs = Set(virtualDisplay.managedDisplays.map(\.displayID))
        let excludedPhysicalIDs = managedDisplayIDs.union(companionIDs)

        let visiblePhysical = physicalDisplays
            .filter { !excludedPhysicalIDs.contains($0.displayID) && $0.hardwareFormFactor != .virtualCanvas }
            .sorted { lhs, rhs in
                if lhs.isBuiltIn != rhs.isBuiltIn { return !lhs.isBuiltIn }
                return lhs.displayID < rhs.displayID
            }

        for physical in visiblePhysical {
            let companion = companionCoordinator?.activeCompanionByPhysicalDisplayID[physical.displayID]
            let profile = companionCoordinator?.repository.profile(for: physical.stableFingerprint)
            let isEnhanceable = !physical.isBuiltIn && (physical.clarityKind == .enhanceableNonRetina || companion != nil)
            let kind: StudioDisplayKind
            if physical.isBuiltIn {
                kind = .builtInRetina
            } else if isEnhanceable {
                kind = .externalEnhanceable
            } else {
                kind = .externalNativeRetina
            }

            let logicalW = companion?.scale.logicalWidth ?? physical.logicalWidth
            let logicalH = companion?.scale.logicalHeight ?? physical.logicalHeight
            let pixelW = companion?.scale.backingPixelWidth ?? physical.pixelWidth
            let pixelH = companion?.scale.backingPixelHeight ?? physical.pixelHeight
            let isHiDPI = physical.isBuiltIn
                || physical.clarityKind == .nativeRetina
                || companion != nil
            let effectiveShareDisplayID = companion?.displayID ?? physical.displayID
            let isSharing = sharing.isDisplaySharing(displayID: effectiveShareDisplayID)
                || sharing.isDisplaySharing(displayID: physical.displayID)
            let activeShareDisplayID = sharing.isDisplaySharing(displayID: effectiveShareDisplayID)
                ? effectiveShareDisplayID
                : physical.displayID
            let viewerCount = sharing.sharingClientCounts[activeShareDisplayID] ?? 0
            let shareAddress = isSharing ? sharing.sharePageAddress(for: activeShareDisplayID) : nil

            items.append(
                StudioDisplayItem(
                    id: "physical-\(physical.displayID)",
                    kind: kind,
                    hardwareFormFactor: physical.hardwareFormFactor,
                    name: physical.displayName,
                    logicalWidth: max(1, logicalW),
                    logicalHeight: max(1, logicalH),
                    pixelWidth: max(1, pixelW),
                    pixelHeight: max(1, pixelH),
                    refreshRateHz: max(1, Int((Double(physical.refreshRateMilliHertz ?? 60_000) / 1000.0).rounded())),
                    diagonalInches: ((physical.physicalDiagonalInches ?? 14.0) * 10).rounded() / 10,
                    isHiDPI: isHiDPI,
                    isEnabled: true,
                    isPrimary: physical.isMain,
                    isPreviewing: false,
                    isSharing: isSharing,
                    isTransitionBusy: sharing.isStarting(displayID: activeShareDisplayID),
                    viewerCount: viewerCount,
                    shareAddress: shareAddress,
                    displayID: effectiveShareDisplayID,
                    virtualConfig: nil,
                    physicalSnapshot: physical,
                    rememberOnReconnect: profile?.rememberOnReconnect ?? true,
                    hasRecentApplySuccess: false,
                    rebuildFailureMessage: nil,
                    registeredModes: []
                )
            )
        }

        let managedByConfig = Dictionary(
            snapshot.surfaces.compactMap { surface -> (UUID, DisplaySurface)? in
                guard surface.kind == .managedVirtualDisplay,
                      !surface.isAuxiliary,
                      let managed = surface.managedVirtualDisplay
                else { return nil }
                return (managed.configID, surface)
            },
            uniquingKeysWith: { first, _ in first }
        )

        for config in virtualDisplay.displayConfigs {
            let surface = managedByConfig[config.id]
            let displayID = virtualDisplay.runtimeDisplayID(for: config.id) ?? surface?.currentDisplayID
            let isRunning = virtualDisplay.isVirtualDisplayRunning(configId: config.id)
                || (surface?.managedVirtualDisplay?.isRunning ?? false)
            // A saved-only edit must not replace the menu of modes on the running display.
            let active = virtualDisplay.managedDisplays.first { $0.configId == config.id }?.descriptor
            let modes = active?.modes.map {
                VirtualDisplayConfig.ModeConfig(width: $0.width, height: $0.height,
                                                refreshRate: $0.refreshRate, enableHiDPI: $0.isHiDPI)
            } ?? config.effectiveModes
            let primaryMode = modes[0]
            let livePhysical = displayID.flatMap { id in physicalDisplays.first { $0.displayID == id } }
            let logicalW = livePhysical?.logicalWidth ?? surface?.catalog?.logicalWidth ?? primaryMode.width
            let logicalH = livePhysical?.logicalHeight ?? surface?.catalog?.logicalHeight ?? primaryMode.height
            let pixelW = livePhysical?.pixelWidth ?? surface?.catalog?.pixelWidth ?? (primaryMode.enableHiDPI ? logicalW * 2 : logicalW)
            let pixelH = livePhysical?.pixelHeight ?? surface?.catalog?.pixelHeight ?? (primaryMode.enableHiDPI ? logicalH * 2 : logicalH)
            let isHiDPI: Bool = if isRunning, livePhysical != nil || surface?.catalog != nil {
                pixelW > logicalW || pixelH > logicalH
            } else {
                primaryMode.enableHiDPI
            }
            let hz = (livePhysical?.refreshRateMilliHertz ?? surface?.catalog?.refreshRateMilliHertz)
                .map { max(1, Int((Double($0) / 1000.0).rounded())) }
                ?? max(1, Int(primaryMode.refreshRate.rounded()))
            let diagMM = hypot(Double(max(1, config.physicalWidth)), Double(max(1, config.physicalHeight)))
            let inches = ((diagMM / 25.4) * 10).rounded() / 10
            let isSharing = displayID.map { sharing.isDisplaySharing(displayID: $0) } ?? false
            let isPreviewing = displayID.map { id in
                capture.screenPreviewSessions.contains { $0.displayID == id }
            } ?? false
            let viewerCount = displayID.flatMap { sharing.sharingClientCounts[$0] } ?? 0
            let shareAddress = isSharing ? displayID.flatMap { sharing.sharePageAddress(for: $0) } : nil
            let isMain: Bool = surface?.catalog?.isMain
                ?? (displayID.map { CGDisplayIsMain($0) != 0 } ?? false)
            let isTransitionBusy = displayRuntime.isConsumerTransitionBusy(
                surfaceIdentity: .managedVirtualDisplay(configID: config.id)
            ) || virtualDisplay.isRebuilding(configId: config.id)

            items.append(
                StudioDisplayItem(
                    id: "virtual-\(config.id.uuidString)",
                    kind: .virtual(config.id),
                    hardwareFormFactor: .virtualCanvas,
                    name: config.displayName,
                    logicalWidth: max(1, logicalW),
                    logicalHeight: max(1, logicalH),
                    pixelWidth: max(1, pixelW),
                    pixelHeight: max(1, pixelH),
                    refreshRateHz: hz,
                    diagonalInches: inches,
                    isHiDPI: isHiDPI,
                    isEnabled: isRunning,
                    isPrimary: isMain,
                    isPreviewing: isPreviewing,
                    isSharing: isSharing,
                    isTransitionBusy: isTransitionBusy,
                    viewerCount: viewerCount,
                    shareAddress: shareAddress,
                    displayID: displayID,
                    virtualConfig: config,
                    physicalSnapshot: nil,
                    rememberOnReconnect: config.desiredEnabled,
                    hasRecentApplySuccess: virtualDisplay.hasRecentApplySuccess(configId: config.id),
                    rebuildFailureMessage: virtualDisplay.rebuildFailureMessage(configId: config.id),
                    registeredModes: modes
                )
            )
        }

        return items
    }
}
