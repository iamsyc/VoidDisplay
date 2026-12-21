import SwiftUI
import Testing
import VoidDisplayDesignSystem

struct DisplayThemeTests {
    @Test @MainActor func changingThemeDoesNotMutateOtherScenesOrAppearance() {
        var first = EnvironmentValues()
        let second = EnvironmentValues()
        let original = second.displayTheme
        var highContrast = first.displayTheme
        highContrast.dark.accent = .yellow
        highContrast.dark.inkPrimary = .white
        highContrast.light.accent = .indigo
        first.displayTheme = highContrast
        #expect(first.displayTheme.palette(for: .dark).accent == Color.yellow)
        #expect(first.displayTheme.palette(for: .dark).inkPrimary == Color.white)
        #expect(first.displayTheme.palette(for: .light).accent == Color.indigo)
        #expect(second.displayTheme.palette(for: .dark).accent == original.dark.accent)
        #expect(original.dark.accent != highContrast.dark.accent)
    }
}
