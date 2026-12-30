// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [.defaultIsolation(MainActor.self)]
let package = Package(
    name: "microcontrollers",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "NemekaKit", path: "../../kit/swift")],
    targets: [
        .target(name: "Boards", dependencies: ["NemekaKit"], path: "Sources/Boards", swiftSettings: settings),
        .executableTarget(name: "microcontrollers", dependencies: ["Boards", "NemekaKit"], path: "Sources/microcontrollers", swiftSettings: settings),
        .testTarget(name: "BoardsTests", dependencies: ["Boards", "NemekaKit"], path: "Tests/BoardsTests", swiftSettings: settings),
    ]
)
