import Foundation

/// Finds the devices on the local subnet when their addresses change.
enum Discovery {
    struct Result {
        var purifier: String?
        var tv: String?
        var hue: String?
    }

    static func scan() async -> Result {
        let hosts = LAN.neighbourHosts()
        async let purifier = Task.detached { findPurifier(hosts) }.value
        async let tv = first(in: hosts) { await isSamsungTV($0) }
        async let hue = HueDiscovery.find(scanSubnet: true)
        return await Result(purifier: purifier, tv: tv, hue: hue)
    }

    static func first(in hosts: [String], where check: @escaping @Sendable (String) async -> Bool) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for host in hosts { group.addTask { await check(host) ? host : nil } }
            for await hit in group {
                if let hit {
                    group.cancelAll()
                    return hit
                }
            }
            return nil
        }
    }

    static func isSamsungTV(_ host: String) async -> Bool {
        guard let data = try? await LAN.get("http://\(host):8001/api/v2/", timeout: 1.5) else { return false }
        return String(decoding: data, as: UTF8.self).contains("Samsung SmartTV")
    }

    /// Philips purifiers answer an unencrypted CoAP GET on /sys/dev/info.
    private static func findPurifier(_ hosts: [String]) -> String? {
        let probe = CoAPMessage(type: CoAPMessage.non, code: 0x01, messageID: 1, token: Data([0x48, 0x42, 0x61, 0x72]),
                                options: [(11, Data("sys".utf8)), (11, Data("dev".utf8)), (11, Data("info".utf8))])
        let replies = LAN.udpBroadcast([UInt8](probe.encode()), to: hosts, port: 5683, listen: 2)
        return replies.first { reply in
            CoAPMessage.decode(reply.data)?.payloadString.contains("\"modelid\"") == true
        }?.host
    }
}
