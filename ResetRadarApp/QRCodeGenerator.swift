import AppKit
import CoreImage
import Foundation

/// Native CoreImage QR code generator — zero third-party dependencies, zero network calls.
enum QRCodeGenerator {
    static func image(for content: String, dimension: CGFloat = 148) -> NSImage? {
        guard !content.isEmpty,
              let data = content.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let scaleX = dimension / output.extent.width
        let scaleY = dimension / output.extent.height
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let rep = NSCIImageRep(ciImage: scaled)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}
