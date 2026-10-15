// swift-tools-version: 6.0
// Built with plain `swift build` (Command Line Tools, no Xcode); build.sh wraps the binary into Crate.app.
import PackageDescription

let package = Package(
    name: "Crate",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Crate", path: "Sources/Crate", swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")])
    ]
)
