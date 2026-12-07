import AppKit
import Foundation
import Network
import Observation

enum TunnelMode: String, CaseIterable, Identifiable {
    case named, quick
    var id: Self { self }
}

enum TunnelState: Equatable {
    case off
    case starting
    case live(URL?)
    case failed(String)

    var isRunning: Bool {
        switch self {
        case .starting, .live: true
        case .off, .failed: false
        }
    }
}

/// Everything the panel shows and does: what's shared, the local HTTP server
/// on the pinned port, and the cloudflared process.
@MainActor @Observable
final class AppModel {
    /// Must match the tunnel's Service URL in the Cloudflare dashboard.
    static let port: UInt16 = 28080

    // MARK: State

    /// Files and folders on the shared list. The site's top level lists them
    /// all, even when there's only one.
    private(set) var items: [URL] = []
    private(set) var recent: [URL] = []
    private(set) var tunnel: TunnelState = .off { didSet { onStatusChange?() } }
    private(set) var serverError: String?
    private(set) var requests = 0
    private(set) var hasToken = Keychain.token() != nil
    var cloudflaredVersion = "checking…"

    var mode: TunnelMode {
        didSet { defaults.set(mode.rawValue, forKey: "mode") }
    }
    var hostname: String {
        didSet { defaults.set(hostname, forKey: "hostname") }
    }
    var showHidden: Bool {
        didSet {
            defaults.set(showHidden, forKey: "showHidden")
            applySite()
        }
    }

    /// Lets the status item redraw its icon.
    @ObservationIgnored var onStatusChange: (() -> Void)?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var server: HTTPServer?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var partialLine = ""
    @ObservationIgnored private var quickURL: URL?
    @ObservationIgnored private var lastError: String?

    init() {
        mode = TunnelMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .named
        hostname = defaults.string(forKey: "hostname") ?? "tmp.mthan.dev"
        showHidden = defaults.bool(forKey: "showHidden")
        recent = Self.load("recent", from: defaults)
        items = Self.load("items", from: defaults)
        applySite()
    }

    private static func load(_ key: String, from defaults: UserDefaults) -> [URL] {
        (defaults.stringArray(forKey: key) ?? [])
            .map { URL(filePath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    var publicURL: URL? {
        if case .live(let url) = tunnel { return url }
        return nil
    }

    // MARK: Sharing

    func add(_ urls: [URL]) {
        let new = urls.filter { url in
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) && !items.contains(url)
        }
        guard !new.isEmpty else { return }
        items += new
        recent.removeAll { new.contains($0) }
        saveLists()
        applySite()
        ensureServer()
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        remember(url)
        applySite()
    }

    func removeAll() {
        for url in items.reversed() { remember(url) }
        items = []
        applySite()
    }

    /// Rebuilds what the server answers with from the shared list.
    private func applySite() {
        let site = Site(urls: items, showHidden: showHidden)
        currentHandler = { site.respond($0) }
        server?.handler = currentHandler
    }

    /// Kept here too so a (re)started server picks it up.
    @ObservationIgnored private var currentHandler: HTTPServer.Handler = { _ in .text(404, "not found") }

    private func remember(_ url: URL) {
        recent.removeAll { $0 == url }
        recent.insert(url, at: 0)
        recent = Array(recent.prefix(6))
        saveLists()
    }

    private func saveLists() {
        defaults.set(items.map { $0.path(percentEncoded: false) }, forKey: "items")
        defaults.set(recent.map { $0.path(percentEncoded: false) }, forKey: "recent")
    }

    // MARK: HTTP server

    /// Starts the listener on the pinned port if it isn't up yet. It stays up
    /// once started; changing what's exposed just swaps its handler.
    private func ensureServer() {
        guard server == nil else { return }
        serverError = nil
        do {
            let srv = try HTTPServer(port: Self.port, handler: currentHandler) { [weak self] _, _ in
                Task { @MainActor in self?.requests += 1 }
            }
            server = srv
            srv.start { [weak self] state in
                Task { @MainActor in self?.listenerChanged(state) }
            }
        } catch {
            serverError = "Cannot listen on port \(Self.port): \(error.localizedDescription)"
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .failed(let error), .waiting(let error):
            server?.stop()
            server = nil
            if case .posix(.EADDRINUSE) = error {
                serverError = "Port \(Self.port) is already in use. Is the tmp CLI still running?"
            } else {
                serverError = "Local server stopped: \(error.localizedDescription)"
            }
            if tunnel.isRunning { stopTunnel() }
        case .ready:
            serverError = nil
        default:
            break
        }
    }

    // MARK: Tunnel

    func toggleTunnel() {
        tunnel.isRunning ? stopTunnel() : startTunnel()
    }

    func startTunnel() {
        guard !tunnel.isRunning else { return }
        guard let exe = Cloudflared.executableURL else {
            tunnel = .failed("cloudflared is missing from the app bundle")
            return
        }
        ensureServer()
        if let serverError {
            tunnel = .failed(serverError)
            return
        }

        let origin = "http://localhost:\(Self.port)"
        var env = ProcessInfo.processInfo.environment
        var args = ["tunnel", "--no-autoupdate", "--grace-period", "1s"]
        switch mode {
        case .named:
            guard let token = Keychain.token() else {
                tunnel = .failed("Add your tunnel token in Settings")
                return
            }
            // Via the environment, so the token doesn't show up in `ps`.
            env["TUNNEL_TOKEN"] = token
            args += ["run"]
        case .quick:
            args += ["--url", origin]
        }

        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.consume(text) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.tunnelExited(code) }
        }

        partialLine = ""
        quickURL = nil
        lastError = nil
        stopping = false
        do {
            try p.run()
            process = p
            requests = 0
            tunnel = .starting
        } catch {
            tunnel = .failed("Could not start cloudflared: \(error.localizedDescription)")
        }
    }

    func stopTunnel() {
        guard let p = process else {
            tunnel = .off
            return
        }
        stopping = true
        p.terminate()
        tunnel = .off
    }

    /// Called at quit: cloudflared would outlive the app otherwise.
    func shutdown() {
        server?.stop()
        guard let p = process, p.isRunning else { return }
        stopping = true
        p.terminate()
        let deadline = Date().addingTimeInterval(2)
        while p.isRunning, Date() < deadline { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }

    private func consume(_ text: String) {
        let combined = partialLine + text
        var lines = combined.components(separatedBy: "\n")
        partialLine = lines.removeLast()
        for line in lines { handleLog(line) }
    }

    private func handleLog(_ line: String) {
        if mode == .quick, quickURL == nil,
           let range = line.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression) {
            quickURL = URL(string: String(line[range]))
        }
        if line.contains(" ERR ") {
            lastError = line.components(separatedBy: " ERR ").last?.trimmingCharacters(in: .whitespaces)
        }
        if line.contains("Registered tunnel connection"), case .starting = tunnel {
            switch mode {
            case .named: tunnel = .live(URL(string: "https://\(hostname)"))
            case .quick: tunnel = .live(quickURL)
            }
        }
    }

    private func tunnelExited(_ code: Int32) {
        process = nil
        if stopping {
            stopping = false
            return
        }
        tunnel = .failed(lastError ?? "cloudflared exited (code \(code))")
    }

    // MARK: Settings

    func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.setToken(trimmed.isEmpty ? nil : trimmed)
        hasToken = Keychain.token() != nil
    }

    func removeToken() {
        Keychain.setToken(nil)
        hasToken = false
    }
}
