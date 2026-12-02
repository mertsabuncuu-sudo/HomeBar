import Foundation
import Network
import Observation
import SwiftUI

/// Philips Hue through the bridge's local v1 REST API.
@MainActor @Observable
final class HueModel {
    enum Phase: Equatable { case idle, searching, notFound, needsPairing, pairing(secondsLeft: Int), ready }

    struct Room: Identifiable, Equatable {
        let id: String
        let name: String
        let kind: String
        let isZone: Bool
        var isOn: Bool
        var brightness: Int
        var lightCount: Int
        var color: Color

        var symbol: String {
            switch kind.lowercased() {
            case "living room", "lounge", "man cave": "sofa.fill"
            case "kitchen", "dining", "barbecue": "fork.knife"
            case "bedroom", "kids bedroom", "guest room", "nursery": "bed.double.fill"
            case "bathroom", "toilet": "shower.fill"
            case "office", "computer", "studio": "desktopcomputer"
            case "hallway", "staircase", "front door", "garage": "door.left.hand.open"
            case "tv": "tv.fill"
            case "reading": "book.fill"
            case "terrace", "garden", "balcony", "porch", "driveway", "pool": "leaf.fill"
            default: isZone ? "square.dashed" : "lightbulb.fill"
            }
        }
    }

    struct Scene: Identifiable, Equatable {
        let id: String
        let name: String
        let group: String
    }

    private(set) var phase: Phase = .idle
    private(set) var rooms: [Room] = []
    private(set) var scenes: [String: [Scene]] = [:]

    var bridgeIP: String? {
        didSet { UserDefaults.standard.set(bridgeIP, forKey: "hue.bridge") }
    }
    private(set) var username: String? {
        didSet { UserDefaults.standard.set(username, forKey: "hue.user") }
    }

    var roomsOn: Int { rooms.filter { !$0.isZone && $0.isOn }.count }

    @ObservationIgnored private var lastDiscovery = Date.distantPast
    @ObservationIgnored private var lastScenes = Date.distantPast
    @ObservationIgnored private var holdUntil = Date.distantPast
    @ObservationIgnored private var brightnessWrites: [String: Task<Void, Never>] = [:]

    init() {
        bridgeIP = UserDefaults.standard.string(forKey: "hue.bridge")
        username = UserDefaults.standard.string(forKey: "hue.user")
        phase = username != nil && bridgeIP != nil ? .ready : bridgeIP != nil ? .needsPairing : .idle
    }

    // MARK: - Discovery & pairing

    /// Called from the poll loop; looks for a bridge quietly every few minutes until one shows up.
    func tick() async {
        switch phase {
        case .ready:
            await refresh()
        case .idle, .notFound:
            if Date().timeIntervalSince(lastDiscovery) > 180 { await discover(quiet: true) }
        default:
            break
        }
    }

    func discover(quiet: Bool = false) async {
        lastDiscovery = Date()
        if !quiet { phase = .searching }
        if let ip = await HueDiscovery.find(scanSubnet: !quiet) {
            bridgeIP = ip
            phase = username == nil ? .needsPairing : .ready
            if phase == .ready { await refresh() }
        } else if !quiet || phase == .searching {
            phase = .notFound
        }
    }

    /// Polls for 30 s while the user presses the link button on the bridge.
    func pair() async {
        guard let ip = bridgeIP else { return }
        for left in stride(from: 30, to: 0, by: -1) {
            phase = .pairing(secondsLeft: left)
            let reply = try? await LAN.send("POST", "https://\(ip)/api", json: ["devicetype": "homebar#mac"])
            if let reply,
               let list = try? JSONSerialization.jsonObject(with: reply) as? [[String: Any]],
               let user = (list.first?["success"] as? [String: Any])?["username"] as? String {
                username = user
                phase = .ready
                await refresh()
                return
            }
            try? await Task.sleep(for: .seconds(1))
        }
        phase = .needsPairing
    }

    func forget() {
        username = nil
        bridgeIP = nil
        rooms = []
        scenes = [:]
        phase = .idle
    }

    // MARK: - State

    func refresh() async {
        guard Date() > holdUntil, let groups = await get("groups") as? [String: [String: Any]] else { return }
        rooms = groups.compactMap { id, g -> Room? in
            let type = g["type"] as? String ?? ""
            guard type == "Room" || type == "Zone" else { return nil }
            let state = g["state"] as? [String: Any] ?? [:]
            let action = g["action"] as? [String: Any] ?? [:]
            return Room(id: id,
                        name: g["name"] as? String ?? "Oda",
                        kind: g["class"] as? String ?? "",
                        isZone: type == "Zone",
                        isOn: state["any_on"] as? Bool ?? false,
                        brightness: (action["bri"] as? NSNumber)?.intValue ?? 254,
                        lightCount: (g["lights"] as? [Any])?.count ?? 0,
                        color: Self.color(of: action))
        }
        .sorted { ($0.isZone ? 1 : 0, $0.name) < ($1.isZone ? 1 : 0, $1.name) }

        if Date().timeIntervalSince(lastScenes) > 300 {
            lastScenes = Date()
            if let all = await get("scenes") as? [String: [String: Any]] {
                var byGroup: [String: [Scene]] = [:]
                for (id, s) in all where s["type"] as? String == "GroupScene" {
                    guard let group = s["group"] as? String, let name = s["name"] as? String else { continue }
                    byGroup[group, default: []].append(Scene(id: id, name: name, group: group))
                }
                scenes = byGroup.mapValues { $0.sorted { $0.name < $1.name } }
            }
        }
    }

