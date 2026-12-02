import SwiftUI

struct PurifierView: View {
    let model: PurifierModel

    private var tint: Color { model.power ? model.quality.color : .gray }

    var body: some View {
        if !model.hasLoaded {
            Placeholder(symbol: "wind",
                        title: model.reachable ? "Bağlanıyor…" : "Hava temizleyiciye ulaşılamıyor",
                        detail: "\(model.host) adresindeki cihaz yanıt vermiyor. Açık ve aynı Wi-Fi ağında olduğundan emin ol.",
                        busy: model.reachable,
                        actionTitle: "Tekrar dene",
                        action: model.reconnect)
        } else {
            VStack(spacing: 10) {
                hero.card()
                controls.card()
                filters.card()
            }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        HStack(spacing: 14) {
            AirGauge(value: model.pm25, tint: tint, active: model.power)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.name).font(.headline).lineLimit(1)
                        Text(statusLine)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(model.power ? tint : Color.secondary)
                    }
                    Spacer(minLength: 4)
                    PowerButton(isOn: model.power, tint: tint) { model.setPower(!model.power) }
                }
                HStack(spacing: 12) {
                    Metric(symbol: "allergens", value: model.allergenIndex.map(String.init))
                        .help("Alerjen endeksi (1–12)")
                    Metric(symbol: "thermometer.medium", value: model.temperature.map { String(format: "%.1f°", $0) })
                    Metric(symbol: "humidity.fill", value: model.humidity.map { "%\($0)" })
                }
            }
        }
    }

    private var statusLine: String {
        guard model.power else { return "Kapalı" }
        if !model.reachable { return "Bağlantı koptu" }
        return "Hava kalitesi \(model.quality.title.lowercased())"
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Mod")
            HStack(spacing: 6) {
                ForEach(PurifierModel.presets) { preset in
                    Tile(title: preset.title, symbol: preset.symbol,
                         selected: model.power && model.mode == preset.value, tint: tint) {
                        model.setMode(preset.value)
                    }
                }
            }

            HStack {
                SectionTitle("Manuel hız")
                Spacer()
                if model.power, let fan = fanDescription {
                    Text(fan).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
            HStack(spacing: 4) {
                ForEach(Array(PurifierModel.manualSpeeds), id: \.self) { speed in
                    SpeedStep(speed: speed, filled: manualLevel.map { speed <= $0 } ?? false, tint: tint) {
                        model.setMode(speed)
                    }
                }
            }

            Divider().padding(.vertical, 2)

            HStack(spacing: 6) {
                OptionMenu(symbol: "sun.max.fill", title: "Ekran",
                           value: label(for: model.display, in: PurifierModel.displayLevels),
                           options: PurifierModel.displayLevels, select: model.setDisplay)
                OptionMenu(symbol: "timer", title: "Zamanlayıcı",
                           value: model.timer == 0 ? "Kapalı" : remainingText,
                           options: PurifierModel.timers, select: model.setTimer)
            }
            HStack(spacing: 6) {
                Chip(title: "Çocuk kilidi", symbol: "lock.fill", isOn: model.childLock, tint: tint) { model.setChildLock(!model.childLock) }
                Chip(title: "Bip sesi", symbol: "speaker.wave.2.fill", isOn: model.beep, tint: tint) { model.setBeep(!model.beep) }
                Chip(title: "Auto+ AI", symbol: "brain", isOn: model.autoPlus, tint: tint) { model.setAutoPlus(!model.autoPlus) }
            }
        }
    }

    private var manualLevel: Int? {
        model.power && PurifierModel.manualSpeeds.contains(model.mode) ? model.mode : nil
    }

    private var fanDescription: String? {
        switch model.fanSpeed {
        case 0: nil
        case 17: "Fan: uyku"
        case 18: "Fan: turbo"
        default: "Fan: \(model.fanSpeed)"
        }
    }

    private var remainingText: String {
        guard model.timerRemaining > 0 else { return label(for: model.timer, in: PurifierModel.timers) }
        let h = model.timerRemaining / 60, m = model.timerRemaining % 60
        return h > 0 ? "\(h) sa \(m) dk" : "\(m) dk"
    }

    private func label(for value: Int, in options: [(Int, String)]) -> String {
        options.first { $0.0 == value }?.1 ?? "\(value)"
    }

    // MARK: - Filters

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Filtreler")
            FilterRow(title: "NanoProtect filtre", left: model.filterLeft, total: model.filterTotal, verb: "değişim")
            FilterRow(title: "Ön filtre", left: model.prefilterLeft, total: model.prefilterTotal, verb: "temizlik")
        }
    }
}

private struct AirGauge: View {
    let value: Int?
    let tint: Color
    let active: Bool

    private var progress: Double {
        guard let value, active else { return 0 }
        return min(max(Double(value) / 75, 0.04), 1)
    }

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.15), lineWidth: 9)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -2) {
                Text(value.map(String.init) ?? "–")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("PM2.5").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 92, height: 92)
        .opacity(active ? 1 : 0.55)
        .animation(.smooth, value: value)
        .animation(.smooth, value: tint)
    }
}

private struct Metric: View {
    let symbol: String
    let value: String?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value ?? "–").font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
        }
    }
}

private struct SpeedStep: View {
    let speed: Int
    let filled: Bool
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(speed)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(filled ? Color.white : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(filled ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(Color.primary.opacity(0.06))))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct OptionMenu: View {
    let symbol: String
    let title: String
    let value: String
    let options: [(Int, String)]
    let select: (Int) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.0) { option in
                Button(option.1) { select(option.0) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
                    Text(value).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

private struct FilterRow: View {
    let title: String
    let left: Int?
    let total: Int?
    let verb: String

    var body: some View {
        let fraction = left.flatMap { l in total.map { Double(l) / Double(max($0, 1)) } } ?? 0
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(detail(fraction)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
            ProgressLine(fraction: fraction, tint: fraction < 0.1 ? .orange : .teal)
        }
    }

    private func detail(_ fraction: Double) -> String {
        guard let left else { return "–" }
        if left <= 0 { return "\(verb.capitalized) zamanı" }
        let days = Int((Double(left) / 24).rounded())
        return "%\(Int((fraction * 100).rounded())) · \(verb) ~\(days) gün sonra"
    }
}
