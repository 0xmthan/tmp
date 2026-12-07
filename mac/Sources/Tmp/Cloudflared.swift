import Foundation

/// The cloudflared binary shipped inside the app at Contents/Helpers, so the
/// app works without Homebrew.
enum Cloudflared {
    static var executableURL: URL? {
        let url = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cloudflared")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// First line of `cloudflared --version`, or nil if it isn't bundled or won't run.
    static func version() async -> String? {
        guard let url = executableURL else { return nil }
        return await Task.detached {
            let p = Process()
            p.executableURL = url
            p.arguments = ["--version"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let out = String(decoding: data, as: UTF8.self)
            return out.split(separator: "\n").first.map(String.init)
        }.value
    }

    /// Stops copies of this app's own cloudflared that outlived their tmp (a
    /// crash or force-quit): their parent is gone, so they've been handed to
    /// launchd (pid 1). Left running they keep the tunnel up while tmp shows
    /// Offline. A cloudflared you run yourself is a different binary and is
    /// never touched. Returns how many were stopped.
    @discardableResult
    static func stopOrphans() -> Int {
        guard let path = executableURL?.path else { return 0 }
        let ps = Process()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return 0 }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()

        var stopped = 0
        for line in out.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), fields[1] == "1",
                  fields[2].hasPrefix(path + " ")
            else { continue }
            if kill(pid, SIGTERM) == 0 { stopped += 1 }
        }
        return stopped
    }
}
