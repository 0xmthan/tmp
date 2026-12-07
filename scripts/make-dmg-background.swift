// The DMG window background. Usage: swift make-dmg-background.swift out.png [scale]
// Icon positions must match scripts/dmg-settings.py.
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
let out = args.first ?? "background.png"
let scale = CGFloat(Double(args.dropFirst().first ?? "1") ?? 1)
let size = CGSize(width: 640, height: 400)

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                           pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.translateBy(x: 0, y: size.height)
ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func gradient(_ stops: [(CGFloat, UInt32, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
               colors: stops.map { rgb($0.1, $0.2) } as CFArray, locations: stops.map(\.0))!
}

ctx.drawLinearGradient(gradient([(0, 0x1B1240, 1), (1, 0x0A0718, 1)]),
                       start: .zero, end: CGPoint(x: 0, y: size.height), options: [])

// Finder draws icon labels in black, so they need a light card behind them.
for centre in [CGPoint(x: 170, y: 180), CGPoint(x: 470, y: 180)] {
    let card = CGRect(x: centre.x - 72, y: centre.y - 74, width: 144, height: 164)
    let path = CGPath(roundedRect: card, cornerWidth: 26, cornerHeight: 26, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 36, color: rgb(0x8B62F2, 0.55))
    ctx.addPath(path)
    ctx.setFillColor(rgb(0xF1ECFF))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0, 0xFAF8FF, 1), (1, 0xE6DCFF, 1)]),
                           start: CGPoint(x: 0, y: card.minY), end: CGPoint(x: 0, y: card.maxY), options: [])
    ctx.restoreGState()
}

let start = CGPoint(x: 258, y: 180), end = CGPoint(x: 382, y: 180)
let control = CGPoint(x: 320, y: 150)
let arc = CGMutablePath()
arc.move(to: start)
arc.addQuadCurve(to: end, control: control)
ctx.saveGState()
ctx.addPath(arc)
ctx.setStrokeColor(rgb(0xC3A6FF))
ctx.setLineWidth(4)
ctx.setLineCap(.round)
ctx.setLineDash(phase: 0, lengths: [0.1, 10])
ctx.strokePath()
ctx.restoreGState()

let angle = atan2(end.y - control.y, end.x - control.x)
ctx.saveGState()
ctx.translateBy(x: end.x, y: end.y)
ctx.rotate(by: angle)
let head = CGMutablePath()
head.addLines(between: [CGPoint(x: -13, y: -10), CGPoint(x: 2, y: 0), CGPoint(x: -13, y: 10)])
ctx.addPath(head)
ctx.setStrokeColor(rgb(0xC3A6FF))
ctx.setLineWidth(4)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
let style = NSMutableParagraphStyle()
style.alignment = .center
let hint = NSAttributedString(string: "Drag tmp into Applications to install it", attributes: [
    .font: NSFont.systemFont(ofSize: 15, weight: .medium),
    .foregroundColor: NSColor(cgColor: rgb(0xFFFFFF))!,
    .paragraphStyle: style,
])
hint.draw(in: CGRect(x: 0, y: 312, width: size.width, height: 24))
let note = NSAttributedString(string: "Then open it from Applications; it lives in the menu bar.", attributes: [
    .font: NSFont.systemFont(ofSize: 12),
    .foregroundColor: NSColor(cgColor: rgb(0xC3A6FF, 0.8))!,
    .paragraphStyle: style,
])
note.draw(in: CGRect(x: 0, y: 338, width: size.width, height: 20))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: out))
print("wrote \(out)")
