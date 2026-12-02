import Darwin
import Foundation

enum LAN {
    /// Session that accepts the self-signed certificates of devices on private addresses
    /// (Samsung's wss://:8002, the Hue bridge's https).
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: TrustLocalDevices(), delegateQueue: nil)
    }()

    static func get(_ url: String, timeout: TimeInterval = 3) async throws -> Data {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        return try await perform(URLRequest(url: u, timeoutInterval: timeout))
    }

    static func send(_ method: String, _ url: String, json: Any, timeout: TimeInterval = 4) async throws -> Data {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var request = URLRequest(url: u, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await perform(request)
    }

    static func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else { throw URLError(.badServerResponse) }
        return data
    }

    static func isPrivate(_ host: String) -> Bool {
        if host.hasSuffix(".local") || host.hasPrefix("10.") || host.hasPrefix("192.168.") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 172 && (16...31).contains(parts[1])
    }

    // MARK: - Addressing

    struct Interface { let address: String; let netmask: String }

    static func primaryInterface() -> Interface? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: Interface?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), let mask = ifa.ifa_netmask else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let candidate = Interface(address: ipv4String(addr), netmask: ipv4String(mask))
            if name == "en0" { return candidate }
            if found == nil { found = candidate }
        }
        return found
    }

    /// Every other address on the local /24 (or the interface's subnet if it is smaller).
    static func neighbourHosts() -> [String] {
        guard let iface = primaryInterface(), let ip = ipv4Value(iface.address), let mask = ipv4Value(iface.netmask) else { return [] }
        let effectiveMask = max(mask, 0xFFFF_FF00)
        let network = ip & effectiveMask
        let broadcast = network | ~effectiveMask
        guard broadcast > network + 1 else { return [] }
        return (network + 1 ..< broadcast).filter { $0 != ip }.map(ipv4String)
    }

    static func broadcastAddress() -> String? {
        guard let iface = primaryInterface(), let ip = ipv4Value(iface.address), let mask = ipv4Value(iface.netmask) else { return nil }
        return ipv4String((ip & mask) | ~mask)
    }

    private static func ipv4String(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipv4String(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
    }

    static func ipv4String(_ v: UInt32) -> String {
        "\(v >> 24 & 0xff).\(v >> 16 & 0xff).\(v >> 8 & 0xff).\(v & 0xff)"
    }

    static func ipv4Value(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 < 256 }) else { return nil }
        return parts[0] << 24 | parts[1] << 16 | parts[2] << 8 | parts[3]
    }

    // MARK: - Raw UDP

    static func wakeOnLAN(mac: String) {
        let bytes = mac.split(whereSeparator: { $0 == ":" || $0 == "-" }).compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return }
        let packet = [UInt8](repeating: 0xff, count: 6) + Array([[UInt8]](repeating: bytes, count: 16).joined())
        let targets = ["255.255.255.255", broadcastAddress()].compactMap { $0 }
        _ = udpBroadcast(packet, to: targets, port: 9, listen: 0)
    }

    /// Sends one datagram to each target and collects replies for `listen` seconds.
    static func udpBroadcast(_ packet: [UInt8], to targets: [String], port: UInt16, listen: TimeInterval) -> [(host: String, data: Data)] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        for target in targets {
            guard let value = ipv4Value(target) else { continue }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = value.bigEndian
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var replies: [(String, Data)] = []
        let deadline = Date().addingTimeInterval(listen)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
            }
            if n > 0 {
                replies.append((ipv4String(UInt32(bigEndian: from.sin_addr.s_addr)), Data(buffer[0..<n])))
            }
        }
        return replies
    }
}

final class TrustLocalDevices: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, LAN.isPrivate(space.host), let trust = space.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

extension String {
    /// Text between the first `start` and the following `end`.
    func between(_ start: String, _ end: String) -> String? {
        guard let a = range(of: start), let b = range(of: end, range: a.upperBound..<endIndex) else { return nil }
        return String(self[a.upperBound..<b.lowerBound])
    }
}
