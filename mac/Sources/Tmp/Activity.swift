import Foundation

/// One request as the activity monitor shows it: who asked, for what, how it
/// went, and how far through the file they got.
struct RequestLog: Identifiable, Equatable, Codable {
    enum State: Equatable, Codable { case active, done, stopped }
    enum Route: Equatable, Codable {
        case cloudflare(colo: String?) // via the tunnel; colo is Cloudflare's data centre code
        case localNetwork
        case thisMac
    }

    let id: UUID
    let date: Date
    let method: String
    let path: String // decoded, without the query
    let query: String?
    let status: Int
    let contentType: String?
    let client: String // the visitor's IP
    let country: String? // two-letter code, from Cloudflare
    let route: Route
    let agent: UserAgent
    let rawUserAgent: String?
    let referer: String?
    let range: String?
    let fetchDest: String? // what the browser fetched it as: document, audio, image…
    let cfRay: String?
    let headers: [String: String]
    let bodyLength: UInt64
    let rangeStart: UInt64
    let fileSize: UInt64?

    /// Why this looks like a bot pretending to be a browser; empty if it doesn't.
    let botReasons: [String]

    var sent: UInt64 = 0
    var state: State = .active
    var endDate: Date?

    init(_ start: RequestStart) {
        let r = start.request
        id = start.id
        date = start.date
        method = r.method
        let target = r.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        path = String(target[0]).removingPercentEncoding ?? String(target[0])
        query = target.count > 1 ? String(target[1]) : nil
        status = start.status
        contentType = start.contentType
        headers = r.headers
        rawUserAgent = r.header("User-Agent")
        agent = UserAgent(rawUserAgent)
        referer = r.header("Referer")
        range = r.header("Range")
        fetchDest = r.header("Sec-Fetch-Dest")
        bodyLength = start.bodyLength
        rangeStart = start.rangeStart
        fileSize = start.fileSize

        // Through the tunnel the TCP peer is cloudflared on this Mac; the
        // visitor is in Cloudflare's headers.
        if let ip = r.header("CF-Connecting-IP") {
            client = ip
            let c = r.header("CF-IPCountry")?.uppercased()
            country = (c == nil || c == "XX" || c == "T1") ? nil : c // unknown / Tor
            cfRay = r.header("CF-Ray")
            route = .cloudflare(colo: cfRay?.split(separator: "-").last.map(String.init))
        } else {
            client = start.remoteHost ?? "unknown"
            country = nil
            cfRay = nil
            let loopback = client == "127.0.0.1" || client == "::1"
            route = loopback ? .thisMac : .localNetwork
        }
        botReasons = BotCheck.reasons(path: path, status: status, agent: agent,
                                      rawUserAgent: rawUserAgent, headers: r.headers)
    }

    /// A declared bot, e.g. a messenger fetching a link preview.
    var isKnownBot: Bool { agent.device == .preview }
    /// Claims to be something else but behaves like a script.
    var isLikelyBot: Bool { !isKnownBot && !botReasons.isEmpty }

    /// The shared item this is for (the first path segment), if any.
    var item: String? {
        path.split(separator: "/").first.map(String.init)
    }

    /// The last path segment, or "/" for the top listing.
    var name: String {
        path.split(separator: "/").last.map(String.init) ?? "/"
    }

    var duration: TimeInterval { (endDate ?? Date()).timeIntervalSince(date) }

    /// Bytes per second over the request so far.
    var speed: Double? {
        let d = duration
        guard sent > 0, d > 0.05 else { return nil }
        return Double(sent) / d
    }

    /// How far through the file they've got (0…1): where this response
    /// started in the file plus what's been sent. Nil for pages and listings.
    var reach: Double? {
        guard let size = fileSize, size > 0 else { return nil }
        return min(1, Double(rangeStart + sent) / Double(size))
    }

    /// How this request was opened, in plain words.
    var openedAs: String? {
        switch fetchDest {
        case "document": status == 200 && contentType?.hasPrefix("text/html") == true ? "Page" : "Opened directly"
        case "audio": "Audio player"
        case "video": "Video player"
        case "image": "Image on a page"
        case "iframe": "Embedded frame"
        case "empty": "Script / download"
        case let d?: d.capitalized
        case nil: nil
        }
    }
}

