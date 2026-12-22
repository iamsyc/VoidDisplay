import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

package struct LocalQRCodeView: View {
    package let content: String
    package let size: CGFloat
    @State private var code: (content: String, image: CGImage?)?

    package init(content: String, size: CGFloat = 160) {
        self.content = content
        self.size = size
    }

    package var body: some View {
        Group {
            if let code, code.content == content, let image = code.image {
                Image(decorative: image, scale: 1)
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
        .task(id: content) {
            let image = await Self.renderQRCodeImage(for: content)
            guard !Task.isCancelled else { return }
            code = (content, image)
        }
    }

    nonisolated private static let context = CIContext()

    @concurrent package static func renderQRCodeImage(for string: String) async -> CGImage? {
        guard !Task.isCancelled, !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: extent)
        let scaled = outputImage.composited(over: white).transformed(by: .init(scaleX: 8, y: 8))
        return context.createCGImage(scaled, from: scaled.extent)
    }
}
