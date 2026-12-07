import Foundation
import Testing
@testable import Tmp

/// The server must be unreachable from the network unless asked otherwise.
@Suite(.serialized)
struct LocalNetworkTests {
    func status(_ url: String) -> String {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/curl")
        p.arguments = ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "3", url]
        let pipe = Pipe()
        p.standardOutput = pipe
        try! p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: out, as: UTF8.self) // "000" when it can't connect
    }

    func serve(lan: Bool, _ body: (UInt16) -> Void) throws {
                let server = try HTTPServer(port: 0, lan: lan, handler: { _ in .text(200, "ok") }, monitor: { _ in })
        let ready = DispatchSemaphore(value: 0)
        server.start { if case .ready = $0 { ready.signal() } }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        defer { server.stop() }
        let port = try #require(server.boundPort)
        body(port)
    }

    /// The address the socket is bound to, straight from lsof: unlike a
    /// connection attempt, this can't be confused by the firewall.
    func boundAddress(_ port: UInt16) -> String {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-a", "-p", "\(getpid())", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try! p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        // "-Fn" prints the address on lines starting with "n".
        return out.split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) } ?? ""
    }

    @Test func boundToLoopbackUnlessLAN() throws {
        try serve(lan: false) { port in #expect(boundAddress(port) == "127.0.0.1:\(port)") }
        try serve(lan: true) { port in #expect(boundAddress(port) == "*:\(port)") }
    }

    @Test func loopbackOnlyByDefault() throws {
        let ip = try #require(LocalNetwork.address(), "needs a Wi-Fi/Ethernet address")
        try serve(lan: false) { port in
            #expect(status("http://127.0.0.1:\(port)/") == "200")
            #expect(status("http://\(ip):\(port)/") == "000")
        }
    }

    // With the macOS firewall on, unapproved processes (like this test runner)
    // can't take incoming connections at all, so there's nothing to check.
    @Test(.enabled(if: !LocalNetwork.firewallEnabled(), "macOS firewall blocks unapproved listeners"))
    func reachableOnTheNetworkWhenAsked() throws {
        let ip = try #require(LocalNetwork.address(), "needs a Wi-Fi/Ethernet address")
        try serve(lan: true) { port in
            #expect(status("http://\(ip):\(port)/") == "200")
        }
    }
}
