import Foundation
import VoidDisplayRuntime

enum DisplayDetectionPresentation: Hashable {
    case idle
    case scanning
    case updated(displayCount: Int)
    case upToDate(displayCount: Int)
    case permissionRequired
    case failed

    static func completion(
        previousCatalog: DisplayRuntimeCatalogSnapshot,
        currentCatalog: DisplayRuntimeCatalogSnapshot
    ) -> Self {
        if currentCatalog.hasScreenCapturePermission == false {
            return .permissionRequired
        }
        if currentCatalog.hasLoadError {
            return .failed
        }

        let didChange =
            previousCatalog.loadedDisplays != currentCatalog.loadedDisplays
            || previousCatalog.topologySignature != currentCatalog.topologySignature
        let displayCount = currentCatalog.loadedDisplays.count
        return didChange ? .updated(displayCount: displayCount) : .upToDate(displayCount: displayCount)
    }

    var isScanning: Bool {
        self == .scanning
    }

    var showsStatus: Bool {
        switch self {
        case .scanning, .updated, .upToDate, .failed:
            true
        case .idle, .permissionRequired:
            false
        }
    }

    var showsRetryAction: Bool {
        self == .failed
    }

    var isTransient: Bool {
        switch self {
        case .updated, .upToDate:
            true
        case .idle, .scanning, .permissionRequired, .failed:
            false
        }
    }

    var toolbarTitle: String {
        String(localized: "Rescan Displays")
    }

    var toolbarAccessibilityValue: String {
        isScanning ? String(localized: "Detecting Displays…") : ""
    }

    var message: String {
        switch self {
        case .idle:
            ""
        case .scanning:
            String(localized: "Detecting displays available for preview and sharing…")
        case .updated(let displayCount):
            String.localizedStringWithFormat(
                String(localized: "Detected Displays: %lld"),
                Int64(displayCount)
            )
        case .upToDate:
            String(localized: "Display list is up to date.")
        case .permissionRequired:
            String(localized: "Screen Recording Permission Required")
        case .failed:
            String(localized: "Couldn’t Detect Displays")
        }
    }
}

struct DisplayDetectionState: Equatable {
    private struct Operation: Equatable {
        let id: UUID
        let previousCatalog: DisplayRuntimeCatalogSnapshot
    }

    private var operation: Operation?
    private(set) var outcome = DisplayDetectionPresentation.idle

    var isScanning: Bool {
        operation != nil
    }

    init() {}

    mutating func begin(
        previousCatalog: DisplayRuntimeCatalogSnapshot
    ) -> UUID {
        let operationID = UUID()
        operation = Operation(
            id: operationID,
            previousCatalog: previousCatalog
        )
        outcome = .idle
        return operationID
    }

    mutating func complete(
        operationID: UUID,
        refreshOutcome: DisplayRuntimeCatalogRefreshOutcome
    ) {
        guard operation?.id == operationID, let previousCatalog = operation?.previousCatalog else {
            return
        }
        operation = nil

        switch refreshOutcome.result {
        case .reloadedSnapshot, .reusedSnapshot:
            outcome = DisplayDetectionPresentation.completion(
                previousCatalog: previousCatalog,
                currentCatalog: refreshOutcome.catalog
            )
        case .clearedSnapshot:
            outcome = .permissionRequired
        case .superseded:
            outcome = .failed
        case .failed:
            outcome = .failed
        }
    }

    mutating func catalogRefreshDidStart() {
        outcome = .idle
    }

    mutating func clearTransientOutcome(
        matching presentation: DisplayDetectionPresentation
    ) {
        guard presentation.isTransient, outcome == presentation else { return }
        outcome = .idle
    }

    mutating func invalidate() {
        operation = nil
        outcome = .idle
    }
}
