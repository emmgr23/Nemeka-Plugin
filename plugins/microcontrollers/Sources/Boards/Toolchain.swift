import Foundation
import NemekaKit

/// WHAT IT TAKES TO BUILD AND FLASH: arduino-cli and the board packages, downloaded when the person says yes, into the
/// plugin's own folders. An Arduino IDE already on the Mac is never touched.
///
///     data/   Projects, Notes, libraries: the person's, kept if the plugin goes
///     tools/  Boards (compilers, esptool), bin, build: goes with it
final class McuToolchain {
    static let shared = McuToolchain()

    /// What is being done now, its last line, and what went wrong.
    private(set) var busy: String?
    private(set) var progress = ""
    private(set) var problem: String?

    nonisolated static let state = Folder.data.appendingPathComponent(".state", isDirectory: true)
    nonisolated static let cli = Folder.tools.appendingPathComponent("bin/arduino-cli")
    nonisolated static let configFile = state.appendingPathComponent("arduino-cli.yaml")
    nonisolated static let buildRoot = Folder.tools.appendingPathComponent("build", isDirectory: true)
    nonisolated static let boardsDir = Folder.tools.appendingPathComponent("Boards", isDirectory: true)
    nonisolated static let projectsDir = Folder.data.appendingPathComponent("Projects", isDirectory: true)
    nonisolated static let notesDir = Folder.data.appendingPathComponent("Notes", isDirectory: true)
    nonisolated static let librariesDir = Folder.data.appendingPathComponent("libraries", isDirectory: true)
    nonisolated static let packageTools = boardsDir.appendingPathComponent("packages/esp32/tools", isDirectory: true)

    var cliInstalled: Bool { FileManager.default.isExecutableFile(atPath: Self.cli.path) }

    nonisolated static func newest(in dir: URL) -> String? {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
            .sorted { $0.compare($1, options: .numeric) == .orderedAscending }.last
    }

    nonisolated static func installedVersion(_ pack: McuPack) -> String? { installedVersion(for: pack.core) }
    nonisolated static func installedVersion(for id: String) -> String? {
        let parts = id.split(separator: ":").map(String.init)
        return parts.count == 2 ? newest(in: boardsDir.appendingPathComponent("packages/\(parts[0])/hardware/\(parts[1])")) : nil
    }

    /// It comes with the ESP32 boards.
    nonisolated static var esptool: URL? {
        let dir = packageTools.appendingPathComponent("esptool_py")
        guard let bin = newest(in: dir).map({ dir.appendingPathComponent($0 + "/esptool") }), FileManager.default.isExecutableFile(atPath: bin.path) else { return nil }
        return bin
    }

