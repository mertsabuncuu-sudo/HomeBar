import CoreBluetooth
import SwiftUI

struct BluetoothLightsView: View {
    let model: HueBluetoothModel
    @State private var showOthers = false

    var body: some View {
        switch model.bluetooth {
        case .unauthorized:
            Placeholder(symbol: "hand.raised.fill", title: "Bluetooth izni gerekli",
                        detail: "Sistem Ayarları › Gizlilik ve Güvenlik › Bluetooth'tan HomeBar'a izin ver.",
                        actionTitle: "Ayarları aç") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
            }
        case .poweredOff:
            Placeholder(symbol: "antenna.radiowaves.left.and.right.slash", title: "Bluetooth kapalı",
                        detail: "Hue ışıkları köprüsüz olduğu için Mac'in Bluetooth'u açık olmalı.")
        case .unsupported:
            Placeholder(symbol: "exclamationmark.triangle", title: "Bu Mac Bluetooth LE desteklemiyor")
        case .poweredOn where !model.lights.isEmpty:
            lights
        default:
            Placeholder(symbol: "lightbulb", title: "Hue ışıkları aranıyor…",
                        detail: "Ampuller Bluetooth menzilinde (~10 m) ve elektrikte olmalı.", busy: true)
        }
    }

    private var lights: some View {
        VStack(spacing: 10) {
            if !model.pairedLights.isEmpty { summary }

            ForEach(model.pairedLights) { light in
                LightRow(light: light, model: model)
            }

            let unpaired = model.unpairedLights
            if !unpaired.isEmpty {
                if model.pairedLights.isEmpty || showOthers {
                    pairingCard(unpaired)
                } else {
                    Button("Eşleşmemiş \(unpaired.count) ışık daha") { withAnimation(.snappy) { showOthers = true } }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Text("Panel kapandıktan 30 sn sonra ampuller bırakılır, telefondaki Hue uygulaması da kullanılabilir.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var summary: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.onCount == 0 ? "Tüm ışıklar kapalı" : "\(model.onCount) ışık açık").font(.headline)
                Text("Bluetooth · köprüsüz").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: model.allOff) {
                Label("Hepsini kapat", systemImage: "moon.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(PressStyle())
            .disabled(model.onCount == 0)
        }
        .card()
    }

    private func pairingCard(_ unpaired: [HueBluetoothModel.Light]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "link").foregroundStyle(Color.accentColor).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bu Mac'i ampullerle eşleştir").font(.system(size: 12, weight: .semibold))
                    Text("Telefonda Hue uygulaması › Ayarlar › Sesli asistanlar › Amazon Alexa (veya Google Home) › Görünür yap. Sonra burada Eşleştir'e bas; macOS sorarsa Bağlan'ı seç.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(unpaired) { light in
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 18)
                    Text(light.name).font(.system(size: 12, weight: .medium))
                    SignalBars(rssi: light.rssi)
                    Spacer()
                    if light.link == .connecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Eşleştir") { model.pair(light) }.controlSize(.small)
                    }
                }
            }
        }
        .card()
    }
}

private struct LightRow: View {
    let light: HueBluetoothModel.Light
    let model: HueBluetoothModel

    @State private var expanded = false
    @State private var brightness = 254.0
    @State private var dragging = false

    private var connected: Bool { light.link == .connected }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().fill(connected && light.isOn ? AnyShapeStyle(light.color.gradient) : AnyShapeStyle(Color.primary.opacity(0.08)))
                            Image(systemName: light.isOn && connected ? "lightbulb.fill" : "lightbulb")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(connected && light.isOn ? Color.black.opacity(0.65) : Color.secondary)
                        }
                        .frame(width: 34, height: 34)
                        .shadow(color: connected && light.isOn ? light.color.opacity(0.6) : .clear, radius: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(light.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                SignalBars(rssi: light.rssi)
                            }
                            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if connected {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!connected)

                if connected {
                    Toggle("", isOn: Binding(get: { light.isOn }, set: { model.setOn(light, $0) }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                } else if light.link == .connecting {
                    ProgressView().controlSize(.small)
                }
            }

            if connected && light.isOn {
                HStack(spacing: 8) {
                    Image(systemName: "sun.min").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: $brightness, in: 1...254) { editing in
                        dragging = editing
                        if !editing { model.setBrightness(light, brightness) }
                    }
                    .controlSize(.small)
                    Image(systemName: "sun.max.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .onChange(of: brightness) { _, value in
                    if dragging { model.setBrightness(light, value) }
                }
            }

            if connected && expanded {
                if light.supportsTemperature {
                    swatchRow(title: "Beyaz") {
                        ForEach(HueBluetoothModel.whites, id: \.0) { mireds, name in
                            Swatch(color: HueColor.color(mireds: Double(mireds)), selected: light.xy == nil && light.mireds == mireds) {
                                model.setWhite(light, mireds: mireds)
                            }
                            .help(name)
                        }
                    }
                }
                if light.supportsColor {
                    swatchRow(title: "Renk") {
                        ForEach(Array(HueBluetoothModel.colors.enumerated()), id: \.offset) { _, xy in
                            Swatch(color: HueColor.color(x: xy.x, y: xy.y), selected: isSelected(xy)) {
                                model.setColor(light, x: xy.x, y: xy.y)
                            }
                        }
                    }
                }
            }
        }
        .card(padding: 10)
        .onAppear { brightness = Double(light.brightness) }
        .onChange(of: light.brightness) { _, value in
            if !dragging { brightness = Double(value) }
        }
    }

    private var subtitle: String {
        switch light.link {
        case .connecting: return "Bağlanıyor…"
        case .away: return "Ulaşılamıyor · telefona bağlı olabilir"
        case .needsPairing: return "Eşleşme gerekli"
        case .connected:
            guard light.isOn else { return "Kapalı" }
            let percent = "%\(Int((Double(light.brightness) / 254 * 100).rounded()))"
            if light.xy != nil { return "\(percent) · renkli" }
            let white = light.mireds.flatMap { m in HueBluetoothModel.whites.min { abs($0.0 - m) < abs($1.0 - m) }?.1 }
            return white.map { "\(percent) · \($0.lowercased())" } ?? percent
        }
    }

    private func isSelected(_ xy: (x: Double, y: Double)) -> Bool {
        guard let current = light.xy else { return false }
        return abs(current.x - xy.x) < 0.02 && abs(current.y - xy.y) < 0.02
    }

    private func swatchRow<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            HStack(spacing: 6) { content() }
        }
    }
}

private struct Swatch: View {
    let color: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.gradient)
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.8 : 0.12), lineWidth: selected ? 2 : 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Three bars from the advertised signal strength; weak links explain flaky control.
private struct SignalBars: View {
    let rssi: Int?

    private var level: Int {
        guard let rssi else { return 0 }
        switch rssi {
        case (-75)...: return 3
        case (-87)...: return 2
        default: return 1
        }
    }

    var body: some View {
        if rssi != nil {
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(1...3, id: \.self) { bar in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(bar <= level ? (level == 1 ? Color.orange : Color.secondary) : Color.primary.opacity(0.15))
                        .frame(width: 2.5, height: CGFloat(3 + bar * 2))
                }
            }
            .help(level == 1 ? "Zayıf sinyal: Mac ampulden uzak" : "Bluetooth sinyali")
        }
    }
}
