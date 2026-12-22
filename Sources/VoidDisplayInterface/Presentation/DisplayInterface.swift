import Foundation
import VoidDisplayDesignSystem

package enum DisplayTarget: Hashable {
    case independent(UUID)
    case physical(UUID)
}

package struct DisplayReference: Hashable {
    package let target: DisplayTarget
    package let generation: UInt64?
    package init(target: DisplayTarget, generation: UInt64?) {
        self.target = target
        self.generation = generation
    }
}

package enum DisplayOrigin { case studio, menuBar, compact }

package enum DisplayIntent: Equatable {
    case create(StudioCreateDraft, enableImmediately: Bool)
    case edit(StudioEditDraft, applyImmediately: Bool)
    case setRunning(DisplayReference, enabled: Bool)
    case setPrimary(DisplayReference)
    case restoreOnLogin(UUID, enabled: Bool)
    case delete(DisplayReference)
    case reorder([UUID])
    case mode(DisplayReference, DisplayMode)
    case enhance(DisplayReference, DisplayScale)
    case disableEnhancement(DisplayReference)
    case remember(DisplayReference, enabled: Bool)
    case setPhysicalSize(DisplayReference, diagonalInches: Double)
    case decideTrial(UUID, keep: Bool)
    case resolveRemoval(UUID, allow: Bool)
    case preview(DisplayReference, enabled: Bool)
    case share(DisplayReference, enabled: Bool)
    case copyLink(DisplayReference)
    case rotateLink(DisplayReference)
    case openLink(DisplayReference)
    case refreshLANAddress, recheckPermission
    case retry(UUID)
    case cancelRetry(UUID)
    case home, diagnostics, settings, privacySettings
}

package struct DisplayOutcome: Equatable {
    package enum Status { case applied, saved, awaitingConfirmation, needsPermission, cancelled, restored, failed, recoveryFailed }
    package let status: Status
    package let message: String?
    package let configID: UUID?
    package let saved: Bool
    package init(_ status: Status, message: String? = nil, configID: UUID? = nil, saved: Bool = false) {
        self.status = status
        self.message = message
        self.configID = configID
        self.saved = saved
    }
}

package struct DisplayTrial: Equatable {
    package enum Phase { case awaitingTrial, reverting, committing }
    package let id: UUID
    package let target: DisplayTarget
    package let phase: Phase
    package let remainingSeconds: Int
    package let totalSeconds: Int
    package init(id: UUID, target: DisplayTarget, phase: Phase, remainingSeconds: Int, totalSeconds: Int) {
        self.id = id
        self.target = target
        self.phase = phase
        self.remainingSeconds = remainingSeconds
        self.totalSeconds = totalSeconds
    }

    package var prompt: String {
        switch phase {
        case .reverting: String(localized: "Restoring previous display settings…")
        case .committing: String(localized: "Saving display settings…")
        case .awaitingTrial: String(localized: "Does the display look sharp and normal?")
        }
    }
}

package struct DisplayRemoval: Equatable {
    package let id: UUID
    package let configID: UUID
    package let isDeletion: Bool
    package init(id: UUID, configID: UUID, isDeletion: Bool) {
        self.id = id
        self.configID = configID
        self.isDeletion = isDeletion
    }
}

package struct DisplayRetry: Equatable {
    package let id: UUID
    package let itemID: String
    package init(id: UUID, itemID: String) {
        self.id = id
        self.itemID = itemID
    }
}

package struct DisplayPresentation: Equatable {
    package var items: [DisplayItem] = []
    package var isHeadlessEnvironment = true
    package var showsPermissionGuide = false
    package var hasDiagnosticAlert = false
    package var trial: DisplayTrial?
    var trialDisplayName: String? {
        guard let trial else { return nil }
        return items.first { $0.reference.target == trial.target }?.name
    }
    package var removal: DisplayRemoval?
    package var retry: DisplayRetry?
    package var failureMessage: String?
    package init() {}
}

@MainActor
package protocol DisplayInterfaceSource: AnyObject {
    var presentation: DisplayPresentation { get }
    func wallpaperURL(for displayID: UInt32) -> URL?
    func shareAddress(for reference: DisplayReference) -> String?
    @discardableResult
    func perform(_ intent: DisplayIntent, from: DisplayOrigin) async -> DisplayOutcome
}
