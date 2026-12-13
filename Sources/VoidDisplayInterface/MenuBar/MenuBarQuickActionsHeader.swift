import SwiftUI
import VoidDisplayDesignSystem

package struct MenuBarQuickActionsHeader: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    package let summary: MenuBarSummary
    package let openMainWindow: @MainActor () -> Void

    package init(
        summary: MenuBarSummary,
        openMainWindow: @escaping @MainActor () -> Void
    ) {
        self.summary = summary
        self.openMainWindow = openMainWindow
    }

    package var body: some View {
        let tokens = theme.palette(for: colorScheme)
        HStack(alignment: .center, spacing: AppUI.Spacing.small) {
            HStack(alignment: .center, spacing: AppUI.Spacing.medium) {
                MenuBarSummaryStatusItem(
                    title: String(localized: "Running"),
                    value: "\(summary.runningVirtualDisplayCount)",
                    systemImage: "checkmark.rectangle.stack",
                    tint: summary.runningVirtualDisplayCount > 0 ? tokens.sharingGreen : tokens.inkSecondary,
                    isActive: summary.runningVirtualDisplayCount > 0,
                    minimumValueDigitCount: 1
                )

                MenuBarSummaryStatusItem(
                    title: String(localized: "Preview"),
                    value: "\(summary.previewingCount)",
                    systemImage: "dot.scope.display",
                    tint: summary.previewingCount > 0 ? tokens.sharingGreen : tokens.inkSecondary,
                    isActive: summary.previewingCount > 0,
                    minimumValueDigitCount: 1
                )

                MenuBarSummaryStatusItem(
                    title: String(localized: "Web Sharing"),
                    value: "\(summary.sharingCount)",
                    systemImage: "network",
                    tint: summary.sharingCount > 0 ? tokens.sharingGreen : tokens.inkSecondary,
                    isActive: summary.sharingCount > 0,
                    minimumValueDigitCount: 1
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("menu_bar_runtime_summary")

            Spacer(minLength: AppUI.Spacing.xSmall)

            Button("Open VoidDisplay", systemImage: "macwindow", action: openMainWindow)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(Text("Open VoidDisplay"))
                .accessibilityIdentifier("menu_bar_open_main_window_button")
        }
    }
}

package struct MenuBarSummary: Equatable {
    let virtualDisplayCount: Int
    let runningVirtualDisplayCount: Int
    let previewingCount: Int
    let sharingCount: Int
    let activeViewerCount: Int

    package init(_ items: [DisplayItem]) {
        virtualDisplayCount = items.count
        runningVirtualDisplayCount = items.count { $0.isEnabled }
        previewingCount = items.count { $0.isPreviewing }
        sharingCount = items.count { $0.isSharing }
        activeViewerCount = items.reduce(0) { $0 + $1.viewerCount }
    }
}

package struct MenuBarSummaryStatusItem: View {
    package let title: String
    package let value: String
    package let systemImage: String
    package let tint: Color
    package let isActive: Bool
    package let minimumValueDigitCount: Int

    package init(
        title: String,
        value: String,
        systemImage: String,
        tint: Color,
        isActive: Bool,
        minimumValueDigitCount: Int = 0
    ) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
        self.tint = tint
        self.isActive = isActive
        self.minimumValueDigitCount = minimumValueDigitCount
    }

    package var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 14)

            Text(title)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ZStack(alignment: .leading) {
                if minimumValueDigitCount > 0 {
                    Text(String(repeating: "8", count: minimumValueDigitCount))
                        .hidden()
                        .accessibilityHidden(true)
                }

                Text(value)
            }
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(valueForegroundColor)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .font(.caption)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(title): \(value)"))
    }

    private var valueForegroundColor: Color {
        isActive ? tint : .secondary
    }
}
