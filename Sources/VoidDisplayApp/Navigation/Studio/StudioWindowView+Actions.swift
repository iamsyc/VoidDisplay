import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import SwiftUI
import VoidDisplayCapture
import VoidDisplayDesignSystem
import VoidDisplayFoundation
import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplaySharing
import VoidDisplaySupport
import VoidDisplayVirtualDisplay

extension StudioWindowView {
    var deckActions: StudioDeckActions {
        StudioDeckActions(
            onTogglePrimary: { item in
                Task { await handleTogglePrimary(item) }
            },
            onSetAsMain: { item in
                handleSetAsMain(item)
            },
            onTogglePreview: { item in
                Task { await handleTogglePreview(item) }
            },
            onToggleShare: { item in
                Task { await handleToggleShare(item) }
            },
            onSelectExternalScale: { item, scale in
                Task { await handleSelectExternalScale(item: item, scale: scale) }
            },
            onSelectRegisteredMode: { item, modeIndex in
                handleSelectRegisteredMode(item: item, modeIndex: modeIndex)
            },
            onToggleRememberOnReconnect: { item, remember in
                guard let physical = item.physicalSnapshot else { return }
                virtualDisplay.companionCoordinator?.setRememberOnReconnect(remember, for: physical.stableFingerprint)
                showToast(
                    remember
                        ? String(localized: "Auto-restore on reconnect enabled")
                        : String(localized: "Auto-restore on reconnect disabled")
                )
            },
            onToggleAutoRestore: { item, autoRestore in
                handleToggleAutoRestore(item: item, autoRestore: autoRestore)
            },
            onOpenFullEdit: { item in
                guard let config = item.virtualConfig else { return }
                editDraft = StudioEditDraft(config: config)
                mode = .edit(config.id)
            },
            onRequestDelete: { item in
                guard let config = item.virtualConfig else { return }
                if displayRuntime.requiresHeadlessLockoutConfirmation(for: config.id) {
                    headlessGuardRequest = .delete(config)
                } else {
                    deleteCandidate = config
                }
            },
            onOpenCreate: {
                createDraft = StudioCreateDraft()
                mode = .create
            },
            onRefreshLANAddress: {
                let ip = sharing.refreshLANAddress()
                showToast(
                    ip.map { String(format: String(localized: "Refreshed LAN address: %@"), $0) }
                        ?? String(localized: "No LAN IPv4 address available")
                )
            },
            onRotateShareToken: { item in
                guard let displayID = item.displayID else { return }
                do {
                    _ = try sharing.rotateShareCapability(for: displayID)
                    if let address = sharing.sharePageAddress(for: displayID) {
                        copyToPasteboard(address)
                    }
                    showToast(String(localized: "Rotated access link and copied to clipboard"))
                } catch {
                    actionAlert = UserFacingAlertState(
                        title: String(localized: "Rotate Link Failed"),
                        message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Could not rotate share link."))
                    )
                }
            },
            onCopyShareAddress: { address in
                copyToPasteboard(address)
                showToast(String(localized: "Copied share link"))
            },
            onOpenShareAddressInBrowser: { address in
                guard let url = URL(string: address) else { return }
                openURL(url)
            },
            onOpenPrivacySettings: {
                openScreenCapturePrivacySettings { url in openURL(url) }
            },
            onRecheckPermission: {
                Task { await handleRecheckPermission() }
            }
        )
    }

    func refreshPhysicalDisplaysZeroPermission() {
        physicalDisplays = physicalCatalogProvider.currentPhysicalDisplays()
    }

