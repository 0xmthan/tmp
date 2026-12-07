import Foundation
import UniformTypeIdentifiers

/// What the HTTP server hands out: a top-level listing of every public shared
/// file and folder (even when there's just one), with folders browsable below
/// it. Private items are left out of the listing and their names don't work at
/// the top level: they're only at /<token>/<name>, with a long random token.
/// Built to sit behind a public tunnel: it hides dotfiles inside shared folders
/// (anywhere in the path) and never follows a symlink out of a shared folder.
struct Site: Sendable {
    struct Item: Sendable {
        let name: String // the name it's listed and linked under
        let real: String // resolved path on disk
        let isDir: Bool
        /// Set for a private item: its link is /<token>/<name>.
        let token: String?
    }

    let items: [Item]
    let showHidden: Bool
    /// Folders with an index.html show it instead of a listing, and a single
    /// shared folder is served at "/" itself, so ordinary static sites work.
    let useIndex: Bool

    /// Items that no longer exist are skipped. Two items with the same name get
    /// " 2", " 3"… so each has its own URL. `tokens` maps a private item's path
    /// to its token.
    init(urls: [URL], tokens: [String: String] = [:], showHidden: Bool, useIndex: Bool = false) {
        var items: [Item] = []
        var used = Set<String>()
        for url in urls {
            guard let real = realPath(url.path(percentEncoded: false)) else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir) else { continue }
            let name = Self.unique(url.lastPathComponent, in: used)
            used.insert(name)
            items.append(Item(name: name, real: real, isDir: isDir.boolValue,
                              token: tokens[url.path(percentEncoded: false)]))
        }
        self.items = items
        self.showHidden = showHidden
        self.useIndex = useIndex
    }

    private static func unique(_ name: String, in used: Set<String>) -> String {
        guard used.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 2... {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !used.contains(candidate) { return candidate }
        }
        return name
    }

    func respond(_ req: HTTPRequest) -> HTTPResponse {
        let response = route(req)
        // Browsers ask for /favicon.ico on their own; unless something shared
        // answers there, it's the app icon.
        if response.status == 404, req.target.prefix(while: { $0 != "?" }) == "/favicon.ico",
           let icon = Favicon.response {
            return icon
        }
        return response
    }

    private func route(_ req: HTTPRequest) -> HTTPResponse {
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

        // Clean like Go's path.Clean: ".." can never climb above the top.
        var comps: [String] = []
        for c in decoded.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { _ = comps.popLast() } else { comps.append(String(c)) }
        }

        // Which shared item the path is in, the part of the path inside it, and
        // how many leading segments name the item ("/name" 1, "/token/name" 2).
        let item: Item
        let rest: [String]
        let prefix: Int
        if useIndex, items.count == 1, items[0].isDir, items[0].token == nil {
            item = items[0] // the one shared folder *is* the site
            rest = comps
            prefix = 0
        } else {
            guard let first = comps.first else { return topListing() }
            if let match = items.first(where: { $0.token != nil && $0.token == first }) {
                // "/token" alone leads on to "/token/name".
                guard comps.count >= 2 else {
                    let location = "/" + [first, match.name].map(escapeSegment).joined(separator: "/")
                        + (match.isDir ? "/" : "")
                    return Self.privately(HTTPResponse(status: 302, headers: [("Location", location)]))
                }
                guard comps[1] == match.name else { return .text(404, "not found") }
                item = match
                rest = Array(comps.dropFirst(2))
                prefix = 2
            } else {
                // Private items don't answer to their bare name.
                guard let match = items.first(where: { $0.token == nil && $0.name == first }) else {
                    return .text(404, "not found")
                }
                item = match
                rest = Array(comps.dropFirst())
                prefix = 1
            }
        }
        let response = serve(item, rest: rest, comps: comps, prefix: prefix, rawPath: rawPath, req)
        return item.token == nil ? response : Self.privately(response)
    }

    /// Keeps a private link private: browsers don't pass it on to sites it
    /// links to, and search engines don't index it.
    private static func privately(_ response: HTTPResponse) -> HTTPResponse {
        var r = response
        r.headers.append(("Referrer-Policy", "no-referrer"))
        r.headers.append(("X-Robots-Tag", "noindex, nofollow"))
        return r
    }

    private func serve(_ item: Item, rest: [String], comps: [String], prefix: Int, rawPath: String,
                       _ req: HTTPRequest) -> HTTPResponse {

        if !item.isDir {
            guard rest.isEmpty else { return .text(404, "not found") }
            return file(item.real, name: item.name, req)
        }

        // The shared folder's own name may start with a dot (you picked it);
        // dotfiles inside it stay hidden.
        if !showHidden, rest.contains(where: { $0.hasPrefix(".") }) {
            return .text(404, "not found")
        }

        let target = rest.reduce(item.real) { ($0 as NSString).appendingPathComponent($1) }
        guard let real = realPath(target) else { return .text(404, "not found") }
        guard Self.within(real, root: item.real) else { return .text(403, "forbidden") }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir) else {
            return .text(404, "not found")
        }

        if !isDir.boolValue {
            // The player page links back by the name in the URL, not the
            // symlink target's name, so it works through links too.
            return file(real, name: comps.last ?? item.name, req)
        }

        // Directories need a trailing slash so relative links resolve. Build
        // the Location from the cleaned path so "//host" can't become an
        // off-site redirect.
        if !rawPath.hasSuffix("/") {
            let location = "/" + comps.map(escapeSegment).joined(separator: "/") + "/"
            return HTTPResponse(status: 301, headers: [("Location", location)])
        }

        if useIndex {
            let index = (real as NSString).appendingPathComponent("index.html")
            var indexIsDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: index, isDirectory: &indexIsDir), !indexIsDir.boolValue {
                return file(index, name: "index.html", req)
            }
        }

        let urlPath = comps.isEmpty ? "/" : "/" + comps.joined(separator: "/") + "/"
        // "Go up" from a public item's top leads to the listing; a private
        // item's top has nowhere to go.
        let parent = item.token == nil ? !comps.isEmpty : comps.count > prefix
        return listing(dir: real, root: item.real, urlPath: urlPath, parent: parent)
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
            headers.append(("Cache-Control", "no-store"))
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

    private static func entry(name: String, real: String, isDir: Bool) -> Entry? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: real) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm"
        let mod = (attrs[.modificationDate] as? Date).map(format.string(from:)) ?? ""
        return Entry(name: isDir ? name + "/" : name,
                     href: escapeSegment(name) + (isDir ? "/" : ""),
                     isDir: isDir,
                     size: isDir ? "—" : humanSize(size),
                     modified: mod)
    }

    /// "/": every shared item, in the order they were added.
    private func topListing() -> HTTPResponse {
        let items = items.filter { $0.token == nil }
        let entries = items.compactMap { Self.entry(name: $0.name, real: $0.real, isDir: $0.isDir) }
        return render(entries, urlPath: "/", parent: false, empty: "Nothing is shared right now.")
    }

    /// A folder inside a shared folder.
    private func listing(dir: String, root: String, urlPath: String, parent: Bool) -> HTTPResponse {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            return .text(500, "cannot read directory")
        }
        var entries: [Entry] = []
        for name in names {
            if !showHidden, name.hasPrefix(".") { continue }
            // A symlink pointing outside the shared folder would 403 on click; don't list it.
            guard let real = realPath((dir as NSString).appendingPathComponent(name)),
                  Self.within(real, root: root)
            else { continue }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: real, isDirectory: &isDir)
            if let e = Self.entry(name: name, real: real, isDir: isDir.boolValue) { entries.append(e) }
        }
        // Directories first, then by name the way Finder sorts.
        entries.sort {
            if $0.isDir != $1.isDir { return $0.isDir }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return render(entries, urlPath: urlPath, parent: parent, empty: "This directory is empty.")
    }

    private func render(_ entries: [Entry], urlPath: String, parent: Bool, empty: String) -> HTTPResponse {
        var body = "<h1>\(escapeHTML(urlPath))</h1>\n"
        if entries.isEmpty {
            body += #"<p class="empty">"# + escapeHTML(empty)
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
        body += #"<footer>Shared with <a href=""# + Updates.repoURL.absoluteString + #"" rel="noopener">tmp</a></footer>"#
        return .html(Self.page(title: urlPath, body: body))
    }

    // MARK: Containment

    private static func within(_ real: String, root: String) -> Bool {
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
        \(Favicon.linkTag)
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
          footer { margin-top:2.5rem; color:var(--dim); font-size:.75rem; }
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
        \(Favicon.linkTag)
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
