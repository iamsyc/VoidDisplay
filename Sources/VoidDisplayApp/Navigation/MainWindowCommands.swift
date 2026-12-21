import SwiftUI

struct MainWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let navigation: AppNavigationController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(String(localized: "Open VoidDisplay")) {
                openWindow(id: AppWindowID.main)
                navigation.showHome()
            }
            .keyboardShortcut("n")
        }

        CommandMenu(String(localized: "Display")) {
            Button(String(localized: "Arrange in System Settings…")) {
                SystemDisplaysPreferencesLauncher.openDisplaysArrangement()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Divider()

            Button(String(localized: "Runtime Diagnostics…")) {
                openWindow(id: AppWindowID.main)
                navigation.showDiagnostics()
            }
        }
    }
}
