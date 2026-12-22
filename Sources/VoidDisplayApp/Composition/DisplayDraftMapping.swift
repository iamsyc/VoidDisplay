import Foundation
import VoidDisplayCapabilities
import VoidDisplayFoundation
import VoidDisplayInterface
import VoidDisplayObservability
import VoidDisplayVirtualDisplay

extension DisplayConfiguration {
    init(_ config: VirtualDisplayConfig) {
        self.init(
            id: config.id, displayName: config.displayName, serialNum: config.serialNum,
            physicalWidth: config.physicalWidth, physicalHeight: config.physicalHeight,
            modes: config.modes.map(DisplayMode.init), rendering: DisplayRendering(config.rendering),
            restoreOnLogin: config.restoreOnLogin, fingerprint: config.editRebuildFingerprint
        )
    }
}

extension DisplayMode {
    init(_ mode: VirtualDisplayConfig.ModeConfig) {
        self.init(width: mode.width, height: mode.height, refreshRate: mode.refreshRate, enableHiDPI: mode.enableHiDPI)
    }
}

extension VirtualDisplayConfig.ModeConfig {
    init(_ mode: DisplayMode) {
        self.init(width: mode.width, height: mode.height, refreshRate: mode.refreshRate, enableHiDPI: mode.enableHiDPI)
    }
}

extension DisplayRendering {
    init(_ rendering: VirtualDisplayRendering) {
        self.init(
            colorMode: DisplayColorMode(rendering.colorMode), automaticHiDPI: rendering.automaticHiDPI,
            targetPixels: rendering.targetPixels.map { .init(width: Int($0.width), height: Int($0.height)) }
        )
    }
}

extension DisplayColorMode {
    init(_ mode: VirtualDisplayColorMode) {
        switch mode {
        case .sRGB: self = .sRGB
        case .displayP3: self = .displayP3
        case .hdr: self = .hdr
        case .referenceHDR: self = .referenceHDR
        }
    }
}

private extension DisplayTargetPixels {
    var size: VirtualDisplaySize? {
        guard let width = UInt32(exactly: width), let height = UInt32(exactly: height), width > 0, height > 0 else { return nil }
        return .init(width: width, height: height)
    }
}

private extension VirtualDisplayRendering {
    init(_ rendering: DisplayRendering) {
        let colorMode: VirtualDisplayColorMode = switch rendering.colorMode {
        case .sRGB: .sRGB
        case .displayP3: .displayP3
        case .hdr: .hdr
        case .referenceHDR: .referenceHDR
        }
        self.init(
            colorMode: colorMode, automaticHiDPI: rendering.automaticHiDPI, targetPixels: rendering.targetPixels?.size
        )
    }
}

private extension DisplayModePolicy.Issue {
    var message: String {
        switch self {
        case .missingMode: String(localized: "At least one resolution mode is required.")
        case .workspaceTooSmall: String(localized: "Use a workspace of at least 640 × 480 or 480 × 640.")
        case .refreshRate: String(localized: "Enter a refresh rate between 15 and 240 Hz.")
        case .pixelLimit: String(localized: "Rendered width and height cannot exceed 8192 pixels. Reduce the workspace or turn off HiDPI.")
        case .duplicate: String(localized: "This resolution mode already exists.")
        }
    }
}

struct AppDisplayDraftEvaluator: DisplayDraftEvaluating {
    let controller: VirtualDisplayController?

    init(controller: VirtualDisplayController? = nil) {
        self.controller = controller
    }

    func evaluate(_ draft: StudioCreateDraft) -> DisplayDraftEvaluation {
        let target = draft.rendering.targetPixels
        let size = DisplayModePolicy.physicalSize(
            diagonalInches: draft.inches, width: target?.width ?? draft.width, height: target?.height ?? draft.height
        )
        return state(size, inches: draft.inches, modes: [draft.mode], rendering: draft.rendering)
    }

    @MainActor func evaluate(_ draft: StudioEditDraft) -> DisplayDraftEvaluation {
        var evaluation = editState(draft)
        guard evaluation.validationMessage == nil, let controller else { return evaluation }
        let config: VirtualDisplayConfig
        do {
            config = try editedConfig(draft, configs: controller.displayConfigs, evaluation: evaluation)
        } catch {
            evaluation.validationMessage = error.localizedDescription
            return evaluation
        }
        guard controller.isVirtualDisplayRunning(configId: draft.configID),
              controller.preflightUpdate(config) == .replaceHost else { return evaluation }
        evaluation.interruptedDisplayName = controller.managedDisplays.first {
            $0.configId == draft.configID
        }?.activeConfig?.displayName ?? draft.originalConfig.displayName
        return evaluation
    }

