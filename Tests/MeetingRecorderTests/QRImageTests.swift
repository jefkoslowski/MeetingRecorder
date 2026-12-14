import AppKit
import CoreImage
import Testing

// Intent: the Support window's Pix QR decodes to the static code, and every module is the same whole number of pixels.
@Suite struct QRImageTests {
    // The static code for the Pix key (core/src/support.rs owns its derivation).
    let payload = "00020101021126580014br.gov.bcb.pix0136fef93b35-3484-42a4-ad4a-1e6c669568b65204000053039865802BR5918JEFERSON KOSLOWSKI6009SAO PAULO62070503***63044724"

    private func cgImage(_ image: NSImage) -> CGImage { image.cgImage(forProposedRect: nil, context: nil, hints: nil)! }

    @Test func theQRDecodesToThePayload() throws {
        let image = try #require(QRImage.make(payload: payload, points: 150, scale: 2))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let found = detector.features(in: CIImage(cgImage: cgImage(image))).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [payload])
    }

    // The payload makes a 47-module code at error correction M, so whole modules in 150 points are 3 px at 1x and 6 px at 2x (141 and 282 pixels; 150 would need 3.19 and 6.38).
    @Test(arguments: [(CGFloat(1), 141), (CGFloat(2), 282)])
    func everyModuleIsTheSameWholeNumberOfPixels(scale: CGFloat, pixels: Int) throws {
        let image = try #require(QRImage.make(payload: payload, points: 150, scale: scale))
        #expect(cgImage(image).width == pixels)
        #expect(cgImage(image).height == pixels)
        #expect(image.size.width * scale == CGFloat(pixels))
    }
}
