import Foundation
import Observation
import SwiftUI

/// Philips purifier on the "AWS_Philips_AIR_Combo" firmware (AC3220 and friends), spoken to over encrypted CoAP.
/// Key names follow the kongo09/philips-airpurifier-coap Home Assistant integration.
@MainActor @Observable
final class PurifierModel {
    enum Key {
        static let name = "D01S03", model = "D01S05"
        static let power = "D03102", mode = "D0310C", fanSpeed = "D0310D"
        static let display = "D03105", childLock = "D03103", beep = "D03130", autoPlus = "D03180"
        static let timer = "D03110", timerRemaining = "D03211", error = "D03240"
        static let pm25 = "D03221", allergen = "D03120", temperature = "D03224", humidity = "D03125"
        static let filterLeft = "D0540E", filterTotal = "D05408", prefilterLeft = "D0520D", prefilterTotal = "D05207"
    }

    struct Preset: Identifiable {
        let value: Int, title: String, symbol: String
        var id: Int { value }
    }

    static let presets = [
        Preset(value: 0, title: "Otomatik", symbol: "sparkles"),
        Preset(value: 17, title: "Uyku", symbol: "moon.zzz.fill"),
        Preset(value: 19, title: "Orta", symbol: "wind"),
        Preset(value: 18, title: "Turbo", symbol: "tornado"),
    ]
    static let manualSpeeds = 1...5
    static let displayLevels = [(0, "Kapalı"), (101, "Otomatik"), (115, "Kısık"), (123, "Açık")]
    static let timers = [(0, "Kapalı"), (1, "30 dk"), (2, "1 saat"), (3, "2 saat"), (5, "4 saat"), (9, "8 saat")]

    enum Quality {
        case good, fair, poor, veryPoor

        init(pm25: Int) {
            switch pm25 {
            case ...12: self = .good
            case ...35: self = .fair
            case ...55: self = .poor
            default: self = .veryPoor
            }
        }

        var title: String {
            switch self {
            case .good: "İyi"
            case .fair: "Orta"
            case .poor: "Kötü"
            case .veryPoor: "Çok kötü"
            }
        }

        /// Philips' own blue → purple → red scale.
        var color: Color {
            switch self {
            case .good: Color(red: 0.16, green: 0.52, blue: 0.98)
            case .fair: Color(red: 0.42, green: 0.36, blue: 0.95)
            case .poor: Color(red: 0.70, green: 0.25, blue: 0.85)
            case .veryPoor: Color(red: 0.93, green: 0.20, blue: 0.36)
            }
        }
    }

    var host: String {
        didSet {
            guard host != oldValue else { return }
            UserDefaults.standard.set(host, forKey: "purifier.host")
            reconnect()
        }
    }

    private(set) var reachable = false
    private(set) var hasLoaded = false
    private(set) var name = "Hava Temizleyici"
    private(set) var model = ""
    private(set) var power = false
    private(set) var mode = 0
    private(set) var fanSpeed = 0
    private(set) var display = 0
    private(set) var childLock = false
    private(set) var beep = false
    private(set) var autoPlus = false
    private(set) var timer = 0
    private(set) var timerRemaining = 0
    private(set) var errorCode = 0
    private(set) var pm25: Int?
    private(set) var allergenIndex: Int?
    private(set) var temperature: Double?
    private(set) var humidity: Int?
    private(set) var filterLeft: Int?
    private(set) var filterTotal: Int?
    private(set) var prefilterLeft: Int?
    private(set) var prefilterTotal: Int?

    var quality: Quality { Quality(pm25: pm25 ?? 0) }

    @ObservationIgnored private var client: CoAPClient?
    @ObservationIgnored private var crypto: PhilipsCrypto?
    @ObservationIgnored private var observation: Data?
    @ObservationIgnored private var lastUpdate: Date?
    @ObservationIgnored private var lastSubscribe = Date.distantPast
    @ObservationIgnored private var holds: [String: Date] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?

    init() {
        host = UserDefaults.standard.string(forKey: "purifier.host") ?? "192.168.1.2"
        start()
    }

    // MARK: - Commands

    func setPower(_ on: Bool) { send([Key.power: on ? 1 : 0]) }
    func setMode(_ value: Int) { send([Key.power: 1, Key.mode: value]) }
    func setDisplay(_ value: Int) { send([Key.display: value]) }
    func setChildLock(_ on: Bool) { send([Key.childLock: on ? 1 : 0]) }
    func setBeep(_ on: Bool) { send([Key.beep: on ? 100 : 0]) }
    func setAutoPlus(_ on: Bool) { send([Key.autoPlus: on ? 1 : 0]) }
    func setTimer(_ value: Int) { send([Key.timer: value]) }