    func handleInspectKeyPress(
        _ press: KeyPress,
        items: [StudioDisplayItem],
        selectedItem: StudioDisplayItem?
    ) -> KeyPress.Result {
        guard mode == .inspect, displayRuntime.activeSafetyNet == nil else {
            return .ignored
        }
        guard press.modifiers.isEmpty else { return .ignored }
        let chars = press.characters.lowercased()
        if let digit = Int(chars), (1 ... 5).contains(digit) {
            let index = digit - 1
            guard items.indices.contains(index) else { return .ignored }
            selectedDisplayID = items[index].id
            permissionStripDisplayID = nil
            pendingPermissionAction = nil
            return .handled
        }
        switch chars {
        case "n":
            createDraft = StudioCreateDraft()
            mode = .create
            return .handled
        case " ":
            guard let selectedItem else { return .ignored }
            switch selectedItem.kind {
            case .externalEnhanceable, .virtual:
                Task { await handleTogglePrimary(selectedItem) }
                return .handled
            case .builtInRetina, .externalNativeRetina:
                return .ignored
            }
        case "p":
            guard let selectedItem, selectedItem.kind.isVirtual else { return .ignored }
            Task { await handleTogglePreview(selectedItem) }
            return .handled
        case "s":
            guard let selectedItem else { return .ignored }
            Task { await handleToggleShare(selectedItem) }
            return .handled
        default:
            return .ignored
        }
    }

    func handleTogglePrimary(_ item: StudioDisplayItem) async {
        guard displayRuntime.activeSafetyNet == nil else { return }
        switch item.kind {
        case .externalEnhanceable:
            guard let physical = item.physicalSnapshot,
                  let coordinator = virtualDisplay.companionCoordinator
            else { return }
            if item.isHiDPI {
                await coordinator.disableEnhancement(for: physical.displayID, fingerprint: physical.stableFingerprint)
                refreshPhysicalDisplaysZeroPermission()
                showToast(String(localized: "HiDPI enhancement disabled"))
            } else {
                let preferredScale = coordinator.repository.profile(for: physical.stableFingerprint)?.preferredScale
                    ?? ExternalHiDPILogicalScale.recommendedScales[0]
                do {
                    try await coordinator.enableEnhancement(for: physical, scale: preferredScale)
                    focusBeamTrigger += 1
                    refreshPhysicalDisplaysZeroPermission()
                    displayRuntime.beginSafetyNet(
                        title: String(localized: "Does the display look sharp and normal?"),
                        onKeep: { [self] in
                            showToast(String(localized: "Keeping 2× HiDPI enhancement"))
                        },
                        onRevert: { [self] timedOut in
                            await coordinator.disableEnhancement(
                                for: physical.displayID,
                                fingerprint: physical.stableFingerprint,
                                restorePreviousMirror: true
                            )
                            refreshPhysicalDisplaysZeroPermission()
                            showToast(
                                timedOut
                                    ? String(localized: "Reverted automatically after 15 seconds")
                                    : String(localized: "Reverted previous display setting")
                            )
                        }
                    )
                } catch {
                    actionAlert = UserFacingAlertState(
                        title: String(localized: "HiDPI Enhancement Failed"),
                        message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Could not enable HiDPI enhancement."))
                    )
                }
            }

        case .virtual(let configID):
            guard let config = virtualDisplay.getConfig(configID) else { return }
            if item.isEnabled {
                if displayRuntime.requiresHeadlessLockoutConfirmation(for: configID) {
                    headlessGuardRequest = .disable(config)
                    return
                }
                await setVirtualDisplayEnabled(configID: configID, enabled: false)
            } else {
                await setVirtualDisplayEnabled(configID: configID, enabled: true)
                focusBeamTrigger += 1
            }

        case .builtInRetina, .externalNativeRetina:
            break
        }
    }

