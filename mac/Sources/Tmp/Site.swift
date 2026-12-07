import Foundation
import UniformTypeIdentifiers

/// What the HTTP server hands out: a browsable directory or one single file.
/// A port of the Go files.go, built to sit behind a public tunnel: it hides
/// dotfiles (anywhere in the path, not just the last part) and never follows a
/// symlink out of the served root.
struct Site: Sendable {
    let root: String // resolved directory that bounds every request
    let single: String? // when set, the only file handed out
    let showHidden: Bool

    struct Unservable: LocalizedError {
        let path: String
        var errorDescription: String? { "Cannot serve \(path)" }
    }

    init(url: URL, showHidden: Bool) throws {
        guard let real = realPath(url.path(percentEncoded: false)) else { throw Unservable(path: url.path) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir) else { throw Unservable(path: url.path) }
        if isDir.boolValue {
            root = real
            single = nil
        } else {
            root = (real as NSString).deletingLastPathComponent
            single = real
        }
        self.showHidden = showHidden
    }

    /// Answer for when nothing is exposed but the tunnel is up.
    static let nothing: HTTPServer.Handler = { _ in
        .html(page(title: "tmp", body: #"<p class="empty">Nothing is exposed right now.</p>"#), status: 404)
    }

    func respond(_ req: HTTPRequest) -> HTTPResponse {
        guard req.method == "GET" || req.method == "HEAD" else {
            var r = HTTPResponse.text(405, "method not allowed")
            r.headers.append(("Allow", "GET, HEAD"))
            return r
        }

        let rawPath = String(req.target.prefix { $0 != "?" && $0 != "#" })
        guard rawPath.hasPrefix("/"),
              let decoded = rawPath.removingPercentEncoding,
              !decoded.contains("\0")
        else { return .text(400, "bad request") }

        // Clean like Go's path.Clean: ".." can never climb above the root.
        var comps: [String] = []
        for c in decoded.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { _ = comps.popLast() } else { comps.append(String(c)) }
        }

        // Single-file mode: the file answers at / and at its own name, nothing else.
        if let single {
            let name = (single as NSString).lastPathComponent
            guard comps.isEmpty || comps == [name] else { return .text(404, "not found") }
            return file(single, name: name, req)
        }

        if !showHidden, comps.contains(where: { $0.hasPrefix(".") }) {
            return .text(404, "not found")
        }

        let target = comps.reduce(root) { ($0 as NSString).appendingPathComponent($1) }
        guard let real = realPath(target) else { return .text(404, "not found") }
        guard within(real) else { return .text(403, "forbidden") }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir) else {
            return .text(404, "not found")
        }

        if !isDir.boolValue {
            // The player page links back by the name in the URL, not the
            // symlink target's name, so it works through links too.
            return file(real, name: comps.last ?? (real as NSString).lastPathComponent, req)
        }

        // Directories need a trailing slash so relative links resolve. Build
        // the Location from the cleaned path so "//host" can't become an
        // off-site redirect.
        if !rawPath.hasSuffix("/") {
            let location = "/" + comps.map(escapeSegment).joined(separator: "/") + "/"
            return HTTPResponse(status: 301, headers: [("Location", location)])
        }

        return listing(dir: real, urlPath: "/" + comps.joined(separator: "/"))
    }

    // MARK: Files

    private func file(_ path: String, name: String, _ req: HTTPRequest) -> HTTPResponse {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value
        else { return .text(404, "not found") }

        let mime = mimeType(for: path)
        let kind = mime.prefix { $0 != "/" }
        var headers: [(String, String)] = [("Accept-Ranges", "bytes")]

        if kind == "audio" || kind == "video" {
            // One URL, two bodies (player page or raw bytes): keep shared
            // caches out of it and tell the browser what the choice depends on.
            headers.append(("Cache-Control", "private"))
            headers.append(("Vary", "Sec-Fetch-Dest"))
            if req.header("Sec-Fetch-Dest") == "document" {
                var r = HTTPResponse.html(playerPage(name: name, video: kind == "video"))
                r.headers += headers.filter { $0.0 != "Accept-Ranges" }
                return r
            }
        }
        headers.append(("Content-Type", mime))

        switch byteRange(req.header("Range"), size: size) {
        case .full:
            return HTTPResponse(status: 200, headers: headers, body: .file(path: path, offset: 0, length: size))
        case .partial(let start, let end):
            headers.append(("Content-Range", "bytes \(start)-\(end)/\(size)"))
            return HTTPResponse(status: 206, headers: headers,
                                body: .file(path: path, offset: start, length: end - start + 1))
        case .unsatisfiable:
            return HTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(size)")])
        }
    }

