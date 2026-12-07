import AppKit

/// Checks GitHub releases for a newer tmp: at launch, then once a day, and
/// when you press "Check for updates". It only tells you; downloading and
/// installing stays a click on the release page.
@MainActor @Observable
final class Updates {
    nonisolated static let repo = "0xmthan/tmp"
    nonisolated static let repoURL = URL(string: "https://github.com/\(repo)")!
    nonisolated static let releasesURL = URL(string: "https://github.com/\(repo)/releases")!

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, url: URL)
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var lastChecked: Date?

    /// This build's version, from Info.plist (CFBundleShortVersionString).
    internal(set) var current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    @ObservationIgnored private var timer: Timer?

    var available: (version: String, url: URL)? {
        if case let .available(version, url) = state { (version, url) } else { nil }
    }

    func start() {
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func check() {
        guard state != .checking else { return }
        state = .checking
        Task {
            state = await Self.fetchLatest(current: current)
            lastChecked = Date()
        }
    }

    private struct Release: Decodable {
        let tag_name: String
        let html_url: URL
    }

    private static func fetchLatest(current: String) async -> State {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("tmp-mac", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404: no releases yet (or the repo isn't public).
            if status == 404 { return .failed("No releases found") }
            guard status == 200 else { return .failed("GitHub answered \(status)") }
            let release = try JSONDecoder().decode(Release.self, from: data)
            return isNewer(release.tag_name, than: current)
                ? .available(version: clean(release.tag_name), url: release.html_url)
                : .upToDate
        } catch {
            return .failed("Couldn't reach GitHub")
        }
    }

    /// "v1.2.0" → "1.2.0"
    nonisolated static func clean(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    /// Compares dotted numbers ("1.10.0" > "1.9.2"); a missing part counts as 0,
    /// and anything after a "-" (like "-beta") is ignored.
    nonisolated static func isNewer(_ tag: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            clean(v).split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let a = parts(tag), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
