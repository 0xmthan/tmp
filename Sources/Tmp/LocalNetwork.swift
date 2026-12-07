import Darwin
import Foundation

/// This Mac's address on the local network (Wi-Fi or Ethernet), for links
/// other devices on the same network can open.
enum LocalNetwork {
    static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        var best: (ip: String, rank: Int)?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            // en* is Wi-Fi/Ethernet; skip VPN (utun), bridges and the like.
            let name = String(validatingCString: ifa.ifa_name) ?? ""
            guard name.hasPrefix("en") else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if ip.hasPrefix("169.254.") { continue } // self-assigned, no real network

            let rank = name == "en0" ? 0 : 1 // en0 is usually the main interface
            if best == nil || rank < best!.rank { best = (ip, rank) }
        }
        return best?.ip
    }
}

extension LocalNetwork {
    /// Whether the macOS application firewall is on. If it is, it blocks
    /// incoming connections to apps you haven't allowed, tmp included, until
    /// you click Allow on its prompt or add tmp in System Settings.
    static func firewallEnabled() -> Bool {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/libexec/ApplicationFirewall/socketfilterfw")
        p.arguments = ["--getglobalstate"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: out, as: UTF8.self).contains("State = 1")
    }
}
