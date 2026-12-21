import CoreGraphics
import Foundation
import VoidDisplayFoundation
import VoidDisplayRuntime
import VoidDisplayVirtualDisplay

import VoidDisplayInterface

extension DisplayRuntimeSnapshot {
    func output(for panel: PhysicalDisplaySnapshot) -> DisplaySurface? {
        guard let surface = surfaces.first(where: {
            $0.currentDisplayID == panel.displayID && $0.catalog?.connectionID == panel.connectionID
        }), surface.catalog?.mirrorsDisplayID == panel.mirrorsDisplayID,
           surface.catalog?.isActive == panel.isActive else { return nil }
        return surfaces.physicalOutput(for: surface)
    }

    func sharingOutput(for panel: PhysicalDisplaySnapshot) -> CGDirectDisplayID? {
        guard let id = output(for: panel)?.currentDisplayID else { return nil }
        let owner = DisplaySurfaceIdentity.physicalConnection(panel.connectionID)
        guard !consumerLeases.contains(where: {
            $0.kind == .lanWebView && $0.resolvedDisplayID == id && $0.surfaceIdentity != owner
                && ($0.state.contributesDemand || $0.state == .restarting)
        }) else { return nil }
        return id
    }
}

package enum DisplayItemMapper {
    @MainActor
    static func buildItems(
        snapshot: DisplayRuntimeSnapshot,
        physicalDisplays: [PhysicalDisplaySnapshot],
        virtualDisplay: VirtualDisplayController,
        sharing: SharingController,
        capture: CaptureController,
        displayRuntime: DisplayRuntime,
        wallpaper: (any DisplayWallpaperProviding)? = nil,
        inFlight: Set<MediaOperation> = []
    ) -> [DisplayItem] {
        var items: [DisplayItem] = []
        let companionCoordinator = virtualDisplay.companionCoordinator
        let managedDisplayIDs = Set(snapshot.virtualDisplay.managedDisplays.map(\.displayID))

        let visiblePhysical = physicalDisplays
            .filter { !managedDisplayIDs.contains($0.displayID) && $0.hardwareFormFactor != .virtualCanvas }
            .sorted { lhs, rhs in
                if lhs.isBuiltIn != rhs.isBuiltIn { return !lhs.isBuiltIn }
                return lhs.displayID < rhs.displayID
            }

        for physical in visiblePhysical {
            let hasCompanion = snapshot.output(for: physical)?.managedVirtualDisplay?.isCompanion == true
            let profile = physical.preferenceKey.flatMap { companionCoordinator?.repository.profile(for: $0) }
            let isEnhanceable = !physical.isBuiltIn && (physical.clarityKind == .enhanceableNonRetina || hasCompanion)
            let kind: DisplayKind
            if physical.isBuiltIn {
                kind = .builtInRetina
            } else if isEnhanceable {
                kind = .externalEnhanceable
            } else {
                kind = .externalNativeRetina
            }

            let original = hasCompanion ? companionCoordinator?.originalPanel(for: physical.connectionID) ?? physical : physical
            let diagonal = original.physicalDiagonalInches ?? companionCoordinator?.correctedDiagonal(for: physical.connectionID)
            let active = hasCompanion ? companionCoordinator?.currentMode(for: physical.connectionID) : nil
            let logicalW = active?.width ?? physical.logicalWidth
            let logicalH = active?.height ?? physical.logicalHeight
            let pixelW = active.map { $0.width * ($0.enableHiDPI ? 2 : 1) } ?? physical.pixelWidth
            let pixelH = active.map { $0.height * ($0.enableHiDPI ? 2 : 1) } ?? physical.pixelHeight
            let isHiDPI = hasCompanion ? active?.enableHiDPI == true : pixelW > logicalW || pixelH > logicalH
            let output = snapshot.sharingOutput(for: physical)
            let isSharing = output.map { sharing.isDisplaySharing(displayID: $0) } ?? false
            let isStarting = output.map { sharing.isStarting(displayID: $0) } ?? false
            let viewerCount = output.flatMap { sharing.sharingClientCounts[$0] } ?? 0
            let isAvailable = output != nil
            let canCorrectSize = isEnhanceable && original.physicalDiagonalInches == nil
                && DisplayModePolicy.panelTarget(original) != nil
            let scales = isEnhanceable ? DisplayModePolicy.externalScales(
                for: original, diagonalInches: diagonal, preferred: profile?.preferredScale
            ).map(DisplayScale.init) : []

            let reason: String?
            if !isAvailable {
                reason = String(localized: "Display is not available for sharing.")
            } else if isEnhanceable && scales.isEmpty && !(canCorrectSize && diagonal == nil) {
                reason = String(localized: "No supported workspace fits this target.")
            } else {
                reason = nil
            }
            items.append(
                DisplayItem(
                    id: "physical-\(physical.connectionID.uuidString)",
                    kind: kind,
                    hardwareFormFactor: .init(physical.hardwareFormFactor),
                    name: physical.displayName,
                    logicalWidth: max(1, logicalW),
                    logicalHeight: max(1, logicalH),
                    pixelWidth: max(1, pixelW),
                    pixelHeight: max(1, pixelH),
                    refreshRateHz: active?.refreshRate ?? physical.refreshRateMilliHertz.map { Double($0) / 1000 },
                    diagonalInches: diagonal.map { ($0 * 10).rounded() / 10 },
                    isHiDPI: isHiDPI,
                    isEnabled: isAvailable,
                    primary: PrimaryDisplayPresentation(physical: physical, snapshot: snapshot),
                    isPreviewing: false,
                    isSharing: isSharing,
                    isTransitionBusy: isStarting || displayRuntime.isConsumerTransitionBusy(surfaceIdentity: .physicalConnection(physical.connectionID)),
                    viewerCount: viewerCount,
                    hasShareLink: isSharing && output.flatMap { sharing.sharePageAddress(for: $0) } != nil,
                    wallpaperURL: output.flatMap { wallpaper?.wallpaperURL(for: $0) },
                    scales: scales,
                    panelWidth: original.panelPixelWidth,
                    panelHeight: original.panelPixelHeight,
                    isWebViewStarting: inFlight.contains(.init(target: .physical(physical.connectionID), kind: .sharing)) || isStarting,
                    unavailableReason: reason,
                    canRememberOnReconnect: physical.preferenceKey != nil,
                    canCorrectPhysicalSize: canCorrectSize,
                    hasCompanion: hasCompanion,
                    currentMode: active.map(DisplayMode.init),
                    preferredScale: scales.first,
                    rememberOnReconnect: physical.preferenceKey != nil && (profile?.rememberOnReconnect ?? true),
                    hasPendingChanges: false,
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
            let activity = DisplayActivityPresentation(surface: surface, snapshot: snapshot)
            let isRunning = surface?.isManagedOutputRunning == true
            let displayID = isRunning ? surface?.currentDisplayID : nil
            // A sibling rebuild can change readback between controller refreshes. Take the
            // mode list, selection and generation together from this runtime observation.
            let live = isRunning ? surface?.managedVirtualDisplay : nil
            let modes = live?.activeModes.map(VirtualDisplayConfig.ModeConfig.init(observation:)) ?? []
            let current = live?.currentMode.map(VirtualDisplayConfig.ModeConfig.init(observation:))
            var active = virtualDisplay.managedDisplays.first {
                $0.configId == config.id && $0.displayID == displayID && $0.generation == live?.generation
            }?.activeConfig
            // Login preferences never change the host's display specification.
            active?.restoreOnLogin = config.restoreOnLogin
            let spec = active ?? config
            let primaryMode = current ?? modes.first ?? spec.effectiveModes[0]
            let livePhysical = displayID.flatMap { id in physicalDisplays.first { $0.displayID == id } }
            let logicalW = current?.width ?? livePhysical?.logicalWidth ?? surface?.catalog?.logicalWidth ?? primaryMode.width
            let logicalH = current?.height ?? livePhysical?.logicalHeight ?? surface?.catalog?.logicalHeight ?? primaryMode.height
            let scale = primaryMode.enableHiDPI ? 2 : 1
            let pixelW = current.map { $0.width * scale } ?? livePhysical?.pixelWidth ?? surface?.catalog?.pixelWidth ?? logicalW * scale
            let pixelH = current.map { $0.height * scale } ?? livePhysical?.pixelHeight ?? surface?.catalog?.pixelHeight ?? logicalH * scale
            let isHiDPI = pixelW > logicalW || pixelH > logicalH
            let hz = current?.refreshRate
                ?? (livePhysical?.refreshRateMilliHertz ?? surface?.catalog?.refreshRateMilliHertz).map { Double($0) / 1000 }
                ?? (isRunning ? nil : primaryMode.refreshRate)
            let diagMM = hypot(Double(spec.physicalWidth), Double(spec.physicalHeight))
            let inches = ((diagMM / 25.4) * 10).rounded() / 10
            let isSharing = displayID.map { sharing.isDisplaySharing(displayID: $0) } ?? false
            let isPreviewing = displayID.map { id in
                capture.screenPreviewSessions.contains { $0.displayID == id }
            } ?? false
            let viewerCount = displayID.flatMap { sharing.sharingClientCounts[$0] } ?? 0

            let isTransitionBusy = displayRuntime.isConsumerTransitionBusy(
                surfaceIdentity: .managedVirtualDisplay(configID: config.id)
            ) || virtualDisplay.isRebuilding(configId: config.id)

            items.append(
                DisplayItem(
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
                    primary: PrimaryDisplayPresentation(independent: config.id, snapshot: snapshot),
                    isPreviewing: isPreviewing || activity.isPreviewing,
                    isSharing: isSharing || activity.isSharing,
                    isTransitionBusy: isTransitionBusy,
                    viewerCount: max(viewerCount, activity.viewerCount),
                    hasShareLink: isSharing && displayID.flatMap { sharing.sharePageAddress(for: $0) } != nil,
                    wallpaperURL: displayID.flatMap { wallpaper?.wallpaperURL(for: $0) },
                    panelWidth: spec.rendering.targetPixels.map { Int($0.width) },
                    panelHeight: spec.rendering.targetPixels.map { Int($0.height) },
                    isPreviewStarting: inFlight.contains(.init(target: .independent(config.id), kind: .preview)) || activity.isPreviewStarting || displayID.map { capture.isStarting(displayID: $0) } == true,
                    isWebViewStarting: inFlight.contains(.init(target: .independent(config.id), kind: .sharing)) || activity.isWebViewStarting || displayID.map { sharing.isStarting(displayID: $0) } == true,
                    isToggling: activity.isStarting,
                    isRebuilding: virtualDisplay.isRebuilding(configId: config.id),
                    statusLabel: activity.statusLabel,
                    accessibilitySummary: activity.accessibilitySummary,
                    unavailableReason: activity.unavailableReason,
                    virtualConfig: .init(config),
                    generation: live?.generation,
                    currentMode: current.map { actual in
                        DisplayMode(modes.first { $0.matches(actual) } ?? actual)
                    },
                    preferredScale: nil,
                    rememberOnReconnect: false,
                    hasPendingChanges: spec != config || (!modes.isEmpty && modes != config.effectiveModes),
                    hasRecentApplySuccess: virtualDisplay.hasRecentApplySuccess(configId: config.id),
                    rebuildFailureMessage: virtualDisplay.rebuildFailureMessage(configId: config.id),
                    registeredModes: modes.map(DisplayMode.init)
                )
            )
        }

        return items
    }
}

private extension VirtualDisplayConfig.ModeConfig {
    init(observation mode: DisplayRuntimeVirtualDisplayMode) {
        self.init(width: mode.width, height: mode.height, refreshRate: mode.refreshRate, enableHiDPI: mode.enableHiDPI)
    }
}

private extension DisplayFormFactor {
    init(_ form: DisplayHardwareFormFactor) {
        switch form {
        case .macBookBuiltIn: self = .macBookBuiltIn
        case .desktopBuiltIn: self = .desktopBuiltIn
        case .externalMonitor: self = .externalMonitor
        case .virtualCanvas: self = .virtualCanvas
        }
    }
}

extension DisplayScale {
    init(_ scale: ExternalHiDPILogicalScale) {
        self.init(logicalWidth: scale.logicalWidth, logicalHeight: scale.logicalHeight, label: scale.label,
                  backingPixelWidth: scale.backingPixelWidth, backingPixelHeight: scale.backingPixelHeight)
    }
}
