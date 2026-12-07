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
        let port = UInt16.random(in: 48001...52000)
        let server = try HTTPServer(port: port, lan: lan, handler: { _ in .text(200, "ok") }, onRequest: { _, _ in })
        let ready = DispatchSemaphore(value: 0)
        server.start { if case .ready = $0 { ready.signal() } }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        defer { server.stop() }
        body(port)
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
