// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [.defaultIsolation(MainActor.self)]
let package = Package(
    name: "maixcam",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "NemekaKit", path: "../../kit/swift")],
    targets: [
        .target(name: "Camera", dependencies: ["NemekaKit"], path: "Sources/Camera", swiftSettings: settings),
        .executableTarget(name: "maixcam", dependencies: ["Camera", "NemekaKit"], path: "Sources/maixcam", swiftSettings: settings),
        .testTarget(name: "CameraTests", dependencies: ["Camera", "NemekaKit"], path: "Tests/CameraTests", swiftSettings: settings),
    ]
)
