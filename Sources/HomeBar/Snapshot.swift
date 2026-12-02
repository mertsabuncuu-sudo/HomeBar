import AppKit
import SwiftUI

/// `HomeBar --snapshot <dir>`: renders every tab with live data to PNGs, then quits.
@MainActor
enum Snapshot {
    static func runIfRequested(_ home: HomeStore) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        Task { @MainActor in
            home.setVisible(true)
            try? await Task.sleep(for: .seconds(7))
            let p = home.purifier
            print("purifier reachable=\(p.reachable) power=\(p.power) mode=\(p.mode) pm=\(p.pm25 ?? -1) temp=\(p.temperature ?? -1) hum=\(p.humidity ?? -1)")
            print("tv power=\(home.tv.power) link=\(home.tv.link) name=\(home.tv.name)")
            print("hue phase=\(home.hue.phase)")
            if args.contains("--demo") {
                home.tv.loadDemo()
                home.hueBluetooth.loadDemo()
            }
            for dark in [false, true] {
                for tab in HomeTab.allCases {
                    UserDefaults.standard.set(tab.rawValue, forKey: "selectedTab")
                    let host = NSHostingView(rootView: RootView(home: home)
                        .background(Color(nsColor: .windowBackgroundColor)))
                    let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 360, height: 900),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.contentView = host
                    window.orderFrontRegardless()
                    try? await Task.sleep(for: .seconds(1))
                    window.setContentSize(host.fittingSize)
                    try? await Task.sleep(for: .milliseconds(500))
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?
                            .write(to: dir.appendingPathComponent("\(tab.rawValue)-\(dark ? "dark" : "light").png"))
                    }
                    window.orderOut(nil)
                }
            }
            exit(0)
        }
    }
}
