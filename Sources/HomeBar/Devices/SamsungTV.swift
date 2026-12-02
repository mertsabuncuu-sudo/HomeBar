import Foundation
import Observation

/// Samsung Tizen TV: REST on :8001 for status, the secure remote-control websocket on :8002 for keys and apps,
/// UPnP RenderingControl on :9197 for the volume level.
@MainActor @Observable
final class TVModel {
    enum Power { case unknown, on, standby, off }
    enum Link { case idle, connecting, waitingForApproval, connected, denied }

    struct App: Identifiable, Hashable {
        let id: String
        let name: String
        let type: Int

        static let favourites = ["Netflix", "YouTube", "Prime Video", "Disney+", "Apple TV", "Spotify", "HBO Max", "Max",
                                 "tabii", "TOD", "Exxen", "BluTV", "Gain", "Twitch", "Plex", "MUBI"]

        var rank: Int { Self.favourites.firstIndex { name.localizedCaseInsensitiveContains($0) } ?? Self.favourites.count }
    }

    var host: String {
        didSet {
            guard host != oldValue else { return }
            UserDefaults.standard.set(host, forKey: "tv.host")
            disconnect()
            Task { await refresh() }
        }
    }

    private(set) var name = "Samsung TV"
    private(set) var modelName = ""
    private(set) var power = Power.unknown
    private(set) var link = Link.idle
    private(set) var apps: [App] = []
    private(set) var volume: Int?
    private(set) var muted = false
    private(set) var isWaking = false
    private(set) var token: String? {
        didSet { UserDefaults.standard.set(token, forKey: "tv.token") }
    }

    var isPaired: Bool { token != nil }

    @ObservationIgnored private var mac: String? {
        didSet { UserDefaults.standard.set(mac, forKey: "tv.mac") }
    }
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var outbox: [String] = []
    @ObservationIgnored private var volumeWrite: Task<Void, Never>?
    @ObservationIgnored private var isDemo = false

