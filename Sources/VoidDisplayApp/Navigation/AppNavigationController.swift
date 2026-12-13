import Foundation
import Observation

@MainActor
@Observable
package final class AppNavigationController {
    package var isDiagnosticsSheetPresented = false
    package var prefersExpandedDiagnostics = false
    package var isSettingsSheetPresented = false

    package func showHome() {
        isSettingsSheetPresented = false
        isDiagnosticsSheetPresented = false
        prefersExpandedDiagnostics = false
    }

    package func showDiagnostics(expanded: Bool = false) {
        prefersExpandedDiagnostics = expanded
        isDiagnosticsSheetPresented = true
    }

    package func showSettings() {
        isSettingsSheetPresented = true
    }
}