    nonisolated static func addr2line(riscv: Bool) -> URL? {
        guard let walker = FileManager.default.enumerator(at: packageTools, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        var found: [URL] = []
        for case let url as URL in walker {
            if walker.level > 6 { walker.skipDescendants(); continue }
            if url.lastPathComponent.hasPrefix(riscv ? "riscv32" : "xtensa"), url.lastPathComponent.hasSuffix("-addr2line") { found.append(url) }
        }
        return found.max { $0.path.compare($1.path, options: .numeric) == .orderedAscending }
    }

    /// What is missing for this board, or nil.
    func missing(for target: McuTarget) -> String? {
        guard cliInstalled else { return "Arduino CLI is not installed." }
        if let pack = target.pack, Self.installedVersion(pack) == nil { return "\(pack.title) are not installed (\(pack.size))." }
        return nil
    }

    /// Something long, shown in the page: one at a time.
    func working(_ label: String, _ body: @MainActor () async -> Run) async -> Run {
        guard busy == nil else { return Run(status: -1, output: "Something else is being installed (\(busy ?? "")): try again in a moment.") }
        busy = label; problem = nil; progress = ""
        Call.say(label + "…")
        defer { busy = nil; progress = "" }
        let r = await body()
        if r.status != 0 { problem = "\(label) failed. " + McuBuildOutput.why(r.output) }
        return r
    }

    func say(_ line: String) {
        progress = line
        Call.say(line)
    }

    /// Its last line, wherever it comes from, on the page and in the conversation.
    func follow() -> @Sendable (String) -> Void {
        let call = Call.current
        return { line in Task { @MainActor in Call.$current.withValue(call) { McuToolchain.shared.say(line) } } }
    }

    /// The official archive of Arduino for this Mac.
    func installCLI() async -> Run {
        if cliInstalled { return Run(status: 0, output: "") }
        return await working("Installing Arduino CLI") {
            #if arch(arm64)
            let name = "arduino-cli_latest_macOS_ARM64.tar.gz"
            #else
            let name = "arduino-cli_latest_macOS_64bit.tar.gz"
            #endif
            let bin = Self.cli.deletingLastPathComponent(), file = bin.appendingPathComponent("download.tar.gz")
            try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: file) }
            let got = await Self.download("https://downloads.arduino.cc/arduino-cli/\(name)", to: file)
            guard got.status == 0 else { return got }
            let r = await Program.run("/usr/bin/tar", ["-xzf", file.path, "-C", bin.path, "arduino-cli"], timeout: 60)
            return r.status == 0 && cliInstalled ? r : Run(status: -1, output: "The archive could not be opened. " + r.output)
        }
    }

    nonisolated static func download(_ url: String, to file: URL, timeout: Double = 1_800, onLine: @escaping @Sendable (String) -> Void = { _ in }) async -> Run {
        await Program.run("/usr/bin/curl", ["-fL", "--retry", "2", "--progress-bar", "-o", file.path, url], timeout: timeout, onLine: onLine)
    }

    /// The library that provides a header the compiler does not find, in the Arduino index.
    func library(providing header: String) async -> (name: String, version: String)? {
        for asked in ["provides:\(header)", (header as NSString).deletingPathExtension] {
            let r = await run(["lib", "search", asked, "--format", "json"], timeout: 120)
            if let hit = McuBuildOutput.library(providing: header, in: r.output) { return hit }
        }
        return nil
    }

    /// arduino-cli with our settings.
    func run(_ args: [String], timeout: Double = 600) async -> Run {
        guard cliInstalled else { return Run(status: -1, output: "Arduino CLI is not installed yet.") }
        guard Self.writeConfig() else { return Run(status: -1, output: "The settings of Arduino CLI could not be written.") }
        return await Program.run(Self.cli.path, args + ["--config-file", Self.configFile.path, "--no-color"], timeout: timeout, onLine: follow())
    }

    nonisolated static func writeConfig() -> Bool {
        let urls = McuPack.allCases.compactMap(\.index).map { "    - \"\($0)\"" }.joined(separator: "\n")
        // The only way out of the plugin is Nemeka's relay, and arduino-cli only listens to its own settings.
        let proxy = ProcessInfo.processInfo.environment["HTTPS_PROXY"].map { "network:\n  proxy: \"\($0)\"" } ?? ""
        let yaml = """
        directories:
          data: "\(boardsDir.path)"
          downloads: "\(boardsDir.appendingPathComponent("staging").path)"
          user: "\(Folder.data.path)"
        board_manager:
          additional_urls:
        \(urls)
        updater:
          enable_notification: false
        \(proxy)

        """
        do {
            for d in [state, boardsDir] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            if (try? String(contentsOf: configFile, encoding: .utf8)) != yaml { try Data(yaml.utf8).write(to: configFile, options: .atomic) }
            return true
        } catch { return false }
    }

    nonisolated static func lastLines(_ text: String) -> String {
        text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(4).joined(separator: " ")
    }

    // MARK: The projects

    nonisolated static func projects() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: projectsDir.path)) ?? [])
            .filter { FileManager.default.fileExists(atPath: projectsDir.appendingPathComponent("\($0)/\($0).ino").path) }.sorted()
    }

    /// A program about to be replaced keeps its copy, twenty at most.
    nonisolated static func keep(_ file: URL, of project: String) -> String? {
        let dir = Folder.data.appendingPathComponent("Previous/\(project)", isDirectory: true), fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let to = dir.appendingPathComponent("\(stamp) \(file.lastPathComponent)")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: file, to: to)
        } catch { return nil }
        for old in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().dropLast(20) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
        return "Previous/\(project)/\(to.lastPathComponent)"
    }
}
