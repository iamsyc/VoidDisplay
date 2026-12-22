import VoidDisplayDesignSystem
import SwiftUI

package struct CapturePreviewToolbar: ToolbarContent {
    @Binding var scaleMode: CapturePreviewScaleMode
    let cursorCapture: Binding<Bool>
    @Binding var isFloatingPinned: Bool
    let isUpdatingCursorCapture: Bool
    let isSharingDisplay: Bool

    package var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Scale Mode", selection: $scaleMode) {
                ForEach(CapturePreviewScaleMode.allCases, id: \.self) { mode in
                    Text(mode.title)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .frame(width: 128)
            .help(String(localized: "Fit the display in the window or view the original pixels."))
            .accessibilityIdentifier("capture_preview_scale_mode_picker")
            .accessibilityValue(Text(scaleMode.title))
        }
        ToolbarItem(placement: .automatic) {
            HStack(spacing: AppUI.Spacing.small + 2) {
                Text(String(localized: "Cursor"))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                Toggle(String(localized: "Cursor"), isOn: cursorCapture)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Cursor"))
                    .accessibilityIdentifier("capture_preview_cursor_toggle")
            }
            .padding(.horizontal, AppUI.Spacing.xSmall)
            .disabled(isUpdatingCursorCapture || isSharingDisplay)
            .help(isSharingDisplay ? String(localized: "The cursor stays visible while sharing.")
                  : String(localized: "Show the cursor in this preview."))
        }
        ToolbarItem(placement: .automatic) {
            Toggle(isOn: $isFloatingPinned) {
                Label(
                    String(localized: "Pin on Top"),
                    systemImage: isFloatingPinned ? "pin.fill" : "pin"
                )
            }
            .toggleStyle(.button)
            .help(isFloatingPinned ? String(localized: "Unpin preview window") : String(localized: "Keep preview window on top"))
            .accessibilityIdentifier("capture_preview_pin_toggle")
        }
    }
}
