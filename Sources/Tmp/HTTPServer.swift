import Foundation
import Network

/// A deliberately small HTTP/1.1 server on Network.framework: one request per
/// connection (Connection: close), files streamed from disk, or the whole
/// connection piped through to an app on a local port. That is all cloudflared
/// needs from its origin, and it keeps the app free of third-party dependencies.

struct HTTPRequest: Sendable {
    let method: String
    let target: String // raw request target, e.g. "/a%20b/?x=1"
    let headers: [String: String] // keys lowercased

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

enum HTTPBody: Sendable {
    case data(Data)
    case file(path: String, offset: UInt64, length: UInt64)
    /// Hand the request to the app on localhost:port and pipe its answer back.
    case proxy(port: UInt16)
}

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body: HTTPBody = .data(Data())

    static func text(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(status: status,
                     headers: [("Content-Type", "text/plain; charset=utf-8")],
                     body: .data(Data((message + "\n").utf8)))
    }

    static func html(_ html: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status,
                     headers: [("Content-Type", "text/html; charset=utf-8")],
                     body: .data(Data(html.utf8)))
    }
}

/// What the server reports about each request, for the activity monitor.
enum ServerEvent: Sendable {
    /// The response has been chosen and is about to be sent.
    case started(RequestStart)
    /// Body bytes handed to the network so far (reported a few times a second).
    case progress(UUID, sent: UInt64)
    /// Done: `completed` is false if the client went away or it failed midway.
    case finished(UUID, sent: UInt64, completed: Bool)
}

struct RequestStart: Sendable {
    let id: UUID
    let date: Date
    let request: HTTPRequest
    /// The peer's address: 127.0.0.1 for the tunnel, the device's IP on the LAN.
    let remoteHost: String?
    let status: Int
    let contentType: String?
    /// Body bytes this response will send (0 for HEAD).
    let bodyLength: UInt64
    /// Where in the file the body starts (non-zero for range requests).
    let rangeStart: UInt64
    /// Size of the whole file, when the body is a file.
    let fileSize: UInt64?
}

final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPResponse

    private let queue = DispatchQueue(label: "dev.mthan.tmp.http")
    private let listener: NWListener
    private let lock = NSLock()
    private var _handler: Handler
    fileprivate let monitor: @Sendable (ServerEvent) -> Void

    /// Swapped when the exposed folder changes; the listener keeps running.
    var handler: Handler {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    /// Listens on loopback only (the tunnel is the one way in), unless `lan`
    /// is set, when other devices on the local network can connect too.
    init(port: UInt16, lan: Bool = false, handler: @escaping Handler,
         monitor: @escaping @Sendable (ServerEvent) -> Void) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // Port 0 lets the system pick a free one (tests); see `boundPort`.
        guard let nwPort = port == 0 ? .any : NWEndpoint.Port(rawValue: port) else { throw POSIXError(.EINVAL) }
        if lan {
            listener = try NWListener(using: params, on: nwPort)
        } else {
            // Bind the socket to 127.0.0.1 itself. (requiredInterfaceType =
            // .loopback still binds every interface, `*:port` in lsof.)
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
            listener = try NWListener(using: params)
        }
        _handler = handler
        self.monitor = monitor
    }

    func start(onState: @escaping @Sendable (NWListener.State) -> Void) {
        listener.stateUpdateHandler = onState
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            Session(connection: conn, server: self).start(on: queue)
        }
        listener.start(queue: queue)
    }

    /// The port actually listened on, once ready.
    var boundPort: UInt16? { listener.port?.rawValue }

    func stop() { listener.cancel() }

    /// Stops listening and returns once the port is free to bind again.
    func stopAndWait() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { state in
                if case .cancelled = state { done.resume() }
            }
            listener.cancel()
        }
    }

    fileprivate func respond(to request: HTTPRequest) -> HTTPResponse {
        handler(request)
    }
}