/// Browser, OS and device from a User-Agent, by simple matching. Good enough
/// to tell "Safari on iPhone" from "curl" or a WhatsApp link preview.
struct UserAgent: Equatable, Codable {
    enum Device: Equatable, Codable { case phone, tablet, computer, preview, tool, unknown }

    let browser: String
    let os: String?
    let device: Device

    var summary: String {
        guard let os else { return browser }
        return "\(browser) on \(os)"
    }

    init(_ raw: String?) {
        let ua = (raw ?? "").lowercased()
        guard !ua.isEmpty else {
            self.init(browser: "Unknown client", os: nil, device: .unknown)
            return
        }

        // Link previews: messengers fetch a link to draw its card.
        let previews: [(String, String)] = [
            ("whatsapp", "WhatsApp preview"), ("telegrambot", "Telegram preview"),
            ("slackbot", "Slack preview"), ("discordbot", "Discord preview"),
            ("facebookexternalhit", "Link preview"), // also iMessage
            ("twitterbot", "X preview"), ("linkedinbot", "LinkedIn preview"),
            ("skypeuripreview", "Skype preview"), ("googlebot", "Googlebot"),
            ("bingbot", "Bingbot"),
        ]
        if let hit = previews.first(where: { ua.contains($0.0) }) {
            self.init(browser: hit.1, os: nil, device: .preview)
            return
        }
        if ua.contains("bot") || ua.contains("crawler") || ua.contains("spider") {
            self.init(browser: "Bot", os: nil, device: .preview)
            return
        }

        let tools: [(String, String)] = [
            ("curl/", "curl"), ("wget/", "Wget"), ("python-requests", "Python"),
            ("python-urllib", "Python"), ("go-http-client", "Go"), ("node-fetch", "Node"),
            ("okhttp", "OkHttp"), ("postmanruntime", "Postman"), ("httpie", "HTTPie"),
        ]
        if let hit = tools.first(where: { ua.contains($0.0) }) {
            self.init(browser: hit.1, os: nil, device: .tool)
            return
        }

        var os: String?
        var device = Device.unknown
        if ua.contains("iphone") {
            os = "iPhone"; device = .phone
        } else if ua.contains("ipad") {
            os = "iPad"; device = .tablet
        } else if ua.contains("android") {
            os = "Android"; device = ua.contains("mobile") ? .phone : .tablet
        } else if ua.contains("mac os x") || ua.contains("macintosh") {
            os = "Mac"; device = .computer
        } else if ua.contains("windows") {
            os = "Windows"; device = .computer
        } else if ua.contains("cros") {
            os = "ChromeOS"; device = .computer
        } else if ua.contains("linux") {
            os = "Linux"; device = .computer
        }

        // Order matters: most Chromium browsers also say "chrome" and "safari".
        let browser: String
        if ua.contains("edg/") || ua.contains("edga/") || ua.contains("edgios/") { browser = "Edge" }
        else if ua.contains("opr/") || ua.contains("opera") { browser = "Opera" }
        else if ua.contains("samsungbrowser") { browser = "Samsung Internet" }
        else if ua.contains("firefox") || ua.contains("fxios") { browser = "Firefox" }
        else if ua.contains("crios") || ua.contains("chrome/") { browser = "Chrome" }
        else if ua.contains("safari") { browser = "Safari" }
        else if ua.contains("applecoremedia") || ua.contains("appletv") { browser = "Apple media player" }
        else { browser = "Browser" }

        self.init(browser: browser, os: os, device: device)
    }

    private init(browser: String, os: String?, device: Device) {
        self.browser = browser
        self.os = os
        self.device = device
    }
}

/// 🇹🇷 from "TR".
func flag(_ country: String) -> String {
    country.unicodeScalars.compactMap { Unicode.Scalar(127_397 + $0.value) }.map(String.init).joined()
}

/// Country name from a code, in the user's language.
func countryName(_ code: String) -> String {
    Locale.current.localizedString(forRegionCode: code) ?? code
}

