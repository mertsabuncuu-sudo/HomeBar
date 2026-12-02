import SwiftUI

@main
struct HomeBarApp: App {
    @State private var home: HomeStore

    init() {
        let home = HomeStore()
        _home = State(initialValue: home)
        Snapshot.runIfRequested(home)
    }

    var body: some Scene {
        MenuBarExtra {
            RootView(home: home)
        } label: {
            MenuBarLabel(home: home)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabel: View {
    let home: HomeStore
    @AppStorage("menuBarShowsPM") private var showPM = true

    var body: some View {
        let purifier = home.purifier
        if showPM, purifier.reachable, purifier.power, let pm = purifier.pm25 {
            HStack(spacing: 3) {
                Image(systemName: "aqi.medium")
                Text("\(pm)")
            }
        } else {
            Image(systemName: "homekit")
        }
    }
}
