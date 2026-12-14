import AppKit
import CoreImage

/// Where a gift can go. Opening an address hands it to the browser; nothing here makes a request.
enum SupportOffer {
    static let sponsors = URL(string: "https://github.com/sponsors/jefkoslowski")!
    static let kofi = URL(string: "https://ko-fi.com/jefkoslowski")!
    /// A random Pix key (EVP): a public receiving key, so it lives in the app.
    static let pixKey = "fef93b35-3484-42a4-ad4a-1e6c669568b6"
    /// EMV merchant name (ASCII, 25 characters at most) and city (15), shown by the bank before the payer confirms.
    static let pixName = "JEFERSON KOSLOWSKI"
    static let pixCity = "SAO PAULO"

    /// The Mac's region. The `supportRegion` default overrides it, so the Brazil variant can be checked on any Mac.
    static var region: String {
        UserDefaults.standard.string(forKey: "supportRegion") ?? Locale.autoupdatingCurrent.region?.identifier ?? ""
    }

    static var pix: PixOffer? {
        Core.showsPix(region: region, key: pixKey) ? PixOffer(key: pixKey, payload: Core.pixPayload(key: pixKey, name: pixName, city: pixCity)) : nil
    }

    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

struct PixOffer: Equatable {
    var key: String
    var payload: String
}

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
