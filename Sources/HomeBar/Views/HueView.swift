import SwiftUI

/// Bridge rooms when a Hue bridge is paired, otherwise the bulbs reachable over Bluetooth.
struct HueView: View {
    let model: HueModel
    let bluetooth: HueBluetoothModel

    var body: some View {
        switch model.phase {
        case .ready:
            ready
        case .needsPairing, .pairing:
            pairing
        case .idle, .searching, .notFound:
            BluetoothLightsView(model: bluetooth)
        }
    }

    // MARK: - Pairing

    private var pairing: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 64, height: 64)
                Circle().strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 2).frame(width: 34, height: 34)
            }
            Text("Köprü bulundu").font(.headline)
            Text(model.bridgeIP ?? "")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if case .pairing(let left) = model.phase {
                Text("Köprünün üstündeki yuvarlak düğmeye bas")
                    .font(.subheadline.weight(.medium))
                ProgressView(value: Double(30 - left), total: 30)
                    .frame(width: 180)
                Text("\(left) sn").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text("Eşleştir'e tıkla, sonra 30 saniye içinde köprünün üstündeki yuvarlak düğmeye bas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Eşleştir") { Task { await model.pair() } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .card()
    }

    // MARK: - Rooms

    private var ready: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.roomsOn == 0 ? "Tüm ışıklar kapalı" : "\(model.roomsOn) odada ışık açık")
                        .font(.headline)
                    Text("\(model.rooms.filter { !$0.isZone }.count) oda").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.allOff()
                } label: {
                    Label("Hepsini kapat", systemImage: "moon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(PressStyle())
                .disabled(model.roomsOn == 0)
            }
            .card()

            if model.rooms.isEmpty {
                Placeholder(symbol: "lightbulb", title: "Henüz oda yok", detail: "Hue uygulamasında oda oluşturunca burada görünür.")
            } else if model.rooms.count > 6 {
                ScrollView { roomList }.frame(height: 430)
            } else {
                roomList
            }
        }
    }

    private var roomList: some View {
        VStack(spacing: 8) {
            ForEach(model.rooms) { room in
                RoomRow(room: room, scenes: model.scenes[room.id] ?? [], model: model)
            }
        }
    }
}

private struct RoomRow: View {
    let room: HueModel.Room
    let scenes: [HueModel.Scene]
    let model: HueModel

    @State private var expanded = false
    @State private var brightness = 254.0
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().fill(room.isOn ? AnyShapeStyle(room.color.gradient) : AnyShapeStyle(Color.primary.opacity(0.08)))
                            Image(systemName: room.symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(room.isOn ? Color.black.opacity(0.65) : Color.secondary)
                        }
                        .frame(width: 34, height: 34)
                        .shadow(color: room.isOn ? room.color.opacity(0.6) : .clear, radius: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(room.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if !scenes.isEmpty {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(get: { room.isOn }, set: { model.setOn(room, $0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            if room.isOn {
                HStack(spacing: 8) {
                    Image(systemName: "sun.min").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: $brightness, in: 1...254) { editing in
                        dragging = editing
                        if !editing { model.setBrightness(room, brightness) }
                    }
                    .controlSize(.small)
                    .tint(room.color)
                    Image(systemName: "sun.max.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .onChange(of: brightness) { _, value in
                    if dragging { model.setBrightness(room, value) }
                }
            }

            if expanded, !scenes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(scenes) { scene in
                            Button(scene.name) { model.activate(scene) }
                                .buttonStyle(PressStyle())
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                    }
                }
            }
        }
        .card(padding: 10)
        .onAppear { brightness = Double(room.brightness) }
        .onChange(of: room.brightness) { _, value in
            if !dragging { brightness = Double(value) }
        }
    }

    private var subtitle: String {
        let lights = "\(room.lightCount) ışık"
        guard room.isOn else { return "\(lights) · kapalı" }
        return "\(lights) · %\(Int((Double(room.brightness) / 254 * 100).rounded()))"
    }
}
