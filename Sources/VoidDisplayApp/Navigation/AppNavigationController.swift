import AppKit
import Foundation
import Observation

@MainActor
@Observable
package final class AppNavigationController {
    package var isDiagnosticsSheetPresented = false
    package var prefersExpandedDiagnostics = false
    package var isSettingsSheetPresented = false
    package var pendingPermissionRedirectDisplayID: String?
    package var pendingHeadlessDisableConfigID: UUID?

    package func showHome() {
        isDiagnosticsSheetPresented = false
        prefersExpandedDiagnostics = false
        NSApp.activate(ignoringOtherApps: true)
    }

    package func showDiagnostics(expanded: Bool = false) {
        prefersExpandedDiagnostics = expanded
        isDiagnosticsSheetPresented = true
        NSApp.activate(ignoringOtherApps: true)
    }

    package func showSettings() {
        isSettingsSheetPresented = true
        NSApp.activate(ignoringOtherApps: true)
    }

    package func redirectToPermissionGuide(forDisplayID displayID: String) {
        pendingPermissionRedirectDisplayID = displayID
        isDiagnosticsSheetPresented = false
        isSettingsSheetPresented = false
        NSApp.activate(ignoringOtherApps: true)
    }

    package func requestHeadlessDisableConfirmation(for configID: UUID) {
        pendingHeadlessDisableConfigID = configID
        isDiagnosticsSheetPresented = false
        isSettingsSheetPresented = false
        NSApp.activate(ignoringOtherApps: true)
    }
}
