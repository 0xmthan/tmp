import AppKit
import SwiftUI
import Testing
@testable import Tmp

/// Renders the README screenshots into docs/ from sample data (never this
/// Mac's own files). Only runs with `make screenshots`.
@MainActor
@Suite(.enabled(if: AppModel.isShowcase), .serialized)
struct ScreenshotTests {
    static let docs = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "docs")
    static let panelSize = CGSize(width: 340, height: 580)

    @Test func readmeScreenshots() async throws {
        _ = NSApplication.shared
        let model = try sampleModel()
        try FileManager.default.createDirectory(at: Self.docs, withIntermediateDirectories: true)

        let main = try await render(Panel(model: model), size: Self.panelSize)
        try save(Glass(panel: main), "panel.png")
        let activity = try await render(Panel(model: model, page: .activity, openVisitor: "176.88.40.2"),
                                        size: Self.panelSize)
        try save(Glass(panel: activity), "activity.png")
    }

    // MARK: Sample data

    private func sampleModel() throws -> AppModel {
        // A pretend home folder, so the lists show ~/Desktop and friends.
        let home = FileManager.default.temporaryDirectory.appending(path: "tmp-showcase")
        try? FileManager.default.removeItem(at: home)
        let desktop = home.appending(path: "Desktop"), music = home.appending(path: "Music")
        let downloads = home.appending(path: "Downloads")
        let assets = home.appending(path: "Documents/Brand assets")
        for dir in [desktop, music, downloads, assets] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let poster = desktop.appending(path: "Launch poster.png")
        try png(poster, size: CGSize(width: 900, height: 1200))
        try png(assets.appending(path: "Logo.png"), size: CGSize(width: 512, height: 512))
        let deck = desktop.appending(path: "Pitch deck.pdf")
        try pdf(deck)
        let song = music.appending(path: "Mixdown v3.wav")
        try wav(song, seconds: 2)
        let cover = downloads.appending(path: "Cover art.png")
        try png(cover, size: CGSize(width: 800, height: 800))
        let build = downloads.appending(path: "Build 142.zip")
        try Data(count: 2_400_000).write(to: build)

        let model = AppModel()
        model.cloudflaredVersion = "2026.11.2"
        model.showcase(home: home, items: [deck, poster, song, assets], privateItems: [deck, assets],
                       recent: [cover, build],
                       url: URL(string: "https://tmp.mthan.dev")!,
                       activity: sampleActivity(), version: "0.1.0")
        return model
    }

    private func sampleActivity() -> [RequestLog] {
        let iphone = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
        let mac = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        let windows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0"
        // An old Chrome with no Sec-Fetch or Accept-Language headers: a scanner.
        let scanner = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/96.0.4664.110 Safari/537.36"
        return [
            log("/", ua: mac, ip: "84.241.12.7", country: "NL", colo: "AMS", ago: 1500, size: nil),
            log("/Pitch deck.pdf", ua: mac, ip: "84.241.12.7", country: "NL", colo: "AMS", ago: 1480,
                size: 4_800_000, sent: 4_800_000, state: .done),
            log("/", ua: windows, ip: "92.180.4.31", country: "DE", colo: "FRA", ago: 600, size: nil),
            log("/Launch poster.png", ua: windows, ip: "92.180.4.31", country: "DE", colo: "FRA", ago: 590,
                size: 2_100_000, sent: 2_100_000, state: .done),
            log("/.env", ua: scanner, ip: "45.148.10.92", country: "US", colo: "IAD", ago: 140, size: nil,
                status: 404, browser: false),
            log("/wp-login.php", ua: scanner, ip: "45.148.10.92", country: "US", colo: "IAD", ago: 138, size: nil,
                status: 404, browser: false),
            log("/", ua: iphone, ip: "176.88.40.2", country: "TR", colo: "IST", ago: 70, size: nil),
            log("/Launch poster.png", ua: iphone, ip: "176.88.40.2", country: "TR", colo: "IST", ago: 60,
                size: 2_100_000, sent: 2_100_000, state: .done),
            log("/Mixdown v3.wav", ua: iphone, ip: "176.88.40.2", country: "TR", colo: "IST", ago: 9,
                size: 38_000_000, sent: 15_960_000, state: .active),
        ]
    }

    private func log(_ path: String, ua: String, ip: String, country: String, colo: String, ago: TimeInterval,
                     size: UInt64?, sent: UInt64 = 18_000, state: RequestLog.State = .done,
                     status: Int = 200, browser: Bool = true) -> RequestLog {
        var headers = ["user-agent": ua, "cf-connecting-ip": ip, "cf-ipcountry": country,
                       "cf-ray": "8f\(Int.random(in: 1000...9999))a1b2c3d4-\(colo)"]
        if browser {
            headers["sec-fetch-dest"] = size == nil ? "document" : "audio"
            headers["sec-fetch-mode"] = "navigate"
            headers["accept-language"] = "en-US,en;q=0.9"
        }
        let date = Date().addingTimeInterval(-ago)
        var log = RequestLog(RequestStart(
            id: UUID(), date: date,
            request: HTTPRequest(method: "GET", target: path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!,
                                 headers: headers),
            remoteHost: "127.0.0.1", status: status, contentType: size == nil ? "text/html" : nil,
            bodyLength: size ?? 18_000, rangeStart: 0, fileSize: size))
        log.sent = sent
        log.state = state
        if state != .active { log.endDate = date.addingTimeInterval(4) }
        return log
    }

    // MARK: Rendering

    /// Draws the panel in dark mode on a see-through background, at 2×, in an
    /// offscreen window (AppKit-backed controls like switches need a window).
    private func render(_ view: some View, size: CGSize) async throws -> NSImage {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(2)) // thumbnails load in the background
        host.layoutSubtreeIfNeeded()

        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private func save(_ view: Glass, _ name: String) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let cg = try #require(renderer.cgImage)
        try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            .write(to: Self.docs.appending(path: name))
    }

    // MARK: Sample files

    private func png(_ url: URL, size: CGSize) throws {
        let image = NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.06, blue: 0.25, alpha: 1),
                                NSColor(srgbRed: 0.42, green: 0.25, blue: 0.94, alpha: 1),
                                NSColor(srgbRed: 1.00, green: 0.60, blue: 0.42, alpha: 1)])!
                .draw(in: rect, angle: 70)
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: CGRect(x: rect.midX - rect.width * 0.22, y: rect.midY - rect.width * 0.22,
                                        width: rect.width * 0.44, height: rect.width * 0.44)).fill()
            return true
        }
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    private func pdf(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for title in ["Launch plan", "Timeline", "Thanks"] {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.97, blue: 1, alpha: 1))
            ctx.fill(box)
            ctx.setFillColor(CGColor(srgbRed: 0.36, green: 0.22, blue: 0.79, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 120))
            let text = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 110, weight: .bold),
                .foregroundColor: NSColor(srgbRed: 0.09, green: 0.08, blue: 0.13, alpha: 1)])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            text.draw(at: CGPoint(x: 90, y: 380))
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func wav(_ url: URL, seconds: Int) throws {
        let rate = 44_100, samples = rate * seconds
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(samples * 2))
        for i in 0..<samples { put(Int16(sin(Double(i) * 2 * .pi * 220 / Double(rate)) * 8000)) }
        try data.write(to: url)
    }
}

