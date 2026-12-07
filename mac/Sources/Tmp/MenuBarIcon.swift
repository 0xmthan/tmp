import AppKit

/// The menu bar glyph: the app icon's wormhole as three offset rings, drawn as
/// an 18-pt template image so macOS tints it for light and dark menu bars.
/// Off: outlines. Live: filled, darker towards the centre. Connecting: the
/// rings light up one after another, moving inward. Failed: slashed through.
enum MenuBarIcon {
    private static let size = NSSize(width: 18, height: 18)
    /// The same tunnel as the app icon, scaled down: circles slide from
    /// `far` (the light) to `mouth` as they grow.
    private static let mouth = CGPoint(x: 8.6, y: 9.9), far = CGPoint(x: 10.7, y: 7.1)
    private static let mouthRadius: CGFloat = 7.3
    private static let rings: [CGFloat] = [1, 0.62, 0.28]
    private static let lineWidth: CGFloat = 1.3

    static var off: NSImage { image { ctx in strokeRings(ctx) } }

    static var live: NSImage {
        image { ctx in
            for (s, alpha) in zip(rings, [0.3, 0.55, 1.0] as [CGFloat]) {
                ctx.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                ctx.fillEllipse(in: rect(s))
            }
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect(1).insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        }
    }

    static var failed: NSImage {
        image { ctx in
            strokeRings(ctx)
            ctx.setLineCap(.round)
            ctx.setBlendMode(.clear) // a gap either side of the slash
            ctx.setLineWidth(3.6)
            ctx.strokeLineSegments(between: [CGPoint(x: 2.5, y: 2.5), CGPoint(x: 15.5, y: 15.5)])
            ctx.setBlendMode(.normal)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeLineSegments(between: [CGPoint(x: 2.5, y: 2.5), CGPoint(x: 15.5, y: 15.5)])
        }
    }

    /// One frame of the connecting animation, `time` seconds in: each ring
    /// fades up and back over 1.2 s, the inner ones 0.3 s behind the outer.
    static func connecting(time: TimeInterval) -> NSImage {
        image { ctx in
            for (i, s) in rings.enumerated() {
                let t = (time - Double(i) * 0.3).truncatingRemainder(dividingBy: 1.2) / 1.2
                let wave = 1 - abs(2 * (t < 0 ? t + 1 : t) - 1) // 0 → 1 → 0
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.25 + 0.75 * wave).cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.strokeEllipse(in: rect(s).insetBy(dx: lineWidth / 2 * s, dy: lineWidth / 2 * s))
            }
        }
    }

    private static func rect(_ s: CGFloat) -> CGRect {
        let c = CGPoint(x: far.x + s * (mouth.x - far.x), y: far.y + s * (mouth.y - far.y))
        let r = s * mouthRadius
        return CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
    }

    private static func strokeRings(_ ctx: CGContext) {
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(lineWidth)
        for s in rings {
            ctx.strokeEllipse(in: rect(s).insetBy(dx: lineWidth / 2 * s, dy: lineWidth / 2 * s))
        }
    }

    /// Top-down (flipped) so the numbers match the drafts.
    private static func image(_ draw: @escaping (CGContext) -> Void) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(ctx)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "tmp"
        return image
    }
}
