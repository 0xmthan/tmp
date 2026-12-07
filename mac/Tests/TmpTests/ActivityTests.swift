import Foundation
import Testing
@testable import Tmp

@Suite(.serialized)
struct ActivityTests {
    /// Collects server events from the server's queue.
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ServerEvent] = []
        func add(_ e: ServerEvent) { lock.withLock { list.append(e) } }
        var all: [ServerEvent] { lock.withLock { list } }

        func finished(within seconds: Double) -> (sent: UInt64, completed: Bool)? {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                for e in all { if case .finished(_, let sent, let ok) = e { return (sent, ok) } }
                usleep(20_000)
            }
            return nil
        }
    }

    let dir: URL
    let size = 24 * 1024 * 1024

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "tmp-activity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(count: size).write(to: dir.appending(path: "big.bin"))
    }

    func serve(_ body: (UInt16, Events) throws -> Void) throws {
        let events = Events()
        let site = Site(urls: [dir.appending(path: "big.bin")], showHidden: false)
                let server = try HTTPServer(port: 0, handler: { site.respond($0) }, monitor: { events.add($0) })
        let ready = DispatchSemaphore(value: 0)
        server.start { if case .ready = $0 { ready.signal() } }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        defer { server.stop() }
        let port = try #require(server.boundPort)
        try body(port, events)
    }

    func curl(_ args: [String]) throws {
        let p = try Process.run(URL(filePath: "/usr/bin/curl"), arguments: ["-s", "-o", "/dev/null"] + args)
        p.waitUntilExit()
    }

    @Test func fullDownloadIsReportedComplete() throws {
        try serve { port, events in
            try curl(["-A", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) Version/18.0 Mobile Safari/604.1",
                      "http://127.0.0.1:\(port)/big.bin"])
            let done = try #require(events.finished(within: 5))
            #expect(done.completed)
            #expect(done.sent == UInt64(size))

            guard case .started(let start)? = events.all.first else { Issue.record("no start"); return }
            let log = RequestLog(start)
            #expect(log.status == 200)
            #expect(log.fileSize == UInt64(size))
            #expect(log.route == .thisMac)
            #expect(log.agent.summary == "Safari on iPhone")
            #expect(log.agent.device == .phone)
        }
    }

    @Test func abandonedDownloadIsReportedStopped() throws {
        try serve { port, events in
            // Slow client that gives up after a second.
            try curl(["--limit-rate", "1M", "--max-time", "1", "http://127.0.0.1:\(port)/big.bin"])
            let done = try #require(events.finished(within: 5))
            #expect(!done.completed)
            #expect(done.sent < UInt64(size))
        }
    }

    @Test func rangeRequestsKnowWhereTheyAreInTheFile() throws {
        try serve { port, events in
            try curl(["-H", "Range: bytes=12582912-", "http://127.0.0.1:\(port)/big.bin"])
            _ = try #require(events.finished(within: 5))
            guard case .started(let start)? = events.all.first else { Issue.record("no start"); return }
            var log = RequestLog(start)
            #expect(log.status == 206)
            #expect(log.rangeStart == 12_582_912)
            #expect(log.fileSize == UInt64(size))
            log.sent = log.bodyLength
            #expect(log.reach == 1)
        }
    }

    @Test func cloudflareHeadersIdentifyTheVisitor() throws {
        try serve { port, events in
            try curl(["-H", "CF-Connecting-IP: 203.0.113.7", "-H", "CF-IPCountry: TR",
                      "-H", "CF-Ray: 8f1a2b3c4d5e6f70-IST",
                      "-A", "WhatsApp/2.23.20.0", "http://127.0.0.1:\(port)/"])
            _ = try #require(events.finished(within: 5))
            guard case .started(let start)? = events.all.first else { Issue.record("no start"); return }
            let log = RequestLog(start)
            #expect(log.client == "203.0.113.7")
            #expect(log.country == "TR")
            #expect(log.route == .cloudflare(colo: "IST"))
            #expect(log.agent.device == .preview)
            #expect(log.reach == nil) // the listing page isn't a file
        }
    }

    @Test(arguments: [
        ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", "Safari on Mac"),
        ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36 Edg/131.0", "Edge on Windows"),
        ("Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36", "Chrome on Android"),
        ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0", "Firefox on Mac"),
        ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0 Mobile/15E148 Safari/604.1", "Chrome on iPhone"),
        ("curl/8.7.1", "curl"),
        ("facebookexternalhit/1.1 Facebot Twitterbot/1.0", "Link preview"),
    ])
    func userAgents(raw: String, expected: String) {
        #expect(UserAgent(raw).summary == expected)
    }

    @Test func flags() {
        #expect(flag("TR") == "🇹🇷")
    }
}

@Suite struct BotCheckTests {
    func log(_ path: String = "/", status: Int = 200, ua: String, headers extra: [String: String] = [:]) -> RequestLog {
        var headers = extra
        headers["user-agent"] = ua
        let req = HTTPRequest(method: "GET", target: path, headers: headers)
        return RequestLog(RequestStart(id: UUID(), date: Date(), request: req, remoteHost: "127.0.0.1",
                                       status: status, contentType: nil, bodyLength: 0, rangeStart: 0, fileSize: nil))
    }

    let realChrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    let browserHeaders = ["sec-fetch-mode": "navigate", "sec-fetch-dest": "document", "accept-language": "en-US,en;q=0.9"]

    @Test func theScannerFromTheLogs() {
        // The request that started this: Chrome 96, no Sec-Fetch, no Accept-Language.
        let l = log(ua: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/96.0.4664.110 Safari/537.36")
        #expect(l.isLikelyBot)
        #expect(l.botReasons.count == 3)
    }

    @Test func aRealBrowserIsNotFlagged() {
        #expect(!log(ua: realChrome, headers: browserHeaders).isLikelyBot)
    }

    @Test func probingIsFlaggedWhateverItClaims() {
        let l = log("/.env", status: 404, ua: realChrome, headers: browserHeaders)
        #expect(l.isLikelyBot)
        #expect(l.botReasons.first?.contains("/.env") == true)
        #expect(log("/wp-login.php", status: 404, ua: "curl/8.0").isLikelyBot)
    }

    @Test func declaredBotsAndToolsAreNotSuspects() {
        let preview = log(ua: "WhatsApp/2.23.20.0")
        #expect(preview.isKnownBot)
        #expect(!preview.isLikelyBot)
        #expect(!log(ua: "curl/8.7.1").isLikelyBot) // honest about being curl
    }
}

@Test func activityLogRoundTripsThroughJSON() throws {
    let req = HTTPRequest(method: "GET", target: "/song.mp3",
                          headers: ["user-agent": "curl/8.7.1", "cf-connecting-ip": "203.0.113.7", "cf-ray": "abc-IST"])
    var log = RequestLog(RequestStart(id: UUID(), date: Date(), request: req, remoteHost: "127.0.0.1",
                                      status: 206, contentType: "audio/mpeg", bodyLength: 100, rangeStart: 50, fileSize: 150))
    log.sent = 40
    let back = try JSONDecoder().decode([RequestLog].self, from: JSONEncoder().encode([log]))
    #expect(back == [log])
    #expect(back[0].route == .cloudflare(colo: "IST"))
}
