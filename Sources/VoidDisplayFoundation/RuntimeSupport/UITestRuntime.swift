import CoreGraphics
import Foundation
package enum UITestScenario: String {
    case baseline
    case displayCatalogLoading = "display_catalog_loading"
    case displayCatalogLoadingWithMissingManagedDisplay = "display_catalog_loading_missing_managed_display"
    case permissionDenied = "permission_denied"
    case settingsFeedback = "settings_feedback"
    case diagnosticsRecoveredWarning = "diagnostics_recovered_warning"
    case diagnosticsTransactionTimeline = "diagnostics_transaction_timeline"
    case previewRecovery = "preview_recovery"
    case menuBarQuickActions = "menu_bar_quick_actions"
}
package enum UITestRuntime {
    package nonisolated static let managedVirtualDisplayIDBase: CGDirectDisplayID = 0xF000_0001
    package nonisolated static var managedVirtualDisplayIDs: [CGDirectDisplayID] {
        managedVirtualDisplayIDs(for: scenario)
    }

    package nonisolated static func managedVirtualDisplayIDs(for scenario: UITestScenario) -> [CGDirectDisplayID] {
        let count = scenario == .displayCatalogLoadingWithMissingManagedDisplay ? 3 : 2
        return (0..<count).map { managedVirtualDisplayIDBase + CGDirectDisplayID($0) }
    }
    package nonisolated static let modeEnvironmentKey = "VOIDDISPLAY_UI_TEST_MODE"
    package nonisolated static let scenarioEnvironmentKey = "VOIDDISPLAY_UI_TEST_SCENARIO"
    package nonisolated static let windowWidthEnvironmentKey = "VOIDDISPLAY_UI_TEST_WINDOW_WIDTH"
    package nonisolated static let windowHeightEnvironmentKey = "VOIDDISPLAY_UI_TEST_WINDOW_HEIGHT"
    package nonisolated static let advanceFocusEnvironmentKey = "VOIDDISPLAY_UI_TEST_ADVANCE_FOCUS"

    package nonisolated static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[modeEnvironmentKey] == "1"
    }

    package nonisolated static var scenario: UITestScenario {
        guard
            let rawValue = ProcessInfo.processInfo.environment[scenarioEnvironmentKey],
            let scenario = UITestScenario(rawValue: rawValue)
        else {
            return .baseline
        }
        return scenario
    }

    package nonisolated static func catalogManagedVirtualDisplayIDs(
        for scenario: UITestScenario
    ) -> [CGDirectDisplayID] {
        if scenario == .displayCatalogLoadingWithMissingManagedDisplay {
            return [managedVirtualDisplayIDBase]
        }
        return managedVirtualDisplayIDs(for: scenario)
    }

    package nonisolated static var windowSize: UITestWindowSize? {
        windowSize(environment: ProcessInfo.processInfo.environment)
    }

    package nonisolated static var shouldAdvanceFocus: Bool {
        shouldAdvanceFocus(environment: ProcessInfo.processInfo.environment)
    }

    package nonisolated static func shouldAdvanceFocus(
        environment: [String: String]
    ) -> Bool {
        environment[modeEnvironmentKey] == "1"
            && environment[advanceFocusEnvironmentKey] == "1"
    }

    package nonisolated static func windowSize(
        environment: [String: String]
    ) -> UITestWindowSize? {
        guard environment[modeEnvironmentKey] == "1",
              let widthValue = environment[windowWidthEnvironmentKey],
              let heightValue = environment[windowHeightEnvironmentKey],
              let width = Double(widthValue),
              let height = Double(heightValue),
              width > 0,
              height > 0
        else {
            return nil
        }
        return UITestWindowSize(width: width, height: height)
    }
}

package nonisolated struct UITestWindowSize: Equatable, Sendable {
    package let width: Double
    package let height: Double

    package init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}
