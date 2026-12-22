import Foundation
import Observation

/// Scripted presentation values for previews and tests. Only a supplied response changes the displayed state.
@MainActor @Observable
package final class InMemoryDisplaySource: DisplayInterfaceSource {
    package enum Scene: CaseIterable {
        case empty, single, triple, reconnected, sharing, permissionDenied, removal, trial, recoveryFailed
    }

    package struct Request: Equatable {
        package let intent: DisplayIntent
        package let origin: DisplayOrigin
    }

    package var presentation: DisplayPresentation
    package var nextOutcome = DisplayOutcome(.applied)
    package var nextPresentation: DisplayPresentation?
    package private(set) var requests: [Request] = []
    package var addresses: [DisplayReference: String] = [:]

    package init(_ scene: Scene = .triple) {
        presentation = Self.sample(scene)
        if let item = presentation.items.first(where: \.hasShareLink) {
            addresses[item.reference] = "https://display.invalid/preview"
        }
    }

    package func wallpaperURL(for displayID: UInt32) -> URL? { nil }

    package func shareAddress(for reference: DisplayReference) -> String? {
        addresses[reference]
    }

    @discardableResult
    package func perform(_ intent: DisplayIntent, from origin: DisplayOrigin) async -> DisplayOutcome {
        requests.append(.init(intent: intent, origin: origin))
        if let nextPresentation {
            presentation = nextPresentation
            self.nextPresentation = nil
        }
        return nextOutcome
    }

    private static func sample(_ scene: Scene) -> DisplayPresentation {
        var result = DisplayPresentation()
        let r13 = virtual(1300, running: true, preferred: true, restore: true, sharing: scene == .sharing)
        let r14a = virtual(1401, running: true, restore: false)
        let r14b = virtual(1402, running: true, restore: false)
        let r27 = virtual(2700, running: false, restore: true)
        let operation = UUID(uuidString: "D15A0000-0000-0000-0000-000000000099")!
        switch scene {
        case .empty:
            break
        case .single, .sharing:
            result.items = [r13]
        case .triple:
            result.items = [r13, r14a, r14b]
        case .reconnected:
            result.items = [panel, r13, r14a, r14b, r27]
            result.isHeadlessEnvironment = false
        case .permissionDenied:
            result.items = [r13, r27]
            result.showsPermissionGuide = true
            result.retry = .init(id: operation, itemID: r13.id)
        case .removal:
            result.items = [r13]
            result.removal = .init(id: operation, configID: r13.kind.virtualConfigID!, isDeletion: false)
        case .trial:
            result.items = [r13, r14b]
            result.trial = .init(id: operation, target: r14b.reference.target, phase: .awaitingTrial,
                                 remainingSeconds: 12, totalSeconds: 15)
        case .recoveryFailed:
            result.items = [r13, r14a, r27]
            result.hasDiagnosticAlert = true
            result.failureMessage = String(localized: "Startup Failed")
        }
        return result
    }

    private static func virtual(
        _ number: Int, running: Bool, preferred: Bool = false, restore: Bool, sharing: Bool = false
    ) -> DisplayItem {
        let id = UUID(uuidString: "00000000-0000-4000-8000-00000000\(number)")!
        let (name, mmWidth, mmHeight, width, height, inches): (String, Int, Int, Int, Int, Double) = switch number {
        case 1300: ("R13", 286, 179, 1440, 900, 13.3)
        case 1401: ("R14A", 310, 174, 1920, 1080, 14)
        case 1402: ("R14B", 310, 174, 1920, 1080, 14)
        default: ("R27", 598, 336, 2560, 1440, 27)
        }
        let mode = DisplayMode(width: width, height: height, refreshRate: 60, enableHiDPI: true)
        let modes = [mode]
        let config = DisplayConfiguration(
            id: id, displayName: name, serialNum: UInt32(number), physicalWidth: mmWidth, physicalHeight: mmHeight,
            modes: modes, restoreOnLogin: restore, fingerprint: "preview-\(number)"
        )
        let label = running ? String(localized: "Running") : String(localized: "Not Running")
        return .init(
            id: "virtual-\(id.uuidString)", kind: .virtual(id), hardwareFormFactor: .virtualCanvas,
            name: name, logicalWidth: mode.width, logicalHeight: mode.height, pixelWidth: 2 * width, pixelHeight: 2 * height,
            refreshRateHz: 60, diagonalInches: inches, isHiDPI: true, isEnabled: running,
            primary: .init(target: .independent(id), isCurrent: preferred, isPreferred: preferred, canSelect: running),
            isPreviewing: sharing, isSharing: sharing, viewerCount: sharing ? 2 : 0, hasShareLink: sharing,
            statusLabel: label, accessibilitySummary: "\(name), \(label)", virtualConfig: config,
            generation: running ? 1 : nil, currentMode: running ? mode : nil,
            registeredModes: running ? modes : []
        )
    }

    private static var panel: DisplayItem {
        let id = UUID(uuidString: "D15A1000-0000-0000-0000-000000000027")!
        let scale = DisplayScale(logicalWidth: 1920, logicalHeight: 1080, label: "1920 × 1080",
                                 backingPixelWidth: 3840, backingPixelHeight: 2160)
        return .init(
            id: "physical-\(id.uuidString)", kind: .externalEnhanceable, hardwareFormFactor: .externalMonitor,
            name: "P27", logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 3840, pixelHeight: 2160,
            refreshRateHz: 60, diagonalInches: 27, isHiDPI: true, isEnabled: true,
            primary: .init(target: .physical(id), canSelect: true), viewerCount: 0, scales: [scale],
            panelWidth: 2560, panelHeight: 1440, statusLabel: String(localized: "Running"),
            accessibilitySummary: "P27", canRememberOnReconnect: true, hasCompanion: true,
            currentMode: .init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: true), preferredScale: scale, rememberOnReconnect: true
        )
    }
}
