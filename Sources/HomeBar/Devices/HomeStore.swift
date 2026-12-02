import Foundation
import Observation

enum HomeTab: String, CaseIterable, Identifiable {
    case air, tv, lights

    var id: String { rawValue }

    var title: String {
        switch self {
        case .air: "Hava"
        case .tv: "TV"
        case .lights: "Işıklar"
        }
    }

    var symbol: String {
        switch self {
        case .air: "wind"
        case .tv: "tv"
        case .lights: "lightbulb.2"
        }
    }
}

@MainActor @Observable
final class HomeStore {
    let purifier = PurifierModel()
    let tv = TVModel()
    let hue = HueModel()
    let hueBluetooth = HueBluetoothModel()

    private(set) var isVisible = false
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var wakeUp: CheckedContinuation<Void, Never>?

    init() {
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tv.refresh(includeVolume: self.isVisible)
                await self.hue.tick()
                await self.nap(seconds: self.isVisible ? 3 : 30)
            }
        }
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible {
            hueBluetooth.acquire()
            wakeUp?.resume()
            wakeUp = nil
        } else {
            hueBluetooth.relinquish()
        }
    }

    /// Sleeps, but wakes early when the panel opens so it shows fresh state.
    private func nap(seconds: Double) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            wakeUp = cont
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if let pending = wakeUp {
                    wakeUp = nil
                    pending.resume()
                }
            }
        }
    }

    func isActive(_ tab: HomeTab) -> Bool {
        switch tab {
        case .air: purifier.reachable && purifier.power
        case .tv: tv.power == .on
        case .lights: hue.roomsOn > 0 || hueBluetooth.onCount > 0
        }
    }

    var summary: String {
        var parts: [String] = []
        if purifier.hasLoaded {
            parts.append(purifier.power ? "Hava \(purifier.quality.title.lowercased())" : "Temizleyici kapalı")
        }
        switch tv.power {
        case .on: parts.append("TV açık")
        case .standby, .off: parts.append("TV kapalı")
        case .unknown: break
        }
        if hue.phase == .ready {
            parts.append(hue.roomsOn == 0 ? "Işıklar kapalı" : "\(hue.roomsOn) odada ışık açık")
        } else if hueBluetooth.lights.contains(where: { $0.link == .connected }) {
            parts.append(hueBluetooth.onCount == 0 ? "Işıklar kapalı" : "\(hueBluetooth.onCount) ışık açık")
        }
        return parts.isEmpty ? "Cihazlar kontrol ediliyor…" : parts.joined(separator: " · ")
    }
}
