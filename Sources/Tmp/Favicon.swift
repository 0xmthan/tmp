import AppKit

/// The app icon as the site's favicon: inline in every page tmp makes
/// (listings, the player, errors), and at /favicon.ico when nothing shared
/// answers there, for browsers that ask for it on their own.
enum Favicon {
    /// 64×64 PNG of AppIcon.icns, or nil outside the app bundle (tests).
    static let png: Data? = {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: url),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }()

    /// The <link> for a page's head; empty when there's no icon.
    static let linkTag: String = png.map {
        #"<link rel="icon" type="image/png" href="data:image/png;base64,"# + $0.base64EncodedString() + #"">"#
    } ?? ""

    static var response: HTTPResponse? {
        png.map {
            HTTPResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "max-age=86400")],
                         body: .data($0))
        }
    }
}
