import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

package struct LocalQRCodeView: View {
    package let content: String
    package let size: CGFloat

    package init(content: String, size: CGFloat = 160) {
        self.content = content
        self.size = size
    }

    package var body: some View {
        Group {
            if let image = Self.renderQRCodeImage(for: content) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "qrcode")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
                    .padding(size * 0.15)
            }
        }
        .frame(width: size, height: size)
        .padding(max(4, size * 0.06))
        .background(Color.white, in: RoundedRectangle(cornerRadius: max(8, size * 0.10), style: .continuous))
    }

    private static let context = CIContext()

    private static func renderQRCodeImage(for string: String) -> NSImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
