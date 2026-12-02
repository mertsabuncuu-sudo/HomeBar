import SwiftUI

struct RootView: View {
    let home: HomeStore
    @AppStorage("selectedTab") private var tab: HomeTab = .air
    @State private var showingSettings = false
    @Namespace private var tabSelection

    var body: some View {
        VStack(spacing: 12) {
            header
            if showingSettings {
                SettingsView(home: home)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                tabBar
                content
                    .transition(.opacity)
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { home.setVisible(true) }
        .onDisappear { home.setVisible(false) }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(showingSettings ? "Ayarlar" : greeting)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                Text(showingSettings ? "Cihaz adresleri ve tercihler" : home.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer()
            Button {
                withAnimation(.snappy(duration: 0.25)) { showingSettings.toggle() }
            } label: {
                Image(systemName: showingSettings ? "xmark" : "gearshape.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Günaydın"
        case 12..<18: "İyi günler"
        case 18..<23: "İyi akşamlar"
        default: "İyi geceler"
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(HomeTab.allCases) { item in
                Button {
                    withAnimation(.snappy(duration: 0.25)) { tab = item }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold))
                        Text(item.title).font(.system(size: 12, weight: .semibold))
                        if home.isActive(item) {
                            Circle().fill(Color.green).frame(width: 5, height: 5)
                        }
                    }
                    .foregroundStyle(tab == item ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background {
                        if tab == item {
                            Capsule()
                                .fill(.background.opacity(0.9))
                                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "selection", in: tabSelection)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .air: PurifierView(model: home.purifier)
        case .tv: TVView(model: home.tv)
        case .lights: HueView(model: home.hue, bluetooth: home.hueBluetooth)
        }
    }
}