    private func mimeType(for path: String) -> String {
        let ext = (path as NSString).pathExtension
        guard let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType else {
            return "application/octet-stream"
        }
        if mime.hasPrefix("text/") || mime == "application/json" || mime.hasSuffix("javascript") {
            return mime + "; charset=utf-8"
        }
        return mime
    }

    // MARK: Listing

    private struct Entry {
        let name: String
        let href: String
        let isDir: Bool
        let size: String
        let modified: String
    }

    private func listing(dir: String, urlPath: String) -> HTTPResponse {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else {
            return .text(500, "cannot read directory")
        }

        let dateFormat = DateFormatter()
        dateFormat.dateFormat = "yyyy-MM-dd HH:mm"

        var entries: [Entry] = []
        for name in names {
            if !showHidden, name.hasPrefix(".") { continue }
            let full = (dir as NSString).appendingPathComponent(name)
            // A symlink pointing outside the root would 403 on click; don't list it.
            guard let real = realPath(full), within(real),
                  let attrs = try? fm.attributesOfItem(atPath: real)
            else { continue }
            let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mod = (attrs[.modificationDate] as? Date).map(dateFormat.string(from:)) ?? ""
            entries.append(Entry(name: isDir ? name + "/" : name,
                                 href: escapeSegment(name) + (isDir ? "/" : ""),
                                 isDir: isDir,
                                 size: isDir ? "—" : humanSize(size),
                                 modified: mod))
        }

        // Directories first, then case-insensitive by name.
        entries.sort {
            if $0.isDir != $1.isDir { return $0.isDir }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        let parent = urlPath != "/"
        var body = "<h1>\(escapeHTML(urlPath))</h1>\n"
        if entries.isEmpty {
            body += #"<p class="empty">This directory is empty."#
            if parent { body += #" <a href="../">Go up</a>"# }
            body += "</p>"
        } else {
            body += """
            <table>
              <thead><tr><th>Name</th><th class="r">Size</th><th class="r">Modified</th></tr></thead>
              <tbody>

            """
            if parent {
                body += #"<tr><td class="n"><a href="../">../</a></td><td class="s">—</td><td class="m"></td></tr>"# + "\n"
            }
            for e in entries {
                body += """
                <tr><td class="n"><a href="\(escapeHTML(e.href))">\(escapeHTML(e.name))</a></td>\
                <td class="s">\(e.size)</td><td class="m">\(e.modified)</td></tr>

                """
            }
            body += "</tbody></table>"
        }
        return .html(Self.page(title: urlPath, body: body))
    }

    // MARK: Containment

    private func within(_ real: String) -> Bool {
        root == "/" || real == root || real.hasPrefix(root + "/")
    }
}

// MARK: - Helpers

/// realpath(3): resolves every symlink and "..", nil if the path doesn't exist.
/// (URL.resolvingSymlinksInPath would strip /private from /private/var and
/// break the containment check.)
func realPath(_ path: String) -> String? {
    guard let p = realpath(path, nil) else { return nil }
    defer { free(p) }
    return String(cString: p)
}

/// Percent-encodes one path segment, leaving no character that could turn a
/// relative href into a scheme (":") or a query/fragment.
func escapeSegment(_ s: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~!$&'()*+,=@")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

func escapeHTML(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.count)
    for c in s {
        switch c {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        case "'": out += "&#39;"
        default: out.append(c)
        }
    }
    return out
}

func humanSize(_ n: Int64) -> String {
    let unit: Int64 = 1024
    if n < unit { return "\(n) B" }
    var div = unit, exp = 0
    while n / div >= unit, exp < 3 {
        div *= unit
        exp += 1
    }
    let letter = Array("KMGT")[exp]
    return String(format: "%.1f %@B", Double(n) / Double(div), String(letter))
}

enum ByteRange: Equatable {
    case full
    case partial(UInt64, UInt64) // inclusive
    case unsatisfiable
}

/// Parses a single "bytes=a-b" range. Anything unusual (multiple ranges,
/// other units, garbage) falls back to the whole file, which is always valid.
func byteRange(_ header: String?, size: UInt64) -> ByteRange {
    guard let header, header.hasPrefix("bytes="), !header.contains(",") else { return .full }
    let spec = header.dropFirst("bytes=".count)
    let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return .full }
    let a = parts[0].trimmingCharacters(in: .whitespaces)
    let b = parts[1].trimmingCharacters(in: .whitespaces)

    if a.isEmpty { // suffix: last n bytes
        guard let n = UInt64(b) else { return .full }
        guard n > 0, size > 0 else { return .unsatisfiable }
        return .partial(size > n ? size - n : 0, size - 1)
    }
    guard let start = UInt64(a) else { return .full }
    guard start < size else { return .unsatisfiable }
    if b.isEmpty { return .partial(start, size - 1) }
    guard let end = UInt64(b), end >= start else { return .full }
    return .partial(start, min(end, size - 1))
}

// MARK: - Pages

extension Site {
    static func page(title: String, body: String) -> String {
        """
        <!doctype html>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escapeHTML(title))</title>
        <style>
          :root { color-scheme: light dark; --fg:#1a1a1a; --dim:#6b7280; --bg:#fbfbfa; --line:#e6e4e0; --accent:#2563eb; }
          @media (prefers-color-scheme: dark) {
            :root { --fg:#e8e6e3; --dim:#9ca3af; --bg:#1c1c1a; --line:#333230; --accent:#7aa2f7; }
          }
          body { margin:0; padding:2.5rem 1.5rem; background:var(--bg); color:var(--fg);
                 font:14px/1.6 ui-monospace, SFMono-Regular, Menlo, monospace; }
          main { max-width:52rem; margin:0 auto; }
          h1 { font-size:1rem; font-weight:600; margin:0 0 1.25rem; word-break:break-all; }
          table { width:100%; border-collapse:collapse; }
          th { text-align:left; font-weight:500; color:var(--dim); font-size:.75rem;
               text-transform:uppercase; letter-spacing:.05em; padding:0 .75rem .5rem 0;
               border-bottom:1px solid var(--line); }
          th.r { text-align:right; }
          td { padding:.4rem .75rem .4rem 0; border-bottom:1px solid var(--line); vertical-align:top; }
          td.n { width:100%; word-break:break-all; }
          td.s, td.m { white-space:nowrap; color:var(--dim); text-align:right; }
          a { color:var(--accent); text-decoration:none; }
          a:hover { text-decoration:underline; }
          .empty { color:var(--dim); padding:2rem 0; }
        </style>
        <main>
        \(body)
        </main>

        """
    }

    func playerPage(name: String, video: Bool) -> String {
        let src = "./" + escapeSegment(name)
        let tag = video ? "video" : "audio"
        return """
        <!doctype html>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escapeHTML(name))</title>
        <style>
          :root { color-scheme: light dark; --fg:#1a1a1a; --bg:#fbfbfa; }
          @media (prefers-color-scheme: dark) { :root { --fg:#e8e6e3; --bg:#1c1c1a; } }
          body { margin:0; min-height:100vh; display:grid; place-items:center; background:var(--bg); color:var(--fg);
                 font:14px/1.6 ui-monospace, SFMono-Regular, Menlo, monospace; }
          main { display:grid; justify-items:center; gap:1.25rem; padding:1.5rem; width:100%; box-sizing:border-box; }
          h1 { font-size:1rem; font-weight:600; margin:0; word-break:break-all; text-align:center; }
          audio { width:min(32rem, 100%); }
          video { max-width:100%; max-height:80vh; }
        </style>
        <main>
          <h1>\(escapeHTML(name))</h1>
          <\(tag) controls autoplay src="\(escapeHTML(src))"></\(tag)>
        </main>

        """
    }
}
