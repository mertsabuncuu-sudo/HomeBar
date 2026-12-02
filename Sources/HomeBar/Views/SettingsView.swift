import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let home: HomeStore

    @AppStorage("menuBarShowsPM") private var showPM = true
    @State private var purifierHost = ""
    @State private var tvHost = ""
    @State private var hueHost = ""
    @State private var scanning = false
    @State private var scanNote: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Cihaz adresleri")
                AddressField(symbol: "wind", title: "Hava temizleyici", text: $purifierHost)
                AddressField(symbol: "tv", title: "Samsung TV", text: $tvHost)
                AddressField(symbol: "lightbulb.2", title: "Hue köprüsü", text: $hueHost)
                HStack {
                    Button {
                        Task { await scan() }
                    } label: {
                        if scanning {
                            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Taranıyor…") }
                        } else {
                            Label("Ağı tara", systemImage: "dot.radiowaves.left.and.right")
                        }
                    }
                    .disabled(scanning)
                    if let scanNote {
                        Text(scanNote).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Kaydet", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(!hasChanges)
                }
                .controlSize(.small)
            }
            .card()

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Genel")
                Toggle("Menü çubuğunda PM2.5 değerini göster", isOn: $showPM)
                Toggle("Mac açılınca başlat", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12))
            .card()

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Eşleşmeler")
                HStack {
                    Text("Samsung TV")
                    Text(home.tv.isPaired ? "eşleşmiş" : "eşleşmemiş").foregroundStyle(.secondary)
                    Spacer()
                    Button("Sıfırla", action: home.tv.forgetPairing).disabled(!home.tv.isPaired)
                }
                HStack {
                    Text("Hue köprüsü")
                    Text(home.hue.phase == .ready ? "eşleşmiş" : "eşleşmemiş").foregroundStyle(.secondary)
                    Spacer()
                    Button("Unut", action: home.hue.forget).disabled(home.hue.bridgeIP == nil)
                }
            }
            .font(.system(size: 12))
            .controlSize(.small)
            .card()

            HStack {
                Text("HomeBar 1.0").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("HomeBar'dan çık") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
        .onAppear(perform: load)
    }

    private var hasChanges: Bool {
        purifierHost != home.purifier.host || tvHost != home.tv.host || hueHost != (home.hue.bridgeIP ?? "")
    }

    private func load() {
        purifierHost = home.purifier.host
        tvHost = home.tv.host
        hueHost = home.hue.bridgeIP ?? ""
    }

    private func save() {
        let trimmed = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        home.purifier.host = trimmed(purifierHost)
        home.tv.host = trimmed(tvHost)
        let hue = trimmed(hueHost)
        if hue != (home.hue.bridgeIP ?? "") {
            home.hue.forget()
            if !hue.isEmpty {
                home.hue.bridgeIP = hue
                Task { await home.hue.discover(quiet: true) }
            }
        }
        load()
    }

    private func scan() async {
        scanning = true
        scanNote = nil
        let found = await Discovery.scan()
        scanning = false
        if let ip = found.purifier { purifierHost = ip }
        if let ip = found.tv { tvHost = ip }
        if let ip = found.hue { hueHost = ip }
        let count = [found.purifier, found.tv, found.hue].compactMap { $0 }.count
        scanNote = count == 0 ? "Cihaz bulunamadı" : "\(count) cihaz bulundu"
    }
}

private struct AddressField: View {
    let symbol: String
    let title: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
            Text(title).font(.system(size: 12))
            Spacer()
            TextField("IP adresi", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12).monospacedDigit())
                .frame(width: 130)
        }
    }
}