    private func editState(_ draft: StudioEditDraft) -> DisplayDraftEvaluation {
        // Preserve the exact saved millimeters when only the modes or orientation change.
        let target = draft.rendering.targetPixels
        let original = draft.originalConfig.rendering.targetPixels
        let preserved = target == original || (
            original != nil && target?.width == original?.height && target?.height == original?.width
        )
        let size = draft.inches == draft.originalInches && preserved
            ? draft.originalSize
            : DisplayModePolicy.physicalSize(
                diagonalInches: draft.inches, width: target?.width ?? draft.originalSize.width,
                height: target?.height ?? draft.originalSize.height
            )
        return state(size, inches: draft.inches, modes: draft.modes, rendering: draft.rendering, newMode: draft.newMode)
    }

    private func state(
        _ dimensions: (width: Int, height: Int)?, inches: Double, modes: [DisplayMode],
        rendering: DisplayRendering, newMode: DisplayMode? = nil
    ) -> DisplayDraftEvaluation {
        let pixels: String
        var suggestions: [DisplayMode] = []
        let effective: [DisplayMode]
        var addModeMessage: String?
        let validationMessage: String?
        let dimensions = rendering.targetPixels != nil && rendering.targetPixels?.size == nil ? nil : dimensions
        if let dimensions {
            let size = CGSize(width: dimensions.width, height: dimensions.height)
            let settings = VirtualDisplayRendering(rendering)
            let inputs = modes.map(VirtualDisplayConfig.ModeConfig.init)
            effective = settings.effectiveModes(inputs, physicalSize: size).map(DisplayMode.init)
            if let target = settings.targetPixels, let mode = newMode ?? modes.first {
                suggestions = DisplayModePolicy.suggestions(
                    target: target, diagonalInches: inches, refreshRate: mode.refreshRate,
                    hiDPI: mode.enableHiDPI, rendering: settings, preferred: inputs.first
                ).map(DisplayMode.init)
            }
            validationMessage = DisplayModePolicy.issue(in: inputs, rendering: settings, physicalSize: size)?.message
            if let newMode, validationMessage == nil {
                addModeMessage = DisplayModePolicy.issue(
                    in: inputs + [VirtualDisplayConfig.ModeConfig(newMode)], rendering: settings, physicalSize: size
                )?.message
            }
            if let primary = effective.first, validationMessage == nil {
                let multiplier = primary.enableHiDPI ? 2 : 1
                pixels = "\(primary.width * multiplier) × \(primary.height * multiplier)"
            } else {
                pixels = "—"
            }
        } else {
            pixels = "—"
            effective = modes
            validationMessage = rendering.targetPixels != nil && rendering.targetPixels?.size == nil
                ? String(localized: "Enter both target dimensions or clear both fields.")
                : String(localized: "Please enter a valid screen size.")
        }
        let reason: String?
        if !suggestions.isEmpty {
            reason = nil
        } else if rendering.targetPixels == nil {
            reason = String(localized: "Enter target pixels to see recommendations.")
        } else if validationMessage != nil || addModeMessage != nil {
            reason = String(localized: "Recommendations use the screen size, target pixels and refresh rate.")
        } else {
            reason = String(localized: "No supported workspace fits this target.")
        }
        var evaluation = DisplayDraftEvaluation(
            physicalSizeMillimeters: dimensions, effectiveModes: effective, renderResolutionText: pixels,
            canAddMode: newMode != nil && validationMessage == nil && addModeMessage == nil,
            suggestions: suggestions, unavailableReason: reason
        )
        evaluation.validationMessage = validationMessage
        evaluation.addModeMessage = addModeMessage
        return evaluation
    }

    func createRequest(
        _ draft: StudioCreateDraft, serial: UInt32, enableImmediately: Bool
    ) throws -> VirtualDisplayCreateRequest {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rendering = VirtualDisplayRendering(draft.rendering)
        let size = try validatedSize(evaluate(draft))
        let modes = [ResolutionSelection(
            width: draft.width, height: draft.height,
            refreshRate: draft.refreshRateHz, enableHiDPI: draft.enableHiDPI
        )]
        guard case .resolved(let width, let height) = DisplayModePolicy.maxPixelDimensions(
            for: modes, rendering: rendering
        ) else { throw VirtualDisplayOperationError.invalidConfiguration(DisplayModePolicy.Issue.pixelLimit.message) }
        return .init(
            displayName: name.isEmpty ? String(localized: "Virtual Display") : name,
            serialNumber: serial, physicalWidthMillimeters: UInt32(size.width), physicalHeightMillimeters: UInt32(size.height),
            maximumPixelWidth: width, maximumPixelHeight: height, modes: modes, rendering: rendering,
            enableImmediately: enableImmediately, restoreOnLogin: draft.restoreOnLogin
        )
    }