/// One connection: read the request head, answer, close. All state is touched
/// only on the server's serial queue.
private final class Session: @unchecked Sendable {
    private let conn: NWConnection
    private let server: HTTPServer
    private var buffer = Data()
    private var gotHead = false
    private var file: FileHandle?

    // Activity reporting
    private let id = UUID()
    private var queue: DispatchQueue?
    private var reporting = false // a .started went out, so a .finished must follow
    private var sent: UInt64 = 0
    private var lastProgress = Date.distantPast

    private static let maxHead = 64 * 1024
    private static let chunk = 256 * 1024

    init(connection: NWConnection, server: HTTPServer) {
        conn = connection
        self.server = server
    }

    func start(on queue: DispatchQueue) {
        self.queue = queue
        // The client hanging up mid-download shows up here.
        conn.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled:
                report(completed: false)
                upstream?.cancel()
            default: break
            }
        }
        conn.start(queue: queue)
        // Drop clients that never finish sending a request head.
        queue.asyncAfter(deadline: .now() + 10) { [self] in
            if !gotHead { conn.cancel() }
        }
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                gotHead = true
                handle(head: buffer[..<end.lowerBound], rest: Data(buffer[end.upperBound...]))
                return
            }
            if error != nil || isComplete || buffer.count > Self.maxHead {
                conn.cancel()
                return
            }
            receive()
        }
    }

    private func handle(head: Data, rest: Data) {
        guard let request = Self.parse(head) else {
            write(.text(400, "bad request"), headOnly: false)
            return
        }
        let response = server.respond(to: request)
        if case .proxy(let port) = response.body {
            proxy(request, head: head, rest: rest, port: port)
            return
        }
        announce(request, response, headOnly: request.method == "HEAD")
        write(response, headOnly: request.method == "HEAD")
    }

    private func announce(_ request: HTTPRequest, _ response: HTTPResponse, headOnly: Bool) {
        var bodyLength: UInt64 = 0, rangeStart: UInt64 = 0, fileSize: UInt64?
        switch response.body {
        case .data(let d):
            bodyLength = UInt64(d.count)
        case .proxy:
            break
        case .file(_, let offset, let n):
            bodyLength = n
            rangeStart = offset
            // "bytes 0-99/1234" -> 1234; a full response is the whole file.
            let range = response.headers.first { $0.0 == "Content-Range" }?.1
            fileSize = range.flatMap { $0.split(separator: "/").last }.flatMap { UInt64($0) } ?? n
        }
        let remote = remoteHost // any interface scope ("fe80::1%en0") dropped
        reporting = true
        server.monitor(.started(RequestStart(
            id: id, date: Date(), request: request, remoteHost: remote,
            status: response.status,
            contentType: response.headers.first { $0.0 == "Content-Type" }?.1,
            bodyLength: headOnly ? 0 : bodyLength,
            rangeStart: rangeStart, fileSize: fileSize)))
    }

    private func countSent(_ n: Int) {
        sent += UInt64(n)
        let now = Date()
        if reporting, now.timeIntervalSince(lastProgress) > 0.25 {
            lastProgress = now
            server.monitor(.progress(id, sent: sent))
        }
    }

    /// Sends the one .finished for a request; later calls do nothing.
    private func report(completed: Bool) {
        guard reporting else { return }
        reporting = false
        server.monitor(.finished(id, sent: sent, completed: completed))
    }

    private static func parse(_ head: Data) -> HTTPRequest? {
        let text = String(decoding: head, as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return HTTPRequest(method: String(parts[0]), target: String(parts[1]), headers: headers)
    }

    private func write(_ response: HTTPResponse, headOnly: Bool) {
        let length: UInt64
        switch response.body {
        case .data(let d): length = UInt64(d.count)
        case .file(_, _, let n): length = n
        case .proxy: return // never written this way
        }

        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        for (k, v) in response.headers { head += "\(k): \(v)\r\n" }
        // Nothing is ever cached: not by Cloudflare (which would keep serving a
        // file after it's removed, and hide requests from Activity) and not by
        // browsers.
        if !response.headers.contains(where: { $0.0.lowercased() == "cache-control" }) {
            head += "Cache-Control: no-store\r\n"
        }
        head += "Content-Length: \(length)\r\nConnection: close\r\n\r\n"

        var first = Data(head.utf8)
        if headOnly {
            send(first, then: finish)
            return
        }
        switch response.body {
        case .data(let d):
            first.append(d)
            send(first, body: d.count, then: finish)
        case .file(let path, let offset, let n):
            guard let fh = FileHandle(forReadingAtPath: path) else { conn.cancel(); return }
            do { try fh.seek(toOffset: offset) } catch { conn.cancel(); return }
            file = fh
            send(first) { [self] in stream(remaining: n) }
        case .proxy:
            break
        }
    }

    private func stream(remaining: UInt64) {
        guard remaining > 0, let fh = file else { closeFile(); finish(); return }
        let n = Int(min(remaining, UInt64(Self.chunk)))
        guard let data = try? fh.read(upToCount: n), !data.isEmpty else {
            closeFile() // file shrank under us; the client sees a short body
            conn.cancel()
            return
        }
        send(data, body: data.count) { [self] in stream(remaining: remaining - UInt64(data.count)) }
    }

    /// `body` is how many of these bytes are response body, for progress.
    private func send(_ data: Data, body: Int = 0, then next: @escaping @Sendable () -> Void) {
        conn.send(content: data, completion: .contentProcessed { [self] error in
            if error != nil { closeFile(); conn.cancel(); return }
            countSent(body)
            next()
        })
    }

    private func finish() {
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { [self] _ in
                      report(completed: true)
                      conn.cancel()
                  })
    }

    // MARK: Proxy

    private var upstream: NWConnection?
    private var upstreamReady = false
    private var proxied: HTTPRequest?
    private var proxiedPort: UInt16 = 0
    private var responseHead = Data() // the app's response head, until it's complete
    private var responseHeadDone = false

    /// Pipes this connection through to localhost:port. Only the request head
    /// is touched (Host rewritten, Connection: close); everything after it,
    /// both ways, is passed along as raw bytes, so request bodies, streaming
    /// responses and WebSocket upgrades all work.
    private func proxy(_ request: HTTPRequest, head: Data, rest: Data, port: UInt16) {
        guard let queue, let nwPort = NWEndpoint.Port(rawValue: port) else { conn.cancel(); return }
        proxied = request
        proxiedPort = port
        // "localhost" so it works whether the app listens on 127.0.0.1 or ::1.
        let up = NWConnection(host: "localhost", port: nwPort, using: .tcp)
        upstream = up
        up.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                guard !upstreamReady else { return }
                upstreamReady = true
                up.send(content: proxyForwardHead(head, request: request, port: port) + rest,
                        completion: .contentProcessed { _ in })
                pumpToUpstream()
                pumpToClient()
            case .waiting, .failed:
                // Connection refused shows up as .waiting: nothing listens there.
                guard !upstreamReady else { up.cancel(); conn.cancel(); return }
                upstreamReady = true // answer only once
                up.cancel()
                badGateway(request, port: port)
            default:
                break
            }
        }
        up.start(queue: queue)
    }


    private func pumpToUpstream() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, done, error in
            if let data, !data.isEmpty { upstream?.send(content: data, completion: .contentProcessed { _ in }) }
            if done || error != nil { return }
            pumpToUpstream()
        }
    }

    private func pumpToClient() {
        upstream?.receive(minimumIncompleteLength: 1, maximumLength: Self.chunk) { [self] data, _, done, error in
            let ended = done || error != nil
            guard let data, !data.isEmpty else {
                if ended { endProxy() } else { pumpToClient() }
                return
            }
            track(data)
            conn.send(content: data, completion: .contentProcessed { [self] sendError in
                if sendError != nil { upstream?.cancel(); conn.cancel(); return }
                if ended { endProxy() } else { pumpToClient() }
            })
        }
    }

    /// Reads the app's status line and headers for Activity, then counts body bytes.
    private func track(_ data: Data) {
        guard !responseHeadDone else { countSent(data.count); return }
        responseHead.append(data)
        guard let end = responseHead.range(of: Data("\r\n\r\n".utf8)), let request = proxied else { return }
        responseHeadDone = true
        let text = String(decoding: responseHead[..<end.lowerBound], as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        let status = Int(lines.removeFirst().split(separator: " ").dropFirst().first ?? "") ?? 0
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        reporting = true
        server.monitor(.started(RequestStart(
            id: id, date: Date(), request: request, remoteHost: remoteHost,
            status: status, contentType: headers["content-type"],
            bodyLength: headers["content-length"].flatMap { UInt64($0) } ?? 0,
            rangeStart: 0, fileSize: nil)))
        countSent(responseHead.count - end.upperBound)
        responseHead = Data()
    }

    private func endProxy() {
        upstream?.cancel()
        if !responseHeadDone, let request = proxied {
            badGateway(request, port: proxiedPort) // the app hung up without answering
            return
        }
        finish()
    }

    private func badGateway(_ request: HTTPRequest, port: UInt16) {
        let response = HTTPResponse.html(Site.page(
            title: "Nothing on port \(port)",
            body: "<h1>Nothing answered on localhost:\(port)</h1><p class=\"empty\">Start something on that port, then reload.</p>"),
            status: 502)
        announce(request, response, headOnly: request.method == "HEAD")
        write(response, headOnly: request.method == "HEAD")
    }

    private var remoteHost: String? {
        guard case .hostPort(let host, _) = conn.endpoint else { return nil }
        return "\(host)".split(separator: "%").first.map(String.init)
    }

    private func closeFile() {
        try? file?.close()
        file = nil
    }

    private static func reason(_ status: Int) -> String { reasonPhrase(status) }
}

