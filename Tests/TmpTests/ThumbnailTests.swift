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
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.red.setFill()
    NSRect(x: 0, y: 0, width: 64, height: 64).fill()
    NSGraphicsContext.restoreGraphicsState()
    try #require(rep.representation(using: .png, properties: [:])).write(to: png)

    let size = CGSize(width: 34, height: 34)
    #expect(await Thumbnails.shared.image(for: png, size: size) != nil)
    #expect(await Thumbnails.shared.image(for: dir, size: size) != nil) // folder icon
}
