import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

package enum SharingConnectionText {
    package static func status(_ count: Int) -> String {
        count == 0 ? String(localized: "Waiting for connections") : String(localized: "\(count) active connections")
    }
}

package enum ShareQRCode {
    package static func image(for url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let extent = code.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: extent)
        let scale = max(1, floor(256 / extent.width))
        let image = code.composited(over: white).transformed(by: .init(scaleX: scale, y: scale))
        return CIContext().createCGImage(image, from: image.extent)
    }
}
