// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Bubble",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Bubble", path: "Sources/Bubble",
                          swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
