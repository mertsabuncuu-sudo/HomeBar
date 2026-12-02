import SwiftUI

struct TVView: View {
    let model: TVModel
    @State private var showAllApps = false
    @FocusState private var focused: Bool

    private let tint = Color.indigo
    private var isOn: Bool { model.power == .on }

    var body: some View {
        VStack(spacing: 10) {
            header.card()
            if needsPairingCard { pairing.card() }
            remote.card()
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.45)
            if isOn, !model.apps.isEmpty { apps.card() }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(action: handle)
        .onAppear { focused = true }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(Color.primary.opacity(0.08)))
                Image(systemName: "tv.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isOn ? Color.white : Color.secondary)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).font(.headline).lineLimit(1)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            PowerButton(isOn: isOn, tint: tint, busy: model.isWaking, action: model.togglePower)
        }
    }

    private var status: String {
        if model.isWaking { return "Açılıyor…" }
        switch model.power {
        case .unknown: return "Kontrol ediliyor…"
        case .standby: return "Bekleme modunda"
        case .off: return "Kapalı · ağda görünmüyor"
        case .on:
            switch model.link {
            case .connected: return "Açık · bağlı"
            case .connecting: return "Açık · bağlanıyor…"
            default: return "Açık"
            }
        }
    }

    // MARK: - Pairing

    private var needsPairingCard: Bool {
        model.link == .waitingForApproval || model.link == .denied || !model.isPaired
    }

    @ViewBuilder private var pairing: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if model.link == .waitingForApproval {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: model.link == .denied ? "exclamationmark.triangle.fill" : "link")
                        .foregroundStyle(model.link == .denied ? Color.orange : tint)
                }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(pairingTitle).font(.system(size: 12, weight: .semibold))
                Text(pairingDetail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if model.link != .waitingForApproval {
                Button(model.link == .denied ? "Tekrar" : "Eşleştir", action: model.pair)
                    .controlSize(.small)
                    .disabled(!isOn)
            }
        }
    }

    private var pairingTitle: String {
        switch model.link {
        case .waitingForApproval: "TV'deki izni onayla"
        case .denied: "TV bağlantıyı reddetti"
        default: "Bu Mac'i TV'ye bağla"
        }
    }

    private var pairingDetail: String {
        switch model.link {
        case .waitingForApproval: "Ekranda “HomeBar” için çıkan bildirimde kumandayla İzin Ver'i seç."
        case .denied: "TV'de Ayarlar › Genel › Harici Aygıt Yöneticisi › Aygıt Bağlantı Yöneticisi'nden HomeBar'a izin ver."
        default: isOn ? "Bir kerelik: Eşleştir'e bas ve TV ekranındaki izni onayla." : "Önce TV'yi aç, sonra bir kerelik eşleştir."
        }
    }

    // MARK: - Remote

    private var remote: some View {
        VStack(spacing: 12) {
            HStack {
                Rocker(top: "plus", bottom: "minus", caption: model.volume.map(String.init) ?? "SES",
                       onTop: { model.send("KEY_VOLUP") }, onBottom: { model.send("KEY_VOLDOWN") })
                Spacer()
                DPad(send: model.send)
                Spacer()
                Rocker(top: "chevron.up", bottom: "chevron.down", caption: "KANAL",
                       onTop: { model.send("KEY_CHUP") }, onBottom: { model.send("KEY_CHDOWN") })
            }
            .padding(.horizontal, 6)

            HStack(spacing: 5) {
                RemoteKey(symbol: "arrow.uturn.backward", title: "Geri") { model.send("KEY_RETURN") }
                RemoteKey(symbol: "house.fill", title: "Ana") { model.send("KEY_HOME") }
                RemoteKey(symbol: "rectangle.on.rectangle", title: "Kaynak") { model.send("KEY_SOURCE") }
                RemoteKey(symbol: model.muted ? "speaker.slash.fill" : "speaker.fill", title: "Sessiz",
                          active: model.muted, action: model.toggleMute)
                RemoteKey(symbol: "play.fill", title: "Oynat") { model.send("KEY_PLAY") }
                RemoteKey(symbol: "pause.fill", title: "Durdur") { model.send("KEY_PAUSE") }
            }

            if let volume = model.volume {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { Double(volume) }, set: { model.setVolume(Int($0.rounded())) }), in: 0...100)
                        .controlSize(.small)
                        .tint(tint)
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Apps

    private var apps: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Uygulamalar")
                Spacer()
                if model.apps.count > 8 {
                    Button(showAllApps ? "Daha az" : "Tümü (\(model.apps.count))") {
                        withAnimation(.snappy) { showAllApps.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tint)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(showAllApps ? model.apps : Array(model.apps.prefix(8))) { app in
                    AppTile(app: app) { model.launch(app) }
                }
            }
        }
    }

    // MARK: - Keyboard

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard isOn else { return .ignored }
        let key: String?
        switch press.key {
        case .upArrow: key = "KEY_UP"
        case .downArrow: key = "KEY_DOWN"
        case .leftArrow: key = "KEY_LEFT"
        case .rightArrow: key = "KEY_RIGHT"
        case .return, .space: key = "KEY_ENTER"
        case .delete: key = "KEY_RETURN"
        default:
            switch press.characters {
            case "+", "=": key = "KEY_VOLUP"
            case "-": key = "KEY_VOLDOWN"
            case "h": key = "KEY_HOME"
            case "m": model.toggleMute(); return .handled
            default: key = nil
            }
        }
        guard let key else { return .ignored }
        model.send(key)
        return .handled
    }
}

