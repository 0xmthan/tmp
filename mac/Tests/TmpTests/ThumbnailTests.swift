import AppKit
import Testing
@testable import Tmp

@MainActor
@Test func thumbnailsForImagesAndFolders() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tmp-thumbs-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let png = dir.appending(path: "red.png")
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    for x in 0..<64 { for y in 0..<64 { rep.setColor(.red, atX: x, y: y) } }
    try #require(rep.representation(using: .png, properties: [:])).write(to: png)

    let size = CGSize(width: 34, height: 34)
    #expect(await Thumbnails.shared.image(for: png, size: size) != nil)
    #expect(await Thumbnails.shared.image(for: dir, size: size) != nil) // folder icon
}
