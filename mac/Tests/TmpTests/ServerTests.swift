import Foundation
import Testing
@testable import Tmp

/// Runs the real HTTPServer + Site on a spare port and talks to it with curl,
/// so these cover the bytes on the wire, not just the routing logic.
@Suite(.serialized)
struct ServerTests {
    let root: URL
    let outside: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "tmp-tests-\(UUID().uuidString)")
        root = base.appending(path: "root")
        outside = base.appending(path: "outside")
        let fm = FileManager.default
        for dir in ["sub", ".git", "evil.com", "music"] {
            try fm.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try "hello world".write(to: root.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appending(path: ".secret"), atomically: true, encoding: .utf8)
        try "cfg".write(to: root.appending(path: ".git/config"), atomically: true, encoding: .utf8)
        try "<b>".write(to: root.appending(path: "sub/<b>&.txt"), atomically: true, encoding: .utf8)
        try "mp3".write(to: root.appending(path: "music/song.mp3"), atomically: true, encoding: .utf8)
        try "private".write(to: outside.appending(path: "passwords.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: root.appending(path: "escape").path, withDestinationPath: outside.path)
        try fm.createSymbolicLink(atPath: root.appending(path: "link.mp3").path, withDestinationPath: "music/song.mp3")
    }

    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: String
    }

    /// Serves `site` on a random high port for the duration of `body`.
    func withServer(_ site: Site, _ body: (UInt16) throws -> Void) throws {
                let server = try HTTPServer(port: 0, handler: { site.respond($0) }, monitor: { _ in })
        let ready = DispatchSemaphore(value: 0)
        server.start { if case .ready = $0 { ready.signal() } }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        defer { server.stop() }
        let port = try #require(server.boundPort)
        try body(port)
    }

    func get(_ port: UInt16, _ path: String, _ extra: [String] = []) -> Reply {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/curl")
        p.arguments = ["-s", "-i", "--path-as-is", "--max-time", "5"] + extra + ["http://127.0.0.1:\(port)\(path)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try! p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let split = text.components(separatedBy: "\r\n\r\n")
        let headLines = split[0].components(separatedBy: "\r\n")
        let status = Int(headLines[0].split(separator: " ")[1]) ?? 0
        var headers: [String: String] = [:]
        for line in headLines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2 { headers[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
        }
        return Reply(status: status, headers: headers, body: split.dropFirst().joined(separator: "\r\n\r\n"))
    }

    @Test func listingHidesDotfilesAndEscapingLinks() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let r = get(port, "/root/")
            #expect(r.status == 200)
            #expect(r.body.contains("a.txt"))
            #expect(r.body.contains("sub/"))
            #expect(!r.body.contains(".secret"))
            #expect(!r.body.contains(".git"))
            #expect(!r.body.contains("escape"))
        }
    }

    @Test func hiddenPathsAre404AnywhereInThePath() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            #expect(get(port, "/root/.secret").status == 404)
            #expect(get(port, "/root/.git/config").status == 404)
            #expect(get(port, "/root/.git/").status == 404)
        }
    }

    @Test func cannotLeaveTheRoot() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            #expect(get(port, "/root/escape/passwords.txt").status == 403)
            let r = get(port, "/root/../../outside/passwords.txt")
            #expect(r.status == 404)
            #expect(get(port, "/root/%2e%2e/%2e%2e/outside/passwords.txt").status == 404)
            #expect(!r.body.contains("private"))
        }
    }

    @Test func servesFilesWithRanges() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let full = get(port, "/root/a.txt")
            #expect(full.status == 200)
            #expect(full.body == "hello world")
            #expect(full.headers["content-type"] == "text/plain; charset=utf-8")

            let part = get(port, "/root/a.txt", ["-H", "Range: bytes=0-4"])
            #expect(part.status == 206)
            #expect(part.body == "hello")
            #expect(part.headers["content-range"] == "bytes 0-4/11")

            let tail = get(port, "/root/a.txt", ["-H", "Range: bytes=-5"])
            #expect(tail.body == "world")

            #expect(get(port, "/root/a.txt", ["-H", "Range: bytes=50-"]).status == 416)
        }
    }

    @Test func headHasLengthButNoBody() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let r = get(port, "/root/a.txt", ["-I"])
            #expect(r.status == 200)
            #expect(r.headers["content-length"] == "11")
            #expect(r.body.isEmpty)
        }
    }

    @Test func directoryRedirectStaysOnSite() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let r = get(port, "/root/sub")
            #expect(r.status == 301)
            #expect(r.headers["location"] == "/root/sub/")
            let evil = get(port, "//root/evil.com")
            #expect(evil.status == 301)
            #expect(evil.headers["location"] == "/root/evil.com/")
        }
    }

    @Test func namesAreEscapedInListings() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let r = get(port, "/root/sub/")
            #expect(r.body.contains("&lt;b&gt;&amp;.txt"))
            #expect(!r.body.contains("<b>&"))
        }
    }

    @Test func playerPagePointsAtTheNameInTheURL() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let page = get(port, "/root/link.mp3", ["-H", "Sec-Fetch-Dest: document"])
            #expect(page.status == 200)
            #expect(page.body.contains(#"src="./link.mp3""#))
            #expect(page.headers["vary"] == "Sec-Fetch-Dest")

            let raw = get(port, "/root/link.mp3", ["-H", "Sec-Fetch-Dest: audio"])
            #expect(raw.body == "mp3")
            #expect(raw.headers["content-type"] == "audio/mpeg")
        }
    }

    @Test func oneFileIsListedAloneAtTheTop() throws {
        try withServer(Site(urls: [root.appending(path: "a.txt")], showHidden: false)) { port in
            let top = get(port, "/")
            #expect(top.status == 200)
            #expect(top.body.contains(#"href="a.txt""#))
            #expect(!top.body.contains("sub/"))
            #expect(!top.body.contains(#"href="../""#))
            #expect(get(port, "/a.txt").body == "hello world")
            #expect(get(port, "/sub/").status == 404)
            #expect(get(port, "/a.txt/x").status == 404)
        }
    }

    @Test func severalItemsShareTheTopLevel() throws {
        let other = outside.appending(path: "sub")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "elsewhere".write(to: other.appending(path: "x.txt"), atomically: true, encoding: .utf8)
        let urls = [root.appending(path: "a.txt"), root.appending(path: "sub"), other, root.appending(path: "gone.txt")]
        try withServer(Site(urls: urls, showHidden: false)) { port in
            let top = get(port, "/")
            #expect(top.body.contains(#"href="a.txt""#))
            #expect(top.body.contains(#"href="sub/""#))
            #expect(top.body.contains(#"href="sub%202/""#)) // same name, second folder
            #expect(!top.body.contains("gone.txt")) // missing files are skipped
            #expect(get(port, "/sub%202/x.txt").body == "elsewhere")
            #expect(get(port, "/sub/../a.txt").body == "hello world")
        }
    }

    @Test func emptySiteSaysSo() throws {
        try withServer(Site(urls: [], showHidden: false)) { port in
            let r = get(port, "/")
            #expect(r.status == 200)
            #expect(r.body.contains("Nothing is shared right now."))
            #expect(get(port, "/anything").status == 404)
        }
    }

    @Test func nothingIsCacheable() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            for path in ["/", "/root/", "/root/a.txt", "/root/link.mp3", "/nope"] {
                #expect(get(port, path).headers["cache-control"] == "no-store", "\(path)")
            }
        }
    }

    @Test func onlyGetAndHead() throws {
        try withServer(Site(urls: [root], showHidden: false)) { port in
            #expect(get(port, "/root/a.txt", ["-X", "POST"]).status == 405)
        }
    }

    @Test func streamsLargeFilesIntact() throws {
        var bytes = [UInt8](repeating: 0, count: 3 * 1024 * 1024 + 123)
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        let big = root.appending(path: "big.bin")
        try Data(bytes).write(to: big)
        try withServer(Site(urls: [root], showHidden: false)) { port in
            let out = root.appending(path: "big.out").path
            let curl = try Process.run(URL(filePath: "/usr/bin/curl"),
                                       arguments: ["-s", "-o", out, "http://127.0.0.1:\(port)/root/big.bin"])
            curl.waitUntilExit()
            #expect(FileManager.default.contents(atPath: out) == Data(bytes))
        }
    }

    @Test func rangeParsing() {
        #expect(byteRange(nil, size: 10) == .full)
        #expect(byteRange("bytes=2-", size: 10) == .partial(2, 9))
        #expect(byteRange("bytes=2-100", size: 10) == .partial(2, 9))
        #expect(byteRange("bytes=-3", size: 10) == .partial(7, 9))
        #expect(byteRange("bytes=0-1,4-5", size: 10) == .full)
        #expect(byteRange("bytes=10-", size: 10) == .unsatisfiable)
        #expect(byteRange("bytes=5-2", size: 10) == .full)
    }
}