    func setOn(_ room: Room, _ on: Bool) {
        update(room.id) { $0.isOn = on }
        put("groups/\(room.id)/action", ["on": on])
    }

    /// Throttled: the bridge handles roughly one group command per second.
    func setBrightness(_ room: Room, _ value: Double) {
        let bri = Int(value.rounded())
        update(room.id) { $0.brightness = bri; $0.isOn = true }
        guard brightnessWrites[room.id] == nil else { return }
        brightnessWrites[room.id] = Task {
            try? await Task.sleep(for: .milliseconds(350))
            let latest = rooms.first { $0.id == room.id }?.brightness ?? bri
            brightnessWrites[room.id] = nil
            put("groups/\(room.id)/action", ["on": true, "bri": latest])
        }
    }

    func activate(_ scene: Scene) {
        update(scene.group) { $0.isOn = true }
        put("groups/\(scene.group)/action", ["scene": scene.id])
    }

    func allOff() {
        for room in rooms { update(room.id) { $0.isOn = false } }
        put("groups/0/action", ["on": false])
    }

    private func update(_ id: String, _ change: (inout Room) -> Void) {
        guard let i = rooms.firstIndex(where: { $0.id == id }) else { return }
        change(&rooms[i])
        holdUntil = Date().addingTimeInterval(1.5)
    }

    private func put(_ path: String, _ body: [String: Any]) {
        guard let ip = bridgeIP, let user = username else { return }
        Task {
            _ = try? await LAN.send("PUT", "https://\(ip)/api/\(user)/\(path)", json: body)
            try? await Task.sleep(for: .seconds(1.6))
            await refresh()
        }
    }

    private func get(_ path: String) async -> Any? {
        guard let ip = bridgeIP, let user = username,
              let data = try? await LAN.get("https://\(ip)/api/\(user)/\(path)", timeout: 3),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        // An array here is an error list, e.g. the bridge forgot our user.
        if let errors = json as? [[String: Any]],
           (errors.first?["error"] as? [String: Any])?["type"] as? Int == 1 {
            username = nil
            phase = .needsPairing
            return nil
        }
        return json
    }

    // MARK: - Colour

    static func color(of action: [String: Any]) -> Color {
        let mode = action["colormode"] as? String
        if mode == "xy", let xy = action["xy"] as? [Double], xy.count == 2 { return HueColor.color(x: xy[0], y: xy[1]) }
        if let ct = (action["ct"] as? NSNumber)?.doubleValue { return HueColor.color(mireds: ct) }
        return HueColor.color(mireds: 370)
    }
}

/// Approximate display colours for Hue light states.
enum HueColor {
    static func color(x: Double, y: Double) -> Color {
        guard y > 0 else { return .white }
        let Y = 1.0, X = Y / y * x, Z = Y / y * (1 - x - y)
        var rgb = [X * 1.656492 - Y * 0.354851 - Z * 0.255038,
                   -X * 0.707196 + Y * 1.655397 + Z * 0.036152,
                   X * 0.051713 - Y * 0.121364 + Z * 1.011530].map { max(0, $0) }
        let peak = rgb.max() ?? 1
        if peak > 1 { rgb = rgb.map { $0 / peak } }
        let gamma = rgb.map { $0 <= 0.0031308 ? 12.92 * $0 : 1.055 * pow($0, 1 / 2.4) - 0.055 }
        return Color(red: gamma[0], green: gamma[1], blue: gamma[2])
    }

    /// 153 (cool) … 500 (warm) mireds.
    static func color(mireds: Double) -> Color {
        let t = min(max((mireds - 153) / (500 - 153), 0), 1)
        return Color(red: 0.86 + 0.14 * t, green: 0.92 - 0.20 * t, blue: 1.0 - 0.58 * t)
    }
}

enum HueDiscovery {
    /// Local only (Bonjour, then the subnet); Philips' cloud lookup would leak the home IP.
    static func find(scanSubnet: Bool) async -> String? {
        if let ip = await viaBonjour() { return ip }
        guard scanSubnet else { return nil }
        return await Discovery.first(in: LAN.neighbourHosts()) { await isBridge($0) }
    }

    static func isBridge(_ host: String) async -> Bool {
        guard let data = try? await LAN.get("http://\(host)/api/config", timeout: 1.5) else { return false }
        return String(decoding: data, as: UTF8.self).contains("\"bridgeid\"")
    }

    private static func viaBonjour(timeout: TimeInterval = 3) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let queue = DispatchQueue(label: "homebar.hue.bonjour")
            let browser = NWBrowser(for: .bonjour(type: "_hue._tcp", domain: "local."), using: .tcp)
            var done = false
            var connections: [NWConnection] = []
            func finish(_ ip: String?) {
                guard !done else { return }
                done = true
                browser.cancel()
                connections.forEach { $0.cancel() }
                cont.resume(returning: ip)
            }
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    let params = NWParameters.tcp
                    (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
                    let connection = NWConnection(to: result.endpoint, using: params)
                    connection.stateUpdateHandler = { state in
                        guard case .ready = state, case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return }
                        var ip = "\(host)"
                        if let percent = ip.firstIndex(of: "%") { ip = String(ip[..<percent]) }
                        finish(ip)
                    }
                    connections.append(connection)
                    connection.start(queue: queue)
                }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }
}
