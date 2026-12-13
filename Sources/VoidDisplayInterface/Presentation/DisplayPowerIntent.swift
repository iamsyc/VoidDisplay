extension DisplayItem {
    var powerIntent: DisplayIntent? {
        guard canChangeDisplay else { return nil }
        switch kind {
        case .virtual:
            return .setRunning(reference, enabled: !isEnabled)
        case .externalEnhanceable:
            if hasCompanion { return .disableEnhancement(reference) }
            return preferredScale.map { .enhance(reference, $0) }
        case .builtInRetina, .externalNativeRetina:
            return nil
        }
    }
}
