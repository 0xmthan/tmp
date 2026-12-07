// Draws tmp's app icon: a wormhole. A dark squircle with a smooth, off-centre
// tunnel that glows warmer as it goes deeper, ribs that bunch up towards the
// light, and a file about to drop in.
// Usage: swift scripts/make-icon.swift out.png   (1024×1024 PNG)
// `make icon` turns it into AppIcon.icns.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Work top-down (y grows downwards), like the SVG drafts the numbers come from.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func gradient(_ stops: [(CGFloat, UInt32)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
               colors: stops.map { rgb($0.1) } as CFArray, locations: stops.map(\.0))!
}

// macOS icon grid: an 824-pt body centred on the 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Soft drop shadow under the body. (Shadow offsets ignore the flip: -12 is down.)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
ctx.addPath(shape)
ctx.setFillColor(rgb(0x0A0718))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape)
ctx.clip()

// Body: night purple, darker at the bottom.
ctx.drawLinearGradient(gradient([(0, 0x1B1240), (1, 0x0A0718)]),
                       start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])

// The tunnel: one radial gradient from the far end (the light) out to the
// mouth. Its circles slide from `far` to `mouth` as they grow, which is what
// bends the tube.
let mouth = CGPoint(x: 500, y: 560), far = CGPoint(x: 588, y: 444)
let mouthRadius: CGFloat = 360
ctx.drawRadialGradient(gradient([(0, 0xFFFFFF), (0.06, 0xFFE9C7), (0.15, 0xC3A6FF), (0.32, 0x8B62F2),
                                 (0.52, 0x5B37C9), (0.74, 0x3C2490), (1, 0x1A1040)]),
                       startCenter: far, startRadius: 0, endCenter: mouth, endRadius: mouthRadius, options: [])

// Ribs: circles on the same path as the gradient, closer together (and
// brighter) the deeper they are.
for s: CGFloat in [0.93, 0.8, 0.68, 0.57, 0.47, 0.38, 0.3, 0.23, 0.17, 0.12] {
    let centre = CGPoint(x: far.x + s * (mouth.x - far.x), y: far.y + s * (mouth.y - far.y))
    let r = s * mouthRadius
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.2 + 0.25 * (1 - s)))
    ctx.setLineWidth(5 + 7 * s)
    ctx.strokeEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
}
ctx.restoreGState()

// The file, tilted, about to drop in.
ctx.saveGState()
ctx.translateBy(x: 330, y: 690)
ctx.rotate(by: -16 * .pi / 180)
ctx.translateBy(x: -330, y: -690)
let page = CGMutablePath()
page.move(to: CGPoint(x: 282, y: 610))
page.addLine(to: CGPoint(x: 352, y: 610))
page.addLine(to: CGPoint(x: 388, y: 646))
page.addArc(tangent1End: CGPoint(x: 388, y: 770), tangent2End: CGPoint(x: 270, y: 770), radius: 12)
page.addArc(tangent1End: CGPoint(x: 270, y: 770), tangent2End: CGPoint(x: 270, y: 610), radius: 12)
page.addArc(tangent1End: CGPoint(x: 270, y: 610), tangent2End: CGPoint(x: 282, y: 610), radius: 12)
page.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0x0A0718, 0.5))
ctx.addPath(page)
ctx.setFillColor(rgb(0xFFFFFF))
ctx.fillPath()
ctx.restoreGState()
let fold = CGMutablePath()
fold.addLines(between: [CGPoint(x: 352, y: 610), CGPoint(x: 352, y: 646), CGPoint(x: 388, y: 646)])
fold.closeSubpath()
ctx.addPath(fold)
ctx.setFillColor(rgb(0xD9CCFF))
ctx.fillPath()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: out))
print("wrote \(out)")
