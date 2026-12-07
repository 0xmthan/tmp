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
}
