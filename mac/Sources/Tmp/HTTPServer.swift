import Foundation
import Network

/// A deliberately small HTTP/1.1 server on Network.framework: one request per
/// connection (Connection: close), GET/HEAD only, files streamed from disk.
/// That is all cloudflared needs from its origin, and it keeps the app free of
/// third-party dependencies.

struct HTTPRequest: Sendable {
    let method: String
    let target: String // raw request target, e.g. "/a%20b/?x=1"
    let headers: [String: String] // keys lowercased

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

enum HTTPBody: Sendable {
    case data(Data)
    case file(path: String, offset: UInt64, length: UInt64)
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

final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPResponse

    private let queue = DispatchQueue(label: "dev.mthan.tmp.http")
    private let listener: NWListener
    private let lock = NSLock()
    private var _handler: Handler
    private let onRequest: @Sendable (HTTPRequest, Int) -> Void

    /// Swapped when the exposed folder changes; the listener keeps running.
    var handler: Handler {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    /// Listens on loopback only (the tunnel is the one way in), unless `lan`
    /// is set, when other devices on the local network can connect too.
    init(port: UInt16, lan: Bool = false, handler: @escaping Handler,
         onRequest: @escaping @Sendable (HTTPRequest, Int) -> Void) throws {
        let params = NWParameters.tcp
        if !lan { params.requiredInterfaceType = .loopback }
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw POSIXError(.EINVAL) }
        listener = try NWListener(using: params, on: nwPort)
        _handler = handler
        self.onRequest = onRequest
    }

    func start(onState: @escaping @Sendable (NWListener.State) -> Void) {
        listener.stateUpdateHandler = onState
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            Session(connection: conn, server: self).start(on: queue)
        }
        listener.start(queue: queue)
    }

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
        let response = handler(request)
        onRequest(request, response.status)
        return response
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

    private static let maxHead = 64 * 1024
    private static let chunk = 256 * 1024

    init(connection: NWConnection, server: HTTPServer) {
        conn = connection
        self.server = server
    }

    func start(on queue: DispatchQueue) {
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
                handle(head: buffer[..<end.lowerBound])
                return
            }
            if error != nil || isComplete || buffer.count > Self.maxHead {
                conn.cancel()
                return
            }
            receive()
        }
    }

    private func handle(head: Data) {
        guard let request = Self.parse(head) else {
            write(.text(400, "bad request"), headOnly: false)
            return
        }
        let response = server.respond(to: request)
        write(response, headOnly: request.method == "HEAD")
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
        }

        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        for (k, v) in response.headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(length)\r\nConnection: close\r\n\r\n"

        var first = Data(head.utf8)
        if headOnly {
            send(first, then: finish)
            return
        }
        switch response.body {
        case .data(let d):
            first.append(d)
            send(first, then: finish)
        case .file(let path, let offset, let n):
            guard let fh = FileHandle(forReadingAtPath: path) else { conn.cancel(); return }
            do { try fh.seek(toOffset: offset) } catch { conn.cancel(); return }
            file = fh
            send(first) { [self] in stream(remaining: n) }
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
        send(data) { [self] in stream(remaining: remaining - UInt64(data.count)) }
    }

    private func send(_ data: Data, then next: @escaping @Sendable () -> Void) {
        conn.send(content: data, completion: .contentProcessed { [self] error in
            if error != nil { closeFile(); conn.cancel(); return }
            next()
        })
    }

    private func finish() {
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { [self] _ in conn.cancel() })
    }

    private func closeFile() {
        try? file?.close()
        file = nil
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 206: "Partial Content"
        case 301: "Moved Permanently"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 416: "Range Not Satisfiable"
        case 500: "Internal Server Error"
        default: "Status"
        }
    }
}
