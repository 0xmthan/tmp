import AppKit
import Foundation
import Network
import Observation
import ServiceManagement

enum TunnelMode: String, CaseIterable, Identifiable {
    case named, quick, local
    var id: Self { self }
}

/// What the site serves: the shared files, or an app running on a local port.
enum Source: String, CaseIterable, Identifiable {
    case files, port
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
    /// Every request, oldest first (capped). Kept in memory only.
    private(set) var activity: [RequestLog] = []
    /// (Skipped for the README screenshots, which run outside the app and
    /// would make macOS ask for Keychain access.)
    private(set) var hasToken = AppModel.isShowcase || Keychain.token() != nil
    /// Set while sharing on the local network if the macOS firewall is on.
    private(set) var firewallOn = false
    var cloudflaredVersion = "checking…"
    /// Newer releases on GitHub. Started by the app delegate, not here, so
    /// tests that make a model don't call GitHub.
    let updates = Updates()
    /// Paths under this folder show as ~/… in the lists.
    @ObservationIgnored var displayHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)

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
    var useIndex: Bool {
        didSet {
            defaults.set(useIndex, forKey: "useIndex")
            applySite()
        }
    }
    /// New shares get a private link instead of being listed at the domain.
    var privateByDefault: Bool {
        didSet { defaults.set(privateByDefault, forKey: "privateByDefault") }
    }
    /// Private items' tokens, by path: their links are /<token>/<name>, and
    /// they're left out of the listing at the domain.
    private(set) var tokens: [String: String] = [:]
    var source: Source {
        didSet {
            defaults.set(source.rawValue, forKey: "source")
            applySite()
            if source == .port, server == nil { Task { await ensureServer(lan: false) } }
            watchPort()
        }
    }
    /// The local port Port mode forwards to.
    var targetPort: Int {
        didSet {
            defaults.set(targetPort, forKey: "targetPort")
            applySite()
            portListening = nil
            watchPort()
        }
    }
    /// Whether something answers on targetPort (nil: not checked yet).
    private(set) var portListening: Bool?

    /// Lets the status item redraw its icon.
    @ObservationIgnored var onStatusChange: (() -> Void)?

    /// Pinned: the panel stays open when you click elsewhere, until you click
    /// the menu bar icon (or unpin).
    var pinned = false { didSet { onPinChange?(pinned) } }
    @ObservationIgnored var onPinChange: ((Bool) -> Void)?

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
        useIndex = defaults.bool(forKey: "useIndex")
        privateByDefault = defaults.object(forKey: "privateByDefault") as? Bool ?? true
        tokens = defaults.dictionary(forKey: "tokens") as? [String: String] ?? [:]
        source = Source(rawValue: defaults.string(forKey: "source") ?? "") ?? .files
        let port = defaults.integer(forKey: "targetPort")
        targetPort = (1...65535).contains(port) ? port : 3000
        recent = Self.load("recent", from: defaults)
        items = Self.load("items", from: defaults)
        activity = ActivityStore.load()
        applySite()
        watchPort()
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
        source = .files // adding files means you want to share files
        items += new
        if privateByDefault {
            for url in new { tokens[url.path(percentEncoded: false)] = Self.newToken() }
        }
        recent.removeAll { new.contains($0) }
        saveLists()
        applySite()
        if server == nil { Task { await ensureServer(lan: false) } }
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        tokens[url.path(percentEncoded: false)] = nil
        remember(url)
        applySite()
    }

    func clearRecent() {
        recent = []
        saveLists()
    }

    func removeAll() {
        for url in items.reversed() { remember(url) }
        items = []
        tokens = [:]
        applySite()
    }

    // MARK: Private links

    func token(for url: URL) -> String? { tokens[url.path(percentEncoded: false)] }

    /// Private: a new token, so any earlier private link stops working.
    /// Public: listed at the domain under its name.
    func setPrivate(_ url: URL, _ on: Bool) {
        tokens[url.path(percentEncoded: false)] = on ? Self.newToken() : nil
        saveLists()
        applySite()
    }

    /// 22 random letters and digits (about 131 bits): far too many to guess.
    /// SystemRandomNumberGenerator is the system's secure generator.
    nonisolated static func newToken() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<22).map { _ in alphabet.randomElement(using: &rng)! })
    }

    /// Rebuilds what the server answers with: the shared list, or the app.
    private func applySite() {
        switch source {
        case .files:
            let site = Site(urls: items, tokens: tokens, showHidden: showHidden, useIndex: useIndex)
            currentHandler = { site.respond($0) }
        case .port:
            let port = UInt16(clamping: targetPort)
            currentHandler = { _ in HTTPResponse(status: 0, body: .proxy(port: port)) }
        }
        server?.handler = currentHandler
    }

    // MARK: Port mode

    @ObservationIgnored private var portWatch: Task<Void, Never>?

    /// In Port mode, checks every couple of seconds whether the app is up, so
    /// the panel can say "nothing on :3000" before anyone hits a 502.
    private func watchPort() {
        portWatch?.cancel()
        guard source == .port else { portWatch = nil; return }
        let port = targetPort
        portWatch = Task { [weak self] in
            while !Task.isCancelled {
                let up = await Self.isListening(port: port)
                guard !Task.isCancelled else { return }
                self?.portListening = up
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Tries to connect to localhost:port (IPv4 or IPv6) for up to a second.
    nonisolated static func isListening(port: Int) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let conn = NWConnection(host: "localhost", port: p, using: .tcp)
        let result = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let once = OnceFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.fire() { done.resume(returning: true) }
                case .waiting, .failed: if once.fire() { done.resume(returning: false) }
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if once.fire() { done.resume(returning: false) }
            }
        }
        conn.cancel()
        return result
    }

    // MARK: Launch at login

    /// Registered as a login item (System Settings → General → Login Items).
    var launchAtLogin: Bool {
        get {
            access(keyPath: \.launchAtLogin)
            return SMAppService.mainApp.status == .enabled
        }
        set {
            withMutation(keyPath: \.launchAtLogin) {
                do {
                    if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    loginItemError = nil
                } catch {
                    loginItemError = error.localizedDescription
                }
            }
        }
    }
    private(set) var loginItemError: String?

    /// macOS wants you to OK it in System Settings first.
    var loginItemNeedsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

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
        defaults.set(tokens, forKey: "tokens")
    }

    // MARK: HTTP server

    /// Whether the running server accepts connections from the local network.
    @ObservationIgnored private var serverIsLAN = false

    /// Makes sure the listener is up on the pinned port, open to the local
    /// network or loopback-only as asked; rebinds if it's up the other way.
    /// Changing what's shared never restarts it, just swaps its handler.
    /// Returns false (with `serverError` set) if it couldn't listen.
    @discardableResult
    private func ensureServer(lan: Bool) async -> Bool {
        if let current = server, serverIsLAN != lan {
            server = nil
            await current.stopAndWait()
        }
        if server != nil { return serverError == nil }

        serverError = nil
        let srv: HTTPServer
        do {
            srv = try HTTPServer(port: Self.port, lan: lan, handler: currentHandler) { [weak self] event in
                Task { @MainActor in self?.record(event) }
            }
        } catch {
            serverError = "Cannot listen on port \(Self.port): \(error.localizedDescription)"
            return false
        }
        server = srv
        serverIsLAN = lan

        // Wait for the first verdict: listening, or failed.
        let once = Once()
        return await withCheckedContinuation { done in
            srv.start { [weak self] state in
                Task { @MainActor in
                    self?.listenerChanged(state)
                    switch state {
                    case .ready: if once.fire() { done.resume(returning: true) }
                    case .failed, .waiting, .cancelled: if once.fire() { done.resume(returning: false) }
                    default: break
                    }
                }
            }
        }
    }

    // MARK: Activity

    private static let activityLimit = 500

    private func record(_ event: ServerEvent) {
        switch event {
        case .started(let start):
            requests += 1
            activity.append(RequestLog(start))
            if activity.count > Self.activityLimit {
                activity.removeFirst(activity.count - Self.activityLimit)
            }
            scheduleSave()
        case .progress(let id, let sent):
            update(id) { $0.sent = sent }
        case .finished(let id, let sent, let completed):
            update(id) {
                $0.sent = sent
                $0.state = completed ? .done : .stopped
                $0.endDate = Date()
            }
            scheduleSave()
        }
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// Writes the log a moment after things settle, not on every request.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            saveTask = nil
            let snapshot = activity
            await Task.detached(priority: .utility) { try? ActivityStore.save(snapshot) }.value
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        try? ActivityStore.save(activity)
    }

    /// Recent requests sit at the end, so search backwards.
    private func update(_ id: UUID, _ change: (inout RequestLog) -> Void) {
        guard let i = activity.lastIndex(where: { $0.id == id }) else { return }
        change(&activity[i])
    }

    func clearActivity() {
        activity.removeAll { $0.state != .active }
        saveNow()
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .failed(let error), .waiting(let error):
            server?.stop()
            server = nil
            if case .posix(.EADDRINUSE) = error {
                serverError = "Port \(Self.port) is already in use. Is another copy of tmp running?"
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
        tunnel = .starting
        Task { await start() }
    }

    private func start() async {
        if mode == .local {
            await startLocal()
            return
        }
        guard let exe = Cloudflared.executableURL else {
            tunnel = .failed("cloudflared is missing from the app bundle")
            return
        }
        let listening = await ensureServer(lan: false)
        guard tunnel == .starting else { return } // switched off meanwhile
        guard listening else {
            tunnel = .failed(serverError ?? "Could not start the local server")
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
        case .local:
            return // handled by startLocal()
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
        } catch {
            tunnel = .failed("Could not start cloudflared: \(error.localizedDescription)")
        }
    }

    /// Local network mode: no cloudflared, the server itself opens up to the
    /// network and devices on the same Wi-Fi use this Mac's address.
    private func startLocal() async {
        guard let ip = LocalNetwork.address() else {
            tunnel = .failed("Not connected to a Wi-Fi or Ethernet network")
            return
        }
        let listening = await ensureServer(lan: true)
        guard tunnel == .starting else { return }
        guard listening else {
            tunnel = .failed(serverError ?? "Could not open the server to the network")
            await ensureServer(lan: false)
            return
        }
        requests = 0
        firewallOn = LocalNetwork.firewallEnabled()
        tunnel = .live(URL(string: "http://\(ip):\(Self.port)/"))
    }

    func stopTunnel() {
        if serverIsLAN {
            // Close the network side again; the tunnel origin stays loopback-only.
            tunnel = .off
            Task { await ensureServer(lan: false) }
            return
        }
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
        saveNow()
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
            case .local: break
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

/// Lets a continuation be resumed exactly once from repeated callbacks.
@MainActor
private final class Once {
    private var done = false
    func fire() -> Bool {
        defer { done = true }
        return !done
    }
}

/// Thread-safe "only the first caller wins", for callbacks on any queue.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func fire() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

// MARK: - README screenshots

extension AppModel {
    /// Set by `make screenshots`: sample data instead of this Mac's own.
    nonisolated static var isShowcase: Bool { ProcessInfo.processInfo.environment["TMP_SHOWCASE"] != nil }

    #if DEBUG
    /// Fills the panel with sample files, a live link and some visitors, for
    /// the README screenshots (Tests/TmpTests/ScreenshotTests.swift).
    func showcase(home: URL, items: [URL], privateItems: [URL], recent: [URL], url: URL,
                  activity: [RequestLog], version: String) {
        displayHome = home.path(percentEncoded: false)
        tokens = Dictionary(uniqueKeysWithValues: privateItems.map { ($0.path(percentEncoded: false), Self.newToken()) })
        updates.current = version
        self.items = items
        self.recent = recent
        self.activity = activity
        requests = activity.count
        tunnel = .live(url)
    }
    #endif
}
