import AppKit
import CoreImage

/// Draws a QR on this Mac with CoreImage.
enum QRImage {
    /// The largest code that fits in `points` with every module the same whole number of pixels at `scale`, so it may be a little
    /// smaller than `points`: a fractional module would be 3 pixels wide in one place and 4 in the next.
    static func make(payload: String, points: CGFloat, scale: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0 else { return nil }
        let pixelScale = max(scale, 1)
        let factor = max(1, floor(points * pixelScale / extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        guard let cg = context.createCGImage(scaled, from: scaled.extent.integral) else { return nil }
        let side = extent.width * factor / pixelScale
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }
}