private struct DPad: View {
    let send: (String) -> Void

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.06))
            Circle().strokeBorder(Color.primary.opacity(0.06))
            VStack {
                arrow("chevron.up", "KEY_UP")
                Spacer()
                arrow("chevron.down", "KEY_DOWN")
            }
            .padding(4)
            HStack {
                arrow("chevron.left", "KEY_LEFT")
                Spacer()
                arrow("chevron.right", "KEY_RIGHT")
            }
            .padding(4)
            Button { send("KEY_ENTER") } label: {
                Text("OK")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(.background.opacity(0.85)))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
        }
        .frame(width: 132, height: 132)
    }

    private func arrow(_ symbol: String, _ key: String) -> some View {
        Button { send(key) } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct Rocker: View {
    let top: String
    let bottom: String
    let caption: String
    let onTop: () -> Void
    let onBottom: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            button(top, onTop)
            Spacer()
            Text(caption)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .contentTransition(.numericText())
            Spacer()
            button(bottom, onBottom)
        }
        .frame(width: 46, height: 132)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    private func button(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 46, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct RemoteKey: View {
    let symbol: String
    let title: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(height: 14)
                Text(title).font(.system(size: 9, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(active ? Color.orange : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct AppTile: View {
    let app: TVModel.App
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(app.name)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(style.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(style.fill.gradient))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("\(app.name) uygulamasını aç")
    }

    private var style: (fill: Color, text: Color) {
        let name = app.name.lowercased()
        let brands: [(String, Color, Color)] = [
            ("netflix", Color(red: 0.90, green: 0.04, blue: 0.08), .white),
            ("youtube", Color(red: 1.0, green: 0.0, blue: 0.2), .white),
            ("prime", Color(red: 0.10, green: 0.60, blue: 1.0), .white),
            ("disney", Color(red: 0.07, green: 0.20, blue: 0.60), .white),
            ("apple", Color(red: 0.15, green: 0.15, blue: 0.16), .white),
            ("spotify", Color(red: 0.11, green: 0.73, blue: 0.33), .black),
            ("max", Color(red: 0.0, green: 0.17, blue: 0.91), .white),
            ("exxen", Color(red: 1.0, green: 0.80, blue: 0.0), .black),
            ("blutv", Color(red: 0.0, green: 0.64, blue: 0.88), .white),
            ("tabii", Color(red: 0.85, green: 0.15, blue: 0.25), .white),
            ("tod", Color(red: 0.44, green: 0.18, blue: 0.74), .white),
            ("twitch", Color(red: 0.57, green: 0.27, blue: 1.0), .white),
            ("plex", Color(red: 0.90, green: 0.63, blue: 0.05), .black),
            ("gain", Color(red: 1.0, green: 0.31, blue: 0.0), .white),
        ]
        if let brand = brands.first(where: { name.contains($0.0) }) { return (brand.1, brand.2) }
        let hue = Double(app.name.unicodeScalars.reduce(UInt(0)) { $0 &* 31 &+ UInt($1.value) } % 360) / 360
        return (Color(hue: hue, saturation: 0.45, brightness: 0.55), .white)
    }
}
