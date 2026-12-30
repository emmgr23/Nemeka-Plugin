// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NemekaKit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "NemekaKit", targets: ["NemekaKit"])],
    targets: [.target(name: "NemekaKit", swiftSettings: [.defaultIsolation(MainActor.self)])]
)