    func setVirtualDisplayEnabled(configID: UUID, enabled: Bool) async {
        do {
            try await virtualDisplay.setVirtualDisplayDesiredEnabled(configId: configID, enabled: enabled)
            refreshPhysicalDisplaysZeroPermission()
        } catch {
            actionAlert = UserFacingAlertState(
                title: enabled ? String(localized: "Enable Failed") : String(localized: "Disable Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to update virtual display state."))
            )
        }
    }

    func handleSelectExternalScale(item: StudioDisplayItem, scale: ExternalHiDPILogicalScale) async {
        guard displayRuntime.activeSafetyNet == nil else { return }
        guard let physical = item.physicalSnapshot,
              let coordinator = virtualDisplay.companionCoordinator
        else { return }
        let previousScale = coordinator.activeCompanionByPhysicalDisplayID[physical.displayID]?.scale
            ?? ExternalHiDPILogicalScale.recommendedScales[0]
        guard previousScale != scale else { return }
        do {
            try await coordinator.switchLogicalScale(for: physical, scale: scale)
            focusBeamTrigger += 1
            refreshPhysicalDisplaysZeroPermission()
            displayRuntime.beginSafetyNet(
                title: String(localized: "Does the display look sharp and normal?"),
                onKeep: { [self] in
                    showToast(String(format: String(localized: "Switched to %@"), scale.label))
                },
                onRevert: { [self] timedOut in
                    try? await coordinator.switchLogicalScale(for: physical, scale: previousScale)
                    refreshPhysicalDisplaysZeroPermission()
                    showToast(
                        timedOut
                            ? String(localized: "Reverted automatically after 15 seconds")
                            : String(localized: "Reverted previous scaling")
                    )
                }
            )
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Scale Switch Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Could not switch logical scale."))
            )
        }
    }

    func handleSelectRegisteredMode(item: StudioDisplayItem, modeIndex: Int) {
        guard displayRuntime.activeSafetyNet == nil else { return }
        guard let configID = item.kind.virtualConfigID, !isSavingEdit, !item.isTransitionBusy else { return }
        let previousIndex = item.registeredModes.firstIndex {
            $0.width == item.logicalWidth && $0.height == item.logicalHeight
                && Int($0.refreshRate.rounded()) == item.refreshRateHz
                && $0.enableHiDPI == item.isHiDPI
        }
        let needsRecovery = displayRuntime.makeSnapshot().isHeadlessEnvironment && item.isEnabled
        guard previousIndex != modeIndex else { return }
        if needsRecovery && previousIndex == nil {
            showToast(String(localized: "Save the current mode before switching on a headless Mac."))
            return
        }
        guard virtualDisplay.switchActiveMode(for: configID, modeIndex: modeIndex) else {
            showToast(String(localized: "Could not switch mode without rebuild"))
            return
        }
        focusBeamTrigger += 1
        refreshPhysicalDisplaysZeroPermission()
        if needsRecovery, let previousIndex {
            displayRuntime.beginSafetyNet(
                title: String(localized: "Does the display look sharp and normal?"),
                onKeep: { [self] in
                    showToast(String(localized: "Switched display mode"))
                },
                onRevert: { [self] timedOut in
                    let restored = virtualDisplay.switchActiveMode(for: configID, modeIndex: previousIndex)
                    refreshPhysicalDisplaysZeroPermission()
                    guard restored else {
                        showToast(String(localized: "Could not restore the previous display mode."))
                        return
                    }
                    showToast(
                        timedOut
                            ? String(localized: "Reverted automatically after 15 seconds")
                            : String(localized: "Reverted display mode")
                    )
                }
            )
        } else {
            showToast(String(localized: "Switched display mode"))
        }
    }

    func handleSetAsMain(_ item: StudioDisplayItem) {
        guard displayRuntime.activeSafetyNet == nil else { return }
        if let configID = item.kind.virtualConfigID {
            do {
                _ = try virtualDisplay.setPrimaryVirtualDisplayByReordering(configID)
            } catch {
                actionAlert = UserFacingAlertState(
                    title: String(localized: "Set Primary Failed"),
                    message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Could not set primary display."))
                )
                return
            }
        }

        let targetDisplayID: CGDirectDisplayID? = {
            if let configID = item.kind.virtualConfigID {
                return virtualDisplay.runtimeDisplayID(for: configID)
                    ?? displayRuntime.managedDisplayID(for: configID)
                    ?? item.displayID
            }
            return item.displayID
        }()

        guard let displayID = targetDisplayID,
              virtualDisplay.setSystemMainDisplay(displayID: displayID)
        else {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Set Primary Failed"),
                message: String(localized: "Could not set primary display.")
            )
            return
        }

        refreshPhysicalDisplaysZeroPermission()
        Task { await displayRuntime.handleCatalogTopologyChanged() }
        showToast(String(format: String(localized: "Set %@ as primary display"), item.name))
    }

    func handleTogglePreview(_ item: StudioDisplayItem) async {
        guard let configID = item.kind.virtualConfigID else { return }
        if item.isPreviewing, let displayID = item.displayID,
           let existing = previewActions.previewIDForDisplayID(displayID) {
            await previewActions.closePreview(existing)
            showToast(String(localized: "Closed floating preview"))
            return
        }

        guard await ensureScreenRecordingPermission(for: item, action: .preview(item)) else { return }

        if !item.isEnabled {
            await setVirtualDisplayEnabled(configID: configID, enabled: true)
            focusBeamTrigger += 1
        }

        guard let displayID = virtualDisplay.runtimeDisplayID(for: configID) ?? displayRuntime.managedDisplayID(for: configID),
              let scDisplay = await resolveSCDisplay(displayID: displayID)
        else {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Start Preview Failed"),
                message: String(localized: "Display is not available for preview.")
            )
            return
        }

        do {
            let outcome = try await previewActions.startPreview(
                scDisplay,
                CapturePreviewDisplayMetadata(
                    displayName: item.name,
                    resolutionText: item.logicalResolutionText,
                    isVirtualDisplay: true
                )
            )
            if case .started(let previewID) = outcome {
                openWindow(value: previewID)
            }
        } catch is CancellationError {
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Start Preview Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to start preview."))
            )
        }
    }

    func handleToggleShare(_ item: StudioDisplayItem) async {
        if item.isSharing, let displayID = item.displayID {
            await sharingAdapter.stopLANWebViewSharing(displayID: displayID, runtime: displayRuntime)
            if !sharing.isSharing {
                sharing.stopWebService()
            }
            showToast(String(localized: "Stopped sharing and revoked access link"))
            return
        }

        guard await ensureScreenRecordingPermission(for: item, action: .share(item)) else { return }

        if let configID = item.kind.virtualConfigID, !item.isEnabled {
            await setVirtualDisplayEnabled(configID: configID, enabled: true)
            focusBeamTrigger += 1
        }

        if !sharing.isWebServiceRunning {
            let result = await sharing.startWebService(requestedPort: sharing.preferredWebServicePort)
            if case .failed(let failure) = result {
                actionAlert = UserFacingAlertState(
                    title: String(localized: "Share Failed"),
                    message: failure.userMessage
                )
                return
            }
        }
        await displayRuntime.handleSharingServiceStateChanged(isRunning: sharing.isWebServiceRunning)

        let targetDisplayID: CGDirectDisplayID? = {
            if let configID = item.kind.virtualConfigID {
                return virtualDisplay.runtimeDisplayID(for: configID) ?? displayRuntime.managedDisplayID(for: configID)
            }
            return item.displayID
        }()

        guard let displayID = targetDisplayID,
              let scDisplay = await resolveSCDisplay(displayID: displayID)
        else {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Share Failed"),
                message: String(localized: "Display is not available for sharing.")
            )
            return
        }

        do {
            let outcome = try await sharingAdapter.beginLANWebViewSharing(display: scDisplay, runtime: displayRuntime)
            if case .started = outcome {
                if let address = sharing.sharePageAddress(for: displayID) {
                    copyToPasteboard(address)
                }
                showToast(String(localized: "Sharing started and link copied"))
            }
        } catch is CancellationError {
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Share Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to start sharing."))
            )
        }
    }

    func ensureScreenRecordingPermission(
        for item: StudioDisplayItem,
        action: PendingPermissionAction
    ) async -> Bool {
        await displayRuntime.refreshCatalogPermission(source: .capturePage)
        let granted = displayRuntime.currentCatalogSnapshot().hasScreenCapturePermission == true
        if granted {
            permissionStripDisplayID = nil
            pendingPermissionAction = nil
            return true
        }
        permissionStripDisplayID = item.id
        pendingPermissionAction = action
        return false
    }

    func handleRecheckPermission() async {
        await displayRuntime.refreshCatalogPermission(source: .capturePage)
        let granted = displayRuntime.currentCatalogSnapshot().hasScreenCapturePermission == true
        guard granted else {
            showToast(String(localized: "Screen Recording permission not granted yet"))
            return
        }
        permissionStripDisplayID = nil
        _ = await displayRuntime.forceRefreshCatalog(source: .capturePage)
        guard let pending = pendingPermissionAction else { return }
        pendingPermissionAction = nil
        switch pending {
        case .preview(let item):
            await handleTogglePreview(item)
        case .share(let item):
            await handleToggleShare(item)
        }
    }

    func resolveSCDisplay(displayID: CGDirectDisplayID) async -> SCDisplay? {
        if let cached = capture.displayCatalogState.activeShareableDisplays?.first(where: { $0.displayID == displayID }) {
            return cached
        }
        _ = await displayRuntime.forceRefreshCatalog(source: .capturePage)
        return capture.displayCatalogState.activeShareableDisplays?.first(where: { $0.displayID == displayID })
    }

    func handleToggleAutoRestore(item: StudioDisplayItem, autoRestore: Bool) {
        guard let config = item.virtualConfig else { return }
        do {
            try virtualDisplay.setAutoRestoreOnLogin(configId: config.id, enabled: autoRestore)
            showToast(
                autoRestore
                    ? String(localized: "Auto-restore on login enabled")
                    : String(localized: "Auto-restore on login disabled")
            )
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Save Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Could not update auto-restore preference."))
            )
        }
    }

    func reorderVirtualDisplays(_ orderedIDs: [UUID]) {
        do {
            if try virtualDisplay.reorderConfigs(orderedIDs: orderedIDs) {
                showToast(String(localized: "Updated virtual display order"))
            }
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Reorder Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Could not save display order."))
            )
        }
    }

    func commitCreate(enableImmediately: Bool) async {
        guard !isCreating else { return }
        isCreating = true
        defer { isCreating = false }

        let trimmedName = createDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? String(localized: "Virtual Display") : trimmedName
        let width = createDraft.width
        let height = createDraft.height
        let hz = Double(createDraft.refreshRateHz)
        let modeSelection = ResolutionSelection(width: width, height: height, refreshRate: hz, enableHiDPI: createDraft.enableHiDPI)
        let mm = createDraft.physicalSizeMillimeters

        guard min(width, height) >= 480, max(width, height) >= 640, (15...240).contains(createDraft.refreshRateHz),
              case .resolved(let maxW, let maxH) = CreateVirtualDisplayInputValidator.maxPixelDimensions(
                  for: [modeSelection], rendering: createDraft.rendering
              ) else {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Invalid Resolution"),
                message: String(localized: "Use at least 640 × 480 in either orientation, 15–240 Hz, and up to 8192 pixels per side after scaling.")
            )
            return
        }

        let serial = virtualDisplay.nextAvailableSerialNumber()
        do {
            let configID = try await virtualDisplay.createVirtualDisplay(
                VirtualDisplayCreateRequest(
                    displayName: resolvedName,
                    serialNumber: serial,
                    physicalWidthMillimeters: UInt32(max(1, mm.width)),
                    physicalHeightMillimeters: UInt32(max(1, mm.height)),
                    maximumPixelWidth: maxW,
                    maximumPixelHeight: maxH,
                    modes: [modeSelection],
                    rendering: createDraft.rendering
                ),
                enableImmediately: enableImmediately
            )
            selectedDisplayID = "virtual-\(configID.uuidString)"
            mode = .inspect
            if enableImmediately {
                focusBeamTrigger += 1
            }
            refreshPhysicalDisplaysZeroPermission()
            showToast(
                enableImmediately
                    ? String(format: String(localized: "Created and enabled %@"), resolvedName)
                    : String(format: String(localized: "Created %@ (disabled)"), resolvedName)
            )
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Create Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to create virtual display."))
            )
        }
    }

    func commitEdit(applyImmediately: Bool) async {
        guard displayRuntime.activeSafetyNet == nil else { return }
        guard let draft = editDraft, !isSavingEdit else { return }
        guard let previous = virtualDisplay.getConfig(draft.configID) else { return }
        guard let validatedSerial = UInt32(exactly: draft.serialNumber), validatedSerial >= 1 else {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Invalid Serial Number"),
                message: String(localized: "Serial number must be an integer between 1 and 4294967295.")
            )
            return
        }
        isSavingEdit = true
        defer { isSavingEdit = false }

        let mm = draft.physicalSizeMillimeters
        let updated = VirtualDisplayConfig(
            id: previous.id,
            displayName: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            serialNum: validatedSerial,
            physicalWidth: mm.width,
            physicalHeight: mm.height,
            modes: draft.modes,
            rendering: draft.rendering,
            desiredEnabled: previous.desiredEnabled
        )

        do {
            if applyImmediately {
                let operation = try await virtualDisplay.saveConfigAndRebuild(
                    updated,
                    expectedConfigFingerprint: previous.editRebuildFingerprint,
                    source: .editSaveAndRebuild
                )
                virtualDisplay.startEditRebuildPresentation(configId: updated.id, operation: operation)
                mode = .inspect
                editDraft = nil
                try await operation.waitForCompletion()
                focusBeamTrigger += 1
                refreshPhysicalDisplaysZeroPermission()
                if displayRuntime.makeSnapshot().isHeadlessEnvironment {
                    displayRuntime.beginSafetyNet(
                        title: String(localized: "Does the display look sharp and normal?"),
                        onKeep: { [self] in
                            showToast(String(localized: "Saved and applied virtual display configuration"))
                        },
                        onRevert: { [self] timedOut in
                            do {
                                let revertOp = try await virtualDisplay.saveConfigAndRebuild(
                                    previous,
                                    expectedConfigFingerprint: updated.editRebuildFingerprint,
                                    source: .editSaveAndRebuild
                                )
                                try await revertOp.waitForCompletion()
                            } catch {
                                refreshPhysicalDisplaysZeroPermission()
                                actionAlert = UserFacingAlertState(
                                    title: String(localized: "Could not restore the previous display mode."),
                                    message: error.localizedDescription
                                )
                                return
                            }
                            refreshPhysicalDisplaysZeroPermission()
                            showToast(
                                timedOut
                                    ? String(localized: "Reverted automatically after 15 seconds")
                                    : String(localized: "Reverted configuration")
                            )
                        }
                    )
                } else {
                    showToast(String(localized: "Saved and applied virtual display configuration"))
                }
            } else {
                try virtualDisplay.updateConfig(updated)
                mode = .inspect
                editDraft = nil
                showToast(String(localized: "Configuration saved"))
            }
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Save Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to save configuration."))
            )
        }
    }

    func executeAfterHeadlessConfirmation(_ request: HeadlessGuardRequest) async {
        switch request {
        case .disable(let config):
            await setVirtualDisplayEnabled(configID: config.id, enabled: false)
        case .delete(let config):
            await performDelete(config: config)
        }
    }

    func performDelete(config: VirtualDisplayConfig) async {
        guard displayRuntime.activeSafetyNet == nil else { return }
        do {
            try await virtualDisplay.deleteVirtualDisplay(configId: config.id)
            refreshPhysicalDisplaysZeroPermission()
            showToast(String(format: String(localized: "Deleted %@"), config.displayName))
        } catch {
            actionAlert = UserFacingAlertState(
                title: String(localized: "Delete Failed"),
                message: AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to delete virtual display."))
            )
        }
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                toastMessage = nil
            }
        }
    }
}
