import AppKit
import CoreImage
import Testing
@testable import Tmp

@Test func qrCodeScansBackToTheURL() throws {
    let url = "https://tmp.mthan.dev/My%20Song.mp3"
    let image = try #require(QRCode.image(for: url))
    let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                           options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    let found = detector.features(in: CIImage(cgImage: cg)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    #expect(found == [url])
}
