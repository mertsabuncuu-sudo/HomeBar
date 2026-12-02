// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HomeBar",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "HomeBar",
            path: "Sources/HomeBar",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