/// The standard name for a status code ("OK", "Not Found"…).
func reasonPhrase(_ status: Int) -> String {
    switch status {
    case 200: "OK"
    case 206: "Partial Content"
    case 301: "Moved Permanently"
    case 304: "Not Modified"
    case 400: "Bad Request"
    case 403: "Forbidden"
    case 404: "Not Found"
    case 405: "Method Not Allowed"
    case 416: "Range Not Satisfiable"
    case 500: "Internal Server Error"
    case 101: "Switching Protocols"
    case 201: "Created"
    case 204: "No Content"
    case 302: "Found"
    case 307: "Temporary Redirect"
    case 308: "Permanent Redirect"
    case 401: "Unauthorized"
    case 502: "Bad Gateway"
    case 503: "Service Unavailable"
    default: "Status"
    }
}

/// The request head as sent to the app: Host rewritten to localhost, hop-by-hop
/// headers dropped, Connection: close (except for WebSocket upgrades).
func proxyForwardHead(_ head: Data, request: HTTPRequest, port: UInt16) -> Data {
    var lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
    let requestLine = lines.removeFirst()
    let upgrade = request.header("Upgrade") != nil // WebSocket: keep Connection: Upgrade
    var out = [requestLine, "Host: localhost:\(port)"]
    for line in lines {
        let key = line.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces).lowercased()
        if key == "host" { continue }
        if !upgrade, ["connection", "keep-alive", "proxy-connection"].contains(key) { continue }
        out.append(line)
    }
    // Dev servers (Vite and friends) reject unknown Host headers, so the app
    // sees localhost; the public host is still available here.
    if let host = request.header("Host") { out.append("X-Forwarded-Host: \(host)") }
    if !upgrade { out.append("Connection: close") }
    return Data((out.joined(separator: "\r\n") + "\r\n\r\n").utf8)
}
