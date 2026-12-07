import Foundation
import Testing
@testable import Tmp

private func startServer(_ handler: @escaping HTTPServer.Handler,
                         monitor: @escaping @Sendable (ServerEvent) -> Void = { _ in }) throws -> (HTTPServer, UInt16) {
    let server = try HTTPServer(port: 0, handler: handler, monitor: monitor)
    let ready = DispatchSemaphore(value: 0)
    server.start { if case .ready = $0 { ready.signal() } }
    #expect(ready.wait(timeout: .now() + 5) == .success)
    return (server, try #require(server.boundPort))
}

private func curl(_ args: [String]) -> (status: Int, body: String) {
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/curl")
    p.arguments = ["-s", "--max-time", "5", "-w", "\n%{http_code}"] + args
    let pipe = Pipe()
    p.standardOutput = pipe
    try! p.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    let lines = out.components(separatedBy: "\n")
    return (Int(lines.last ?? "") ?? 0, lines.dropLast().joined(separator: "\n"))
}

@Suite(.serialized)
struct ProxyTests {
    @Test func forwardsRequestsAndRewritesHost() throws {
        // The "app": echoes what it was asked.
        let (app, appPort) = try startServer { req in
            .text(200, "\(req.method) \(req.target) host=\(req.header("Host") ?? "") fwd=\(req.header("X-Forwarded-Host") ?? "")")
        }
        defer { app.stop() }
        let (proxy, port) = try startServer { _ in HTTPResponse(status: 0, body: .proxy(port: appPort)) }
        defer { proxy.stop() }

        let r = curl(["-H", "Host: tmp.example.dev", "http://127.0.0.1:\(port)/hello?x=1"])
        #expect(r.status == 200)
        #expect(r.body.trimmingCharacters(in: .newlines) == "GET /hello?x=1 host=localhost:\(appPort) fwd=tmp.example.dev")
    }

    @Test func passesRequestBodiesThrough() throws {
        // A tiny Python app that echoes POST bodies back.
        let script = """
        import http.server, sys
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers['Content-Length']))
                self.send_response(201); self.send_header('Content-Length', str(len(body))); self.end_headers()
                self.wfile.write(body)
            def log_message(self, *a): pass
        s = http.server.HTTPServer(('127.0.0.1', 0), H)
        print(s.server_port, flush=True)
        s.serve_forever()
        """
        let py = Process()
        py.executableURL = URL(filePath: "/usr/bin/python3")
        py.arguments = ["-I", "-c", script]
        let pipe = Pipe()
        py.standardOutput = pipe
        try py.run()
        defer { py.terminate() }
        let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        let appPort = try #require(UInt16(line.trimmingCharacters(in: .whitespacesAndNewlines)))

        let (proxy, port) = try startServer { _ in HTTPResponse(status: 0, body: .proxy(port: appPort)) }
        defer { proxy.stop() }
        let payload = String(repeating: "tmp-", count: 50_000) // 200 KB, more than one read
        let r = curl(["-X", "POST", "--data-binary", payload, "http://127.0.0.1:\(port)/echo"])
        #expect(r.status == 201)
        #expect(r.body == payload)
    }

    @Test func badGatewayWhenNothingIsRunning() throws {
        // Grab a free port, then close it again.
        let (gone, deadPort) = try startServer { _ in .text(200, "") }
        gone.stop()
        usleep(200_000)
        let (proxy, port) = try startServer { _ in HTTPResponse(status: 0, body: .proxy(port: deadPort)) }
        defer { proxy.stop() }
        let r = curl(["http://127.0.0.1:\(port)/"])
        #expect(r.status == 502)
        #expect(r.body.contains("localhost:\(deadPort)"))
    }

    @Test func activitySeesTheAppsAnswer() throws {
        final class Box: @unchecked Sendable {
            let lock = NSLock(); var events: [ServerEvent] = []
        }
        let box = Box()
        let (app, appPort) = try startServer { _ in .text(404, "nope") }
        defer { app.stop() }
        let (proxy, port) = try startServer({ _ in HTTPResponse(status: 0, body: .proxy(port: appPort)) },
                                            monitor: { e in box.lock.withLock { box.events.append(e) } })
        defer { proxy.stop() }
        _ = curl(["http://127.0.0.1:\(port)/missing"])
        usleep(300_000)
        let events = box.lock.withLock { box.events }
        guard case .started(let start)? = events.first else { Issue.record("no start"); return }
        #expect(start.status == 404)
        #expect(start.request.target == "/missing")
        #expect(events.contains { if case .finished(_, _, true) = $0 { true } else { false } })
    }

    @Test func forwardHeadKeepsUpgradeForWebSockets() {
        let head = Data("GET /ws HTTP/1.1\r\nHost: tmp.dev\r\nConnection: Upgrade\r\nUpgrade: websocket".utf8)
        let req = HTTPRequest(method: "GET", target: "/ws", headers: ["host": "tmp.dev", "upgrade": "websocket", "connection": "Upgrade"])
        let out = String(decoding: Session_forwardHead(head, req), as: UTF8.self)
        #expect(out.contains("Connection: Upgrade"))
        #expect(!out.contains("Connection: close"))
        #expect(out.contains("Host: localhost:3000"))
    }
}

/// Session is private to the server file; its head rewriting is exposed for tests.
private func Session_forwardHead(_ head: Data, _ req: HTTPRequest) -> Data {
    proxyForwardHead(head, request: req, port: 3000)
}

@Suite struct IndexTests {
    let base: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "tmp-index-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: base.appending(path: "site/css"), withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appending(path: "site/docs"), withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appending(path: "site/raw"), withIntermediateDirectories: true)
        try "<h1>home</h1>".write(to: base.appending(path: "site/index.html"), atomically: true, encoding: .utf8)
        try "<h1>docs</h1>".write(to: base.appending(path: "site/docs/index.html"), atomically: true, encoding: .utf8)
        try "body{}".write(to: base.appending(path: "site/css/a.css"), atomically: true, encoding: .utf8)
        try "x".write(to: base.appending(path: "site/raw/file.txt"), atomically: true, encoding: .utf8)
        try "y".write(to: base.appending(path: "other.txt"), atomically: true, encoding: .utf8)
    }

    func get(_ site: Site, _ path: String) -> HTTPResponse {
        site.respond(HTTPRequest(method: "GET", target: path, headers: [:]))
    }

    func body(_ r: HTTPResponse) -> String {
        switch r.body {
        case .data(let d): String(decoding: d, as: UTF8.self)
        case .file(let path, _, _): (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        case .proxy: ""
        }
    }

    @Test func oneFolderBecomesTheSite() {
        let site = Site(urls: [base.appending(path: "site")], showHidden: false, useIndex: true)
        #expect(body(get(site, "/")) == "<h1>home</h1>")
        #expect(body(get(site, "/css/a.css")) == "body{}") // absolute links work
        #expect(body(get(site, "/docs/")) == "<h1>docs</h1>")
        #expect(get(site, "/docs").status == 301)
        #expect(body(get(site, "/raw/")).contains("file.txt")) // no index: a listing
        #expect(!body(get(site, "/raw/")).isEmpty)
        #expect(get(site, "/../other.txt").status == 404)
    }

    @Test func offMeansListingsAsBefore() {
        let site = Site(urls: [base.appending(path: "site")], showHidden: false, useIndex: false)
        #expect(body(get(site, "/")).contains(#"href="site/""#))
        #expect(body(get(site, "/site/")).contains("index.html"))
    }

    @Test func severalItemsKeepTheTopListing() {
        let site = Site(urls: [base.appending(path: "site"), base.appending(path: "other.txt")], showHidden: false, useIndex: true)
        #expect(body(get(site, "/")).contains("other.txt"))
        #expect(body(get(site, "/site/")) == "<h1>home</h1>")
    }
}