/// The panel as macOS draws its popover: hanging from the tmp icon in the
/// menu bar, frosted dark glass over a quiet purple backdrop.
private struct Glass: View {
    let panel: NSImage
    static let top: CGFloat = 50, bottom: CGFloat = 40, side: CGFloat = 44, arrow: CGFloat = 9

    var body: some View {
        let size = ScreenshotTests.panelSize
        let shape = PopoverShape(arrow: Self.arrow)
        let shapeSize = CGSize(width: size.width, height: size.height + Self.arrow)
        ZStack(alignment: .top) {
            Wallpaper()
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.black.opacity(0.55))
                .frame(width: size.width, height: size.height)
                .blur(radius: 26)
                .offset(y: Self.top + 16)
            Wallpaper()
                .blur(radius: 36)
                .overlay(Color(white: 0.11).opacity(0.72))
                .mask(alignment: .top) {
                    shape.frame(width: shapeSize.width, height: shapeSize.height).offset(y: Self.top - Self.arrow)
                }
            Image(nsImage: panel)
                .resizable()
                .frame(width: size.width, height: size.height)
                .offset(y: Self.top)
            shape.stroke(.white.opacity(0.13), lineWidth: 1)
                .frame(width: shapeSize.width, height: shapeSize.height)
                .offset(y: Self.top - Self.arrow)
            MenuBar()
        }
        .frame(width: size.width + 2 * Self.side, height: Self.top + size.height + Self.bottom)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// A rounded panel with the little arrow on top pointing at the icon.
private struct PopoverShape: Shape {
    let arrow: CGFloat