    func reconnect() {
        lastUpdate = nil
        start()
    }

    // MARK: - Connection

    private func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.maintain()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// The purifier pushes a notification on every change and every few seconds otherwise,
    /// so silence means the observation (or the device) is gone.
    private func maintain() async {
        let silence = lastUpdate.map { Date().timeIntervalSince($0) } ?? .infinity
        reachable = silence < 90
        if client == nil || silence > 90 {
            await connect()
        } else if silence > 30 || Date().timeIntervalSince(lastSubscribe) > 600 {
            subscribe()
        }
    }

    private func connect() async {
        client?.close()
        let c = CoAPClient(host: host)
        client = c
        observation = nil
        do {
            try await sync(c)
            subscribe()
        } catch {
            if client === c { client = nil }
            reachable = false
        }
    }

    private func sync(_ c: CoAPClient) async throws {
        let response = try await c.request(0x02, "/sys/dev/sync", payload: Data(PhilipsCrypto.randomKey().utf8), confirmable: false)
        let key = response.payloadString
        guard key.count == 8, UInt32(key, radix: 16) != nil else { throw CoAPError.badResponse }
        crypto = PhilipsCrypto(clientKey: key)
    }

    private func subscribe() {
        guard let c = client else { return }
        if let old = observation { c.stopObserving(old) }
        lastSubscribe = Date()
        observation = c.observe("/sys/dev/status") { [weak self] message in
            guard let json = PhilipsCrypto.decrypt(message.payloadString) else { return }
            Task { @MainActor in self?.apply(json) }
        }
    }

    private func send(_ values: [String: Int]) {
        let until = Date().addingTimeInterval(4)
        for (key, value) in values {
            holds[key] = until
            applyLocally(key, value)
        }
        Task { await control(values, retry: true) }
    }

    private func control(_ values: [String: Int], retry: Bool) async {
        guard let c = client, var cipher = crypto else {
            if retry {
                await connect()
                await control(values, retry: false)
            }
            return
        }
        var desired: [String: Any] = ["CommandType": "app", "DeviceId": "", "EnduserId": ""]
        for (key, value) in values { desired[key] = value }
        guard let body = try? JSONSerialization.data(withJSONObject: ["state": ["desired": desired]]) else { return }
        let payload = cipher.encrypt(String(decoding: body, as: UTF8.self))
        crypto = cipher

        let ok = (try? await c.request(0x02, "/sys/dev/control", payload: Data(payload.utf8)))?.payloadString.contains("success") ?? false
        guard !ok, retry else { return }
        // Another client (the phone app) may have re-synced the counter: sync again and retry once.
        do { try await sync(c) } catch { await connect() }
        await control(values, retry: false)
    }

    // MARK: - State

    private func apply(_ json: String) {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reported = (root["state"] as? [String: Any])?["reported"] as? [String: Any]
        else { return }

        let now = Date()
        for (key, raw) in reported {
            if let value = raw as? String {
                if key == Key.name, !value.isEmpty { name = value }
                if key == Key.model { model = value }
            } else if let number = raw as? NSNumber {
                // Ignore echoes of the old value right after we changed something.
                if let hold = holds[key], hold > now { continue }
                applyLocally(key, number.intValue)
            }
        }
        lastUpdate = now
        reachable = true
        hasLoaded = true
    }

    private func applyLocally(_ key: String, _ v: Int) {
        switch key {
        case Key.power: power = v == 1
        case Key.mode: mode = v
        case Key.fanSpeed: fanSpeed = v
        case Key.display: display = v
        case Key.childLock: childLock = v == 1
        case Key.beep: beep = v > 0
        case Key.autoPlus: autoPlus = v == 1
        case Key.timer: timer = v
        case Key.timerRemaining: timerRemaining = v
        case Key.error: errorCode = v
        case Key.pm25: pm25 = v
        case Key.allergen: allergenIndex = v
        case Key.temperature: temperature = Double(v) / 10
        case Key.humidity: humidity = v
        case Key.filterLeft: filterLeft = v
        case Key.filterTotal: filterTotal = v
        case Key.prefilterLeft: prefilterLeft = v
        case Key.prefilterTotal: prefilterTotal = v
        default: break
        }
    }
}
