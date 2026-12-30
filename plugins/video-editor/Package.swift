// swift-tools-version: 6.2
import PackageDescription

let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]
let package = Package(
    name: "video-editor",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "NemekaKit", path: "../../kit/swift")],
    targets: [
        // The engine, from BashCut (MIT, see PROVENANCE.md): the film and its undoable operations, the renderer, the measures.
        .target(name: "MediaProject", path: "Sources/MediaProject"),
        .target(name: "MediaEngine", dependencies: ["MediaProject"], path: "Sources/MediaEngine"),
        .target(name: "MediaAudioAnalysis", path: "Sources/MediaAudioAnalysis"),
        .target(name: "Editor", dependencies: ["MediaProject", "MediaEngine", "MediaAudioAnalysis", "NemekaKit"], path: "Sources/Editor", swiftSettings: main),
        .executableTarget(name: "video-editor", dependencies: ["Editor"], path: "Sources/video-editor", swiftSettings: main),
        .testTarget(name: "EditorTests", dependencies: ["Editor", "MediaProject"], path: "Tests/EditorTests", swiftSettings: main),
    ]
)