    func path(in rect: CGRect) -> Path {
        let body = Path(roundedRect: CGRect(x: 0, y: arrow, width: rect.width, height: rect.height - arrow),
                        cornerRadius: 14, style: .continuous)
        var tip = Path()
        tip.move(to: CGPoint(x: rect.midX - arrow * 1.3, y: arrow + 0.5))
        tip.addQuadCurve(to: CGPoint(x: rect.midX, y: 0), control: CGPoint(x: rect.midX - arrow * 0.4, y: arrow * 0.3))
        tip.addQuadCurve(to: CGPoint(x: rect.midX + arrow * 1.3, y: arrow + 0.5),
                         control: CGPoint(x: rect.midX + arrow * 0.4, y: arrow * 0.3))
        tip.closeSubpath()
        return body.union(tip)
    }
}

/// A menu bar like a real one: status items either side of the tmp icon
/// (open, so highlighted), which is pinned dead centre, right above the
/// panel's arrow.
private struct MenuBar: View {
    static let icon: CGFloat = 30, gap: CGFloat = 9

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2 - Self.icon / 2 - Self.gap
            ZStack {
                Color.black.opacity(0.3)
                HStack(spacing: 0) {
                    HStack(spacing: 13) {
                        Image(systemName: "shield")
                        Text("A")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black.opacity(0.85))
                            .frame(width: 17, height: 13)
                            .background(RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.92)))
                    }
                    .frame(width: half, alignment: .trailing)
                    Spacer(minLength: 0)
                    HStack(spacing: 10) {
                        Battery(percent: 80)
                        Image(systemName: "wifi")
                        Image(systemName: "magnifyingglass")
                        Image(systemName: "switch.2")
                        Spacer(minLength: 0)
                        Text("Mon 13:30").fixedSize()
                    }
                    .padding(.trailing, 14)
                    .frame(width: half, alignment: .leading)
                }
                Image(nsImage: MenuBarIcon.live)
                    .renderingMode(.template)
                    .foregroundStyle(.white)
                    .frame(width: Self.icon, height: 20)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.22)))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .frame(height: 26)
    }
}

/// macOS's battery with the percentage shown: a solid pill, bright up to the
/// charge and dimmer after it, with the number and a charging bolt on top.
private struct Battery: View {
    let percent: Int
    static let size = CGSize(width: 22, height: 11)

    var body: some View {
        ZStack(alignment: .leading) {
            Color.white.opacity(0.42)
            Color.white.opacity(0.95)
                .frame(width: Self.size.width * CGFloat(percent) / 100)
            HStack(spacing: 0) {
                Text("\(percent)").font(.system(size: 8.5, weight: .heavy).monospacedDigit())
                Image(systemName: "bolt.fill").font(.system(size: 6, weight: .heavy))
            }
            .foregroundStyle(.black.opacity(0.82))
            .frame(width: Self.size.width)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
    }
}

/// A quiet backdrop: the icon's night purple with one soft glow up top.
private struct Wallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.12, green: 0.08, blue: 0.24), Color(red: 0.05, green: 0.04, blue: 0.10)],
                           startPoint: .top, endPoint: .bottom)
            Ellipse().fill(Color(red: 0.55, green: 0.36, blue: 0.96).opacity(0.35))
                .frame(width: 420, height: 260).offset(y: -260).blur(radius: 90)
        }
    }
}
