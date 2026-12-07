// Draws tmp's app icon: a purple squircle with a white cloud.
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

// macOS icon grid: an 824-pt body centred on the 1024 canvas.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

// Soft drop shadow under the body.
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
NSColor(srgbRed: 0.45, green: 0.28, blue: 0.9, alpha: 1).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()

// Body: the app's purple, lighter at the top.
NSGradient(colors: [
    NSColor(srgbRed: 0.66, green: 0.50, blue: 1.00, alpha: 1),
    NSColor(srgbRed: 0.55, green: 0.36, blue: 0.96, alpha: 1),
    NSColor(srgbRed: 0.38, green: 0.20, blue: 0.82, alpha: 1),
])!.draw(in: shape, angle: -90)

// A faint sheen on the upper half.
NSGraphicsContext.saveGraphicsState()
shape.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// The cloud, white, with a soft shadow so it lifts off the purple.
let config = NSImage.SymbolConfiguration(pointSize: 400, weight: .regular)
let symbol = NSImage(systemSymbolName: "cloud.fill", accessibilityDescription: nil)!
    .withSymbolConfiguration(config)!
let white = NSImage(size: symbol.size, flipped: false) { rect in
    symbol.draw(in: rect)
    NSColor.white.set()
    rect.fill(using: .sourceAtop)
    return true
}
let cloudWidth: CGFloat = 560
let cloudHeight = cloudWidth * symbol.size.height / symbol.size.width
let cloudRect = NSRect(x: (size - cloudWidth) / 2, y: (size - cloudHeight) / 2 - 10,
                       width: cloudWidth, height: cloudHeight)
NSGraphicsContext.saveGraphicsState()
let glow = NSShadow()
glow.shadowColor = NSColor(srgbRed: 0.2, green: 0.05, blue: 0.5, alpha: 0.45)
glow.shadowBlurRadius = 30
glow.shadowOffset = NSSize(width: 0, height: -14)
glow.set()
white.draw(in: cloudRect)
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: out))
print("wrote \(out)")
