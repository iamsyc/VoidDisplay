import Foundation

package enum DisplayFormFactor: Hashable {
    case macBookBuiltIn, desktopBuiltIn, externalMonitor, virtualCanvas
}

package struct DisplayScale: Hashable {
    package let logicalWidth: Int
    package let logicalHeight: Int
    package let label: String
    package let backingPixelWidth: Int
    package let backingPixelHeight: Int
    package var backingLabel: String { "\(backingPixelWidth) × \(backingPixelHeight)" }
    package init(
        logicalWidth: Int,
        logicalHeight: Int,
        label: String,
        backingPixelWidth: Int,
        backingPixelHeight: Int
    ) {
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.label = label
        self.backingPixelWidth = backingPixelWidth
        self.backingPixelHeight = backingPixelHeight
    }
}

package struct PrimaryDisplayPresentation: Equatable {
    package let target: DisplayTarget
    package let isCurrent: Bool
    package let isPreferred: Bool
    package let canSelect: Bool
    package let isSessionOnly: Bool
    package init(
        target: DisplayTarget,
        isCurrent: Bool = false,
        isPreferred: Bool = false,
        canSelect: Bool = false,
        isSessionOnly: Bool = false
    ) {
        self.target = target
        self.isCurrent = isCurrent
        self.isPreferred = isPreferred
        self.canSelect = canSelect
        self.isSessionOnly = isSessionOnly
    }
}

package enum DisplayKind: Equatable, Hashable {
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

package struct DisplayItem: Identifiable, Equatable {
    package let id: String
    package let kind: DisplayKind
    package let hardwareFormFactor: DisplayFormFactor
    package let name: String
    package let logicalWidth: Int
    package let logicalHeight: Int
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let refreshRateHz: Double?
    package let diagonalInches: Double?
    package let isHiDPI: Bool
    package let isEnabled: Bool
    package let primary: PrimaryDisplayPresentation
    package let isPreviewing: Bool
    package let isSharing: Bool
    package let isTransitionBusy: Bool
    package let viewerCount: Int
    package let hasShareLink: Bool
    package let wallpaperDisplayID: UInt32?
    package let scales: [DisplayScale]
    package let panelWidth: Int?
    package let panelHeight: Int?
    package let isPreviewStarting: Bool
    package let isWebViewStarting: Bool
    package let isToggling: Bool
    package let isRebuilding: Bool
    package let statusLabel: String
    package let accessibilitySummary: String
    package let unavailableReason: String?
    package let virtualConfig: DisplayConfiguration?
    package let canRememberOnReconnect: Bool
    package let canCorrectPhysicalSize: Bool
    package let hasCompanion: Bool
    package let generation: UInt64?
    package let currentMode: DisplayMode?
    package let preferredScale: DisplayScale?
    package let rememberOnReconnect: Bool
    package let hasPendingChanges: Bool
    package let hasRecentApplySuccess: Bool
    package let rebuildFailureMessage: String?

    package var logicalResolutionText: String {
        "\(logicalWidth) × \(logicalHeight)"
    }

    package var renderedResolutionText: String {
        "\(pixelWidth) × \(pixelHeight)"
    }

    package var specSummaryText: String {
        if isModeUnverified { return String(localized: "Unverified") }
        let rate = refreshRateHz.map { "\($0.formatted()) Hz" } ?? "—"
        return "\(logicalResolutionText) · \(rate)"
    }

    package let registeredModes: [DisplayMode]

    package var reference: DisplayReference {
        DisplayReference(target: primary.target, generation: generation)
    }

    var canChangeDisplay: Bool {
        !isTransitionBusy && !isToggling && !isRebuilding
    }

    var shareIntent: DisplayIntent? {
        guard !isTransitionBusy, !isWebViewStarting else { return nil }
        if isSharing { return .share(reference, enabled: false) }
        guard isEnabled || kind.isVirtual else { return nil }
        return .share(reference, enabled: true)
    }

    package func modeChange(for mode: DisplayMode) -> DisplayIntent? {
        guard kind.isVirtual, generation != nil, isEnabled, canChangeDisplay, let currentMode,
              mode != currentMode, registeredModes.contains(mode) else { return nil }
        return .mode(reference, mode)
    }

    var isModeUnverified: Bool {
        kind.isVirtual && isEnabled && currentMode == nil
    }

    var isEnhancementVerified: Bool {
        hasCompanion && isHiDPI && currentMode?.enableHiDPI == true
    }

    package var hasMultipleRegisteredModes: Bool { isEnabled && generation != nil && registeredModes.count > 1 }
    package init(
        id: String,
        kind: DisplayKind,
        hardwareFormFactor: DisplayFormFactor,
        name: String,
        logicalWidth: Int,
        logicalHeight: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRateHz: Double?,
        diagonalInches: Double? = nil,
        isHiDPI: Bool = false,
        isEnabled: Bool = false,
        primary: PrimaryDisplayPresentation,
        isPreviewing: Bool = false,
        isSharing: Bool = false,
        isTransitionBusy: Bool = false,
        viewerCount: Int,
        hasShareLink: Bool = false,
        wallpaperDisplayID: UInt32? = nil,
        scales: [DisplayScale] = [],
        panelWidth: Int? = nil,
        panelHeight: Int? = nil,
        isPreviewStarting: Bool = false,
        isWebViewStarting: Bool = false,
        isToggling: Bool = false,
        isRebuilding: Bool = false,
        statusLabel: String = "",
        accessibilitySummary: String = "",
        unavailableReason: String? = nil,
        virtualConfig: DisplayConfiguration? = nil,
        canRememberOnReconnect: Bool = false,
        canCorrectPhysicalSize: Bool = false,
        hasCompanion: Bool = false,
        generation: UInt64? = nil,
        currentMode: DisplayMode? = nil,
        preferredScale: DisplayScale? = nil,
        rememberOnReconnect: Bool = false,
        hasPendingChanges: Bool = false,
        hasRecentApplySuccess: Bool = false,
        rebuildFailureMessage: String? = nil,
        registeredModes: [DisplayMode] = []
    ) {
        self.id = id
        self.kind = kind
        self.hardwareFormFactor = hardwareFormFactor
        self.name = name
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRateHz = refreshRateHz
        self.diagonalInches = diagonalInches
        self.isHiDPI = isHiDPI
        self.isEnabled = isEnabled
        self.primary = primary
        self.isPreviewing = isPreviewing
        self.isSharing = isSharing
        self.isTransitionBusy = isTransitionBusy
        self.viewerCount = viewerCount
        self.hasShareLink = hasShareLink
        self.wallpaperDisplayID = wallpaperDisplayID
        self.scales = scales
        self.panelWidth = panelWidth
        self.panelHeight = panelHeight
        self.isPreviewStarting = isPreviewStarting
        self.isWebViewStarting = isWebViewStarting
        self.isToggling = isToggling
        self.isRebuilding = isRebuilding
        self.statusLabel = statusLabel
        self.accessibilitySummary = accessibilitySummary
        self.unavailableReason = unavailableReason
        self.virtualConfig = virtualConfig
        self.canRememberOnReconnect = canRememberOnReconnect
        self.canCorrectPhysicalSize = canCorrectPhysicalSize
        self.hasCompanion = hasCompanion
        self.generation = generation
        self.currentMode = currentMode
        self.preferredScale = preferredScale
        self.rememberOnReconnect = rememberOnReconnect
        self.hasPendingChanges = hasPendingChanges
        self.hasRecentApplySuccess = hasRecentApplySuccess
        self.rebuildFailureMessage = rebuildFailureMessage
        self.registeredModes = registeredModes
    }
}