    func editedConfig(_ draft: StudioEditDraft, configs: [VirtualDisplayConfig]) throws -> VirtualDisplayConfig {
        try editedConfig(draft, configs: configs, evaluation: editState(draft))
    }

    private func editedConfig(
        _ draft: StudioEditDraft, configs: [VirtualDisplayConfig], evaluation: DisplayDraftEvaluation
    ) throws -> VirtualDisplayConfig {
        guard var original = configs.first(where: { $0.id == draft.configID }) else {
            throw VirtualDisplayOperationError.configNotFound
        }
        guard original.editRebuildFingerprint == draft.originalConfig.fingerprint else {
            throw VirtualDisplayEditRebuildPersistenceError.editRequestStale
        }
        guard let serial = UInt32(exactly: draft.serialNumber), serial > 0 else {
            throw VirtualDisplayOperationError.invalidConfiguration(String(localized: "Please enter a valid serial number."))
        }
        guard !configs.contains(where: { $0.id != draft.configID && $0.serialNum == serial }) else {
            throw VirtualDisplayOperationError.duplicateSerialNumber(serial)
        }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw VirtualDisplayOperationError.invalidConfiguration(String(localized: "Enter a display name."))
        }
        let modes = draft.modes.map(VirtualDisplayConfig.ModeConfig.init)
        let rendering = VirtualDisplayRendering(draft.rendering)
        let size = try validatedSize(evaluation)
        original.displayName = name
        original.serialNum = serial
        original.physicalWidth = size.width
        original.physicalHeight = size.height
        original.rendering = rendering
        original.modes = modes
        return original
    }

    private func validatedSize(_ evaluation: DisplayDraftEvaluation) throws -> (width: Int, height: Int) {
        guard let size = evaluation.physicalSizeMillimeters, evaluation.validationMessage == nil else {
            throw VirtualDisplayOperationError.invalidConfiguration(
                evaluation.validationMessage ?? String(localized: "Please enter a valid screen size.")
            )
        }
        return size
    }
}

extension DisplayWorkspace {
    func create(_ draft: StudioCreateDraft, enableImmediately: Bool) async -> DisplayOutcome {
        let controller = environment.virtualDisplay
        do {
            let request = try AppDisplayDraftEvaluator().createRequest(
                draft, serial: controller.nextAvailableSerialNumber(), enableImmediately: enableImmediately
            )
            let id = try await controller.createVirtualDisplay(request)
            let message = enableImmediately
                ? String(format: String(localized: "Created and enabled %@"), request.displayName)
                : String(format: String(localized: "Created %@ (disabled)"), request.displayName)
            return .init(enableImmediately ? .applied : .saved, message: message, configID: id, saved: true)
        } catch let failure as DisplayCreationFailure {
            return .init(
                failure.recoveryFailed ? .recoveryFailed : .failed, message: failure.errorDescription,
                configID: failure.configID, saved: controller.getConfig(failure.configID) != nil
            )
        } catch let interruption as VirtualDisplayInterruption {
            return .init(interruption)
        } catch {
            return .init(.failed, message: AppErrorMapper.userMessage(
                for: error, fallback: String(localized: "Failed to create virtual display.")
            ))
        }
    }

    func edit(_ draft: StudioEditDraft, applyImmediately: Bool) async -> DisplayOutcome {
        let controller = environment.virtualDisplay
        let id = draft.configID
        let fingerprint = draft.originalConfig.fingerprint
        var written: VirtualDisplayConfig?
        do {
            let config = try AppDisplayDraftEvaluator().editedConfig(draft, configs: controller.displayConfigs)
            if !applyImmediately {
                try controller.updateConfig(config, expectedConfigFingerprint: fingerprint)
                return .init(.saved, message: String(localized: "Configuration saved"), configID: id, saved: true)
            }
            let operation = try await controller.saveConfigAndRebuild(
                config, expectedConfigFingerprint: fingerprint, source: .editSaveAndRebuild
            )
            try await operation.waitForSave()
            written = config
            controller.startEditRebuildPresentation(configId: id, operation: operation)
            try await operation.waitForCompletion()
            return .init(.applied, message: String(localized: "Saved and applied virtual display configuration"), configID: id, saved: true)
        } catch {
            let saved = written.map { $0 == controller.getConfig(id) } ?? false
            if let interruption = error as? VirtualDisplayInterruption {
                return .init(interruption, configID: id, saved: saved)
            }
            let message = AppErrorMapper.userMessage(for: error, fallback: String(localized: "Failed to save configuration."))
            return .init(.failed, message: message, configID: id, saved: saved)
        }
    }
}