/// Spots scripts dressed up as browsers. Heuristics, so "likely", not certain.
enum BotCheck {
    /// Browsers that have sent Sec-Fetch-* headers on every request for years
    /// (Chrome/Edge/Opera since 2019, Firefox since 2021, Safari since 2023).
    private static let fetchMetadataBrowsers: Set<String> = ["Chrome", "Edge", "Opera", "Firefox", "Safari", "Samsung Internet"]

    /// Paths scanners try on every host they find.
    private static let probePrefixes = [
        "/.env", "/.git", "/.aws", "/.ssh", "/.ds_store", "/wp-", "/wordpress", "/xmlrpc.php",
        "/phpmyadmin", "/pma", "/admin", "/administrator", "/boaform", "/cgi-bin", "/vendor/",
        "/actuator", "/server-status", "/config.", "/backup", "/.well-known/security.txt",
        "/owa", "/autodiscover", "/remote/login", "/hnap1", "/geoserver", "/solr",
    ]

    static func reasons(path: String, status: Int, agent: UserAgent,
                        rawUserAgent: String?, headers: [String: String]) -> [String] {
        var reasons: [String] = []
        let lower = path.lowercased()

        if status == 404, probePrefixes.contains(where: { lower.hasPrefix($0) }) || lower.hasSuffix(".php") {
            reasons.append("Probing for \(path), a path scanners try everywhere")
        }

        let claimsBrowser = [.phone, .tablet, .computer].contains(agent.device)
            && fetchMetadataBrowsers.contains(agent.browser)
        guard claimsBrowser else { return reasons }

        if headers["sec-fetch-mode"] == nil, headers["sec-fetch-dest"] == nil {
            reasons.append("Says it’s \(agent.browser) but sent no Sec-Fetch headers, which real \(agent.browser) always sends")
        }
        if let version = majorVersion(of: agent.browser, in: rawUserAgent ?? ""), version < oldest(agent.browser) {
            reasons.append("Claims \(agent.browser) \(version), years out of date; a common hard-coded scanner User-Agent")
        }
        if headers["accept-language"] == nil {
            reasons.append("No Accept-Language header, which browsers always send")
        }
        return reasons
    }

    /// Versions older than these are from before early 2023. Browsers update
    /// themselves, so real visitors are almost never this far behind.
    private static func oldest(_ browser: String) -> Int {
        switch browser {
        case "Chrome", "Edge", "Opera": 110
        case "Firefox": 110
        default: 0
        }
    }

    private static func majorVersion(of browser: String, in ua: String) -> Int? {
        let token: String
        switch browser {
        case "Chrome": token = #"(?:chrome|crios)/(\d+)"#
        case "Edge": token = #"edg(?:a|ios)?/(\d+)"#
        case "Firefox": token = #"(?:firefox|fxios)/(\d+)"#
        case "Opera": token = #"opr/(\d+)"#
        default: return nil
        }
        guard let regex = try? NSRegularExpression(pattern: token, options: .caseInsensitive),
              let m = regex.firstMatch(in: ua, range: NSRange(ua.startIndex..., in: ua)),
              let r = Range(m.range(at: 1), in: ua)
        else { return nil }
        return Int(ua[r])
    }
}

/// The activity log on disk, so it survives quitting tmp:
/// ~/Library/Application Support/dev.mthan.tmp/activity.json
enum ActivityStore {
    static let url = URL.applicationSupportDirectory
        .appending(path: "dev.mthan.tmp", directoryHint: .isDirectory)
        .appending(path: "activity.json")

    static func load() -> [RequestLog] {
        guard let data = try? Data(contentsOf: url),
              var logs = try? JSONDecoder().decode([RequestLog].self, from: data)
        else { return [] }
        // Anything still running when tmp quit was cut off.
        for i in logs.indices where logs[i].state == .active {
            logs[i].state = .stopped
            logs[i].endDate = logs[i].endDate ?? logs[i].date
        }
        return logs
    }

    static func save(_ logs: [RequestLog]) throws {
        let data = try JSONEncoder().encode(logs)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
    }
}
