import CoreBluetooth
import Foundation
import Observation
import SwiftUI

/// Hue bulbs used without a bridge, straight over Bluetooth LE (GATT layout from flip-dots/HueBLE).
/// A bulb takes one connection at a time, so we only hold it while the panel is in use
/// and hand it back to the phone shortly after.
@MainActor @Observable
final class HueBluetoothModel: NSObject {
    enum Characteristic {
        static let advertised = CBUUID(string: "FE0F")
        static let service = CBUUID(string: "932C32BD-0000-47A2-835A-A8D455B859DD")
        static let power = CBUUID(string: "932C32BD-0002-47A2-835A-A8D455B859DD")
        static let brightness = CBUUID(string: "932C32BD-0003-47A2-835A-A8D455B859DD")
        static let temperature = CBUUID(string: "932C32BD-0004-47A2-835A-A8D455B859DD")
        static let xy = CBUUID(string: "932C32BD-0005-47A2-835A-A8D455B859DD")
        static let all = [power, brightness, temperature, xy]
    }

    enum Link { case away, connecting, needsPairing, connected }

    struct Light: Identifiable {
        let id: UUID
        var name: String
        var rssi: Int?
        var link = Link.away
        var isOn = false
        var brightness = 254
        var mireds: Int?
        var xy: (x: Double, y: Double)?
        var supportsTemperature = false
        var supportsColor = false

        var color: Color {
            if let xy { return HueColor.color(x: xy.x, y: xy.y) }
            return HueColor.color(mireds: Double(mireds ?? 370))
        }
    }

    static let whites = [(153, "Soğuk"), (233, "Gün ışığı"), (300, "Doğal"), (370, "Sıcak"), (454, "Mum")]
    static let colors: [(x: Double, y: Double)] = [(0.675, 0.322), (0.58, 0.39), (0.47, 0.46), (0.17, 0.70),
                                                    (0.17, 0.34), (0.153, 0.048), (0.25, 0.10), (0.42, 0.21)]

    private(set) var lights: [Light] = []
    private(set) var bluetooth = CBManagerState.unknown

