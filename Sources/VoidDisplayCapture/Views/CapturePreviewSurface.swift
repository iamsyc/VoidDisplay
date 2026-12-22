import SwiftUI

package struct CapturePreviewSurface: View {
    @Environment(\.displayScale) private var displayScale
    let hasSession: Bool
    let renderer: ZeroCopyPreviewRenderer
    let scaleMode: CapturePreviewScaleMode
    let aspect: CGSize

    package var body: some View {
        if hasSession && renderer.hasReceivedFrame {
            if scaleMode == .fit {
                ZeroCopyPreviewLayerView(renderer: renderer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let size = CapturePreviewGeometry.nativeFrameSizeInPoints(
                    framePixelSize: renderer.framePixelSize, scaleFactor: displayScale, fallbackAspect: aspect
                )
                ScrollView([.horizontal, .vertical]) {
                    ZeroCopyPreviewLayerView(renderer: renderer)
                        .frame(width: size.width, height: size.height)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ProgressView(String(localized: "Waiting for the first frame…"))
                .controlSize(.small)
                .colorScheme(.dark)
                .accessibilityIdentifier("capture_preview_loading")
        }
    }
}