    init() {
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: "tv.host") ?? "192.168.1.4"
        token = defaults.string(forKey: "tv.token")
        mac = defaults.string(forKey: "tv.mac")
    }

    // MARK: - Status

    func refresh(includeVolume: Bool = false) async {
        guard !isDemo else { return }
        do {
            let data = try await LAN.get("http://\(host):8001/api/v2/", timeout: 2)
            let device = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["device"] as? [String: Any] ?? [:]
            if let n = device["name"] as? String { name = n.replacingOccurrences(of: "&quot;", with: "\"") }
            if let m = device["modelName"] as? String { modelName = m }
            if let m = device["wifiMac"] as? String, !m.isEmpty { mac = m }
            power = (device["PowerState"] as? String ?? "on") == "on" ? .on : .standby
        } catch {
            power = .off
        }

        if power == .on {
            if isPaired, socket == nil, link != .denied { connect() }
            if includeVolume { await refreshVolume() }
        } else {
            volume = nil
            if socket != nil, power == .off { disconnect() }
        }
    }

    // MARK: - Power

    func togglePower() {
        if power == .on {
            send("KEY_POWER")
            power = .standby
            return
        }
        isWaking = true
        Task {
            defer { isWaking = false }
            if let mac { LAN.wakeOnLAN(mac: mac) }
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(1.5))
                await refresh()
                if power == .on { return }
            }
            // Network standby: the remote channel itself can wake the panel.
            if power == .standby { send("KEY_POWER") }
        }
    }

    // MARK: - Remote

    func send(_ key: String) {
        enqueue(["method": "ms.remote.control",
                 "params": ["Cmd": "Click", "DataOfCmd": key, "Option": "false", "TypeOfRemote": "SendRemoteKey"]])
    }

    func launch(_ app: App) {
        enqueue(["method": "ms.channel.emit",
                 "params": ["event": "ed.apps.launch", "to": "host",
                            "data": ["appId": app.id, "action_type": app.type == 2 ? "DEEP_LINK" : "NATIVE_LAUNCH", "metaTag": ""]]])
    }

    func toggleMute() {
        muted.toggle()
        send("KEY_MUTE")
    }

    func pair() {
        link = .idle
        disconnect()
        connect()
    }

    func forgetPairing() {
        disconnect()
        token = nil
        link = .idle
        apps = []
    }

    // MARK: - Websocket

    private func connect() {
        guard socket == nil else { return }
        var url = "wss://\(host):8002/api/v2/channels/samsung.remote.control?name=\(Data("HomeBar".utf8).base64EncodedString())"
        if let token { url += "&token=\(token)" }
        guard let u = URL(string: url) else { return }
        let task = LAN.session.webSocketTask(with: u)
        task.maximumMessageSize = 8 << 20
        socket = task
        link = isPaired ? .connecting : .waitingForApproval
        task.resume()
        listen(task)
    }

    private func disconnect() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if link != .denied { link = .idle }
    }

    private func listen(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { self.handle(text) }
                    self.listen(task)
                case .failure:
                    self.socket = nil
                    if self.link != .denied { self.link = .idle }
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let event = object["event"] as? String else { return }
        let data = object["data"] as? [String: Any]

        switch event {
        case "ms.channel.connect":
            if let t = data?["token"] { token = "\(t)" }
            // Keys pressed before the user approved on the TV are stale by now.
            let queued = link == .connecting ? outbox : []
            outbox.removeAll()
            link = .connected
            queued.forEach(transmit)
            if apps.isEmpty { emit("ed.installedApp.get") }
        case "ms.channel.unauthorized":
            outbox.removeAll()
            disconnect()
            link = .denied
        case "ms.channel.timeOut":
            outbox.removeAll()
            disconnect()
        case "ed.installedApp.get":
            let list = data?["data"] as? [[String: Any]] ?? []
            apps = list.compactMap { item -> App? in
                guard let id = item["appId"] as? String, let name = item["name"] as? String else { return nil }
                return App(id: id, name: name, type: (item["app_type"] as? NSNumber)?.intValue ?? 2)
            }
            .sorted { ($0.rank, $0.name.lowercased()) < ($1.rank, $1.name.lowercased()) }
        default:
            break
        }
    }

    private func emit(_ event: String) {
        enqueue(["method": "ms.channel.emit", "params": ["event": event, "to": "host"]])
    }

    private func enqueue(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        let text = String(decoding: data, as: UTF8.self)
        if link == .connected, socket != nil {
            transmit(text)
        } else {
            outbox = Array((outbox + [text]).suffix(10))
            connect()
        }
    }

    private func transmit(_ text: String) {
        socket?.send(.string(text)) { _ in }
    }

    /// Sample state for `--snapshot … --demo`.
    func loadDemo() {
        isDemo = true
        power = .on
        link = .connected
        token = token ?? "demo"
        volume = 18
        apps = ["Netflix", "YouTube", "Prime Video", "Disney+", "Spotify", "tabii", "Apple TV", "Exxen", "TRT İzle"]
            .enumerated().map { App(id: "\($0.offset)", name: $0.element, type: 2) }
    }

    // MARK: - Volume (UPnP)

    func setVolume(_ value: Int) {
        volume = value
        volumeWrite?.cancel()
        volumeWrite = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            _ = await soap("SetVolume", "<Channel>Master</Channel><DesiredVolume>\(value)</DesiredVolume>")
            volumeWrite = nil
        }
    }

    private func refreshVolume() async {
        if let reply = await soap("GetVolume", "<Channel>Master</Channel>"),
           let v = reply.between("<CurrentVolume>", "</CurrentVolume>").flatMap({ Int($0) }),
           volumeWrite == nil {
            volume = v
        }
        if let reply = await soap("GetMute", "<Channel>Master</Channel>") {
            muted = reply.between("<CurrentMute>", "</CurrentMute>") == "1"
        }
    }

    private func soap(_ action: String, _ arguments: String) async -> String? {
        guard let url = URL(string: "http://\(host):9197/upnp/control/RenderingControl1") else { return nil }
        let service = "urn:schemas-upnp-org:service:RenderingControl:1"
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="\(service)"><InstanceID>0</InstanceID>\(arguments)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        guard let data = try? await LAN.perform(request) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