    var pairedLights: [Light] { lights.filter { known.contains($0.id.uuidString) } }
    var unpairedLights: [Light] { lights.filter { !known.contains($0.id.uuidString) } }
    var onCount: Int { lights.filter { $0.link == .connected && $0.isOn }.count }

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var characteristics: [UUID: [CBUUID: CBCharacteristic]] = [:]
    @ObservationIgnored private var inUse = false
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    @ObservationIgnored private var brightnessWrites: [UUID: Task<Void, Never>] = [:]
    private var known: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hueble.known") ?? []) {
        didSet { UserDefaults.standard.set(Array(known), forKey: "hueble.known") }
    }

    // MARK: - Session

    /// Panel opened: connect to the bulbs we know and look for others.
    func acquire() {
        releaseTask?.cancel()
        releaseTask = nil
        inUse = true
        if let central {
            if central.state == .poweredOn { start() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    /// Panel closed: give the bulbs back to the phone after a grace period.
    func relinquish() {
        inUse = false
        releaseTask?.cancel()
        releaseTask = Task {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, !inUse, let central else { return }
            central.stopScan()
            for p in peripherals.values where p.state != .disconnected {
                central.cancelPeripheralConnection(p)
            }
        }
    }

    private func start() {
        guard let central, central.state == .poweredOn else { return }
        let ids = known.compactMap(UUID.init(uuidString:))
        for p in central.retrievePeripherals(withIdentifiers: ids) {
            track(p, rssi: nil, name: nil)
            connect(p)
        }
        if !central.isScanning {
            central.scanForPeripherals(withServices: [Characteristic.advertised],
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    private func track(_ p: CBPeripheral, rssi: Int?, name: String?) {
        peripherals[p.identifier] = p
        if let i = lights.firstIndex(where: { $0.id == p.identifier }) {
            if let rssi { lights[i].rssi = rssi }
            if let name { lights[i].name = name }
        } else {
            lights.append(Light(id: p.identifier, name: name ?? p.name ?? "Hue ışık", rssi: rssi))
            lights.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private func connect(_ p: CBPeripheral) {
        guard p.state == .disconnected, let light = lights.first(where: { $0.id == p.identifier }),
              light.link != .needsPairing else { return }
        p.delegate = self
        update(p.identifier) { $0.link = .connecting }
        central?.connect(p)
    }

    /// The bulb must be made discoverable in the Hue app first; reconnecting makes macOS try to bond again.
    func pair(_ light: Light) {
        guard let p = peripherals[light.id], let central else { return }
        update(light.id) { $0.link = .away }
        if p.state != .disconnected { central.cancelPeripheralConnection(p) }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            connect(p)
        }
    }

    // MARK: - Commands

    func setOn(_ light: Light, _ on: Bool) {
        update(light.id) { $0.isOn = on }
        write(light.id, Characteristic.power, Data([on ? 1 : 0]))
    }

    func allOff() {
        for light in lights where light.link == .connected && light.isOn { setOn(light, false) }
    }

    /// Coalesces slider drags into at most ~10 writes a second.
    func setBrightness(_ light: Light, _ value: Double) {
        let id = light.id
        update(id) { $0.brightness = min(max(Int(value.rounded()), 1), 254) }
        if !light.isOn { setOn(light, true) }
        guard brightnessWrites[id] == nil else { return }
        brightnessWrites[id] = Task {
            try? await Task.sleep(for: .milliseconds(100))
            brightnessWrites[id] = nil
            guard let latest = lights.first(where: { $0.id == id })?.brightness else { return }
            write(id, Characteristic.brightness, Data([UInt8(latest)]), fast: true)
        }
    }

    func setWhite(_ light: Light, mireds: Int) {
        update(light.id) { $0.mireds = mireds; $0.xy = nil; $0.isOn = true }
        write(light.id, Characteristic.temperature, Self.uint16(mireds))
    }

    func setColor(_ light: Light, x: Double, y: Double) {
        update(light.id) { $0.xy = (x, y); $0.mireds = nil; $0.isOn = true }
        write(light.id, Characteristic.xy, Self.uint16(Int(x * 0xFFFF)) + Self.uint16(Int(y * 0xFFFF)))
    }

    private func write(_ id: UUID, _ uuid: CBUUID, _ data: Data, fast: Bool = false) {
        guard let p = peripherals[id], p.state == .connected, let ch = characteristics[id]?[uuid] else { return }
        let quick = fast && ch.properties.contains(.writeWithoutResponse)
        p.writeValue(data, for: ch, type: quick ? .withoutResponse : .withResponse)
    }

    private func update(_ id: UUID, _ change: (inout Light) -> Void) {
        guard let i = lights.firstIndex(where: { $0.id == id }) else { return }
        change(&lights[i])
    }

    // MARK: - Decoding

    private func apply(_ uuid: CBUUID, _ data: Data, to id: UUID) {
        let bytes = [UInt8](data)
        update(id) { light in
            switch uuid {
            case Characteristic.power where bytes.count >= 1:
                light.isOn = bytes[0] != 0
            case Characteristic.brightness where bytes.count >= 1:
                light.brightness = Int(bytes[0])
            case Characteristic.temperature where bytes.count >= 2:
                let v = Int(bytes[0]) | Int(bytes[1]) << 8
                light.mireds = v == 0xFFFF ? nil : v
            case Characteristic.xy where bytes.count >= 4:
                let x = Int(bytes[0]) | Int(bytes[1]) << 8, y = Int(bytes[2]) | Int(bytes[3]) << 8
                light.xy = x == 0xFFFF && y == 0xFFFF ? nil : (Double(x) / 0xFFFF, Double(y) / 0xFFFF)
            default:
                break
            }
        }
    }

    private static func uint16(_ v: Int) -> Data {
        let clamped = UInt16(min(max(v, 0), 0xFFFF))
        return Data([UInt8(clamped & 0xff), UInt8(clamped >> 8)])
    }

    /// Sample state for `--snapshot … --demo`.
    func loadDemo() {
        known = []
        lights = [
            Light(id: UUID(), name: "Hue dost 1", rssi: -70, link: .connected, isOn: true, brightness: 190, mireds: 370,
                  supportsTemperature: true, supportsColor: true),
            Light(id: UUID(), name: "Hue dost 2", rssi: -91, link: .connected, isOn: true, brightness: 90,
                  xy: (0.25, 0.10), supportsTemperature: true, supportsColor: true),
            Light(id: UUID(), name: "Hue color lamp", rssi: -95, link: .needsPairing),
        ]
        known = Set(lights.prefix(2).map(\.id.uuidString))
    }
}

extension HueBluetoothModel: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            bluetooth = central.state
            if central.state == .poweredOn, inUse { start() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let rssi = RSSI.intValue == 127 ? nil : RSSI.intValue
            track(peripheral, rssi: rssi, name: advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            if inUse { connect(peripheral) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            peripheral.discoverServices([Characteristic.service])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            update(peripheral.identifier) { $0.link = .away }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            characteristics[id] = nil
            update(id) { if $0.link != .needsPairing { $0.link = .away } }
            // Dropped while the panel is open (weak signal): try again.
            if inUse, error != nil {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if inUse { connect(peripheral) }
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Characteristic.service }) else {
                central?.cancelPeripheralConnection(peripheral)
                return
            }
            peripheral.discoverCharacteristics(Characteristic.all, for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            var found: [CBUUID: CBCharacteristic] = [:]
            for ch in service.characteristics ?? [] { found[ch.uuid] = ch }
            characteristics[id] = found
            update(id) {
                $0.supportsTemperature = found[Characteristic.temperature] != nil
                $0.supportsColor = found[Characteristic.xy] != nil
            }
            // Reading power doubles as the bonding check: an unbonded bulb answers "insufficient encryption".
            if let power = found[Characteristic.power] { peripheral.readValue(for: power) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            if let error = error as NSError? {
                if error.domain == CBATTErrorDomain,
                   [CBATTError.insufficientEncryption.rawValue, CBATTError.insufficientAuthentication.rawValue].contains(error.code) {
                    update(id) { $0.link = .needsPairing }
                    central?.cancelPeripheralConnection(peripheral)
                }
                return
            }
            if let data = characteristic.value { apply(characteristic.uuid, data, to: id) }

            guard lights.first(where: { $0.id == id })?.link != .connected else { return }
            update(id) { $0.link = .connected }
            known.insert(id.uuidString)
            for ch in characteristics[id].map({ Array($0.values) }) ?? [] {
                if ch.uuid != Characteristic.power { peripheral.readValue(for: ch) }
                if ch.properties.contains(.notify) { peripheral.setNotifyValue(true, for: ch) }
            }
        }
    }
}
