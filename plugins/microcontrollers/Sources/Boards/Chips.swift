import CryptoKit
import Foundation
import NemekaKit

/// ONLY THE TOOLS OF THE CHIPS THE PERSON HAS. Espressif ships ten chips at once: 2.1 GB to download and 7 GB on the disk,
/// of which an ESP32-S3 uses 1.9. arduino-cli takes a tool for installed as soon as its folder is there: the folders of the
/// other chips are laid empty, and one is filled the day a board needs it.
///
/// A tool lives in one of two places: with the installed boards, or among the older versions a project was last built with.
nonisolated enum Chips {
    struct Tool: Equatable, Sendable {
        var name: String, version: String, url: String, sha256: String, bytes: Int

        /// “esp32c3-libs” serves one chip, a compiler or a debugger one family, everything else serves everyone.
        func serves(_ chips: Set<String>) -> Bool {
            if name.hasSuffix("-libs") { return chips.contains(String(name.dropLast(5).prefix { $0 != "_" })) }
            if name == "esp-x32" || name.hasPrefix("xtensa-") { return !chips.isDisjoint(with: Chips.xtensa) }
            if name == "esp-rv32" || name.hasPrefix("riscv32-") { return !chips.isSubset(of: Chips.xtensa) }
            return true
        }
    }

    static let core = "esp32:esp32"
    static let xtensa: Set<String> = ["esp32", "esp32s2", "esp32s3"]
    private static var boards: URL { McuToolchain.boardsDir }
    private static var platforms: URL { boards.appendingPathComponent("packages/esp32/hardware/esp32", isDirectory: true) }
    private static var older: URL { boards.appendingPathComponent("internal", isDirectory: true) }
    private static var downloads: URL { boards.appendingPathComponent("staging", isDirectory: true) }

    // MARK: Which tools, which chips

    static func index() -> Data { (try? Data(contentsOf: boards.appendingPathComponent("package_esp32_index.json"))) ?? Data() }

    private static func espressif(_ index: Data) -> [String: Any]? {
        ((try? JSONSerialization.jsonObject(with: index)) as? [String: Any]).flatMap { ($0["packages"] as? [[String: Any]])?.first { $0["name"] as? String == "esp32" } }
    }

    /// The tools of one version of the boards, for this Mac. Read entry by entry: in this file a size is a text or a number.
    static func tools(_ version: String, in index: Data) -> [Tool] {
        guard let p = espressif(index), let all = p["tools"] as? [[String: Any]],
              let needs = (p["platforms"] as? [[String: Any]])?.first(where: { $0["version"] as? String == version })?["toolsDependencies"] as? [[String: Any]] else { return [] }
        #if arch(arm64)
        let hosts = ["arm64-apple", "aarch64-apple", "x86_64-apple"]
        #else
        let hosts = ["x86_64-apple", "i386-apple"]
        #endif
        return needs.compactMap { n in
            guard n["packager"] as? String == "esp32", let name = n["name"] as? String, let v = n["version"] as? String,
                  let systems = all.first(where: { $0["name"] as? String == name && $0["version"] as? String == v })?["systems"] as? [[String: Any]],
                  let s = hosts.lazy.compactMap({ h in systems.first { ($0["host"] as? String)?.hasPrefix(h) == true } }).first,
                  let url = s["url"] as? String, let sum = s["checksum"] as? String, sum.hasPrefix("SHA-256:") else { return nil }
            return Tool(name: name, version: v, url: url, sha256: String(sum.dropFirst(8)).lowercased(), bytes: Int("\(s["size"] ?? 0)") ?? 0)
        }
    }

    static func newest(in index: Data) -> String? {
        (espressif(index)?["platforms"] as? [[String: Any]] ?? []).compactMap { $0["version"] as? String }.filter { !$0.contains("-") }.max { McuVersion.newer($1, than: $0) }
    }

    /// The chip of a board: its own name for the plain ones, the boards.txt of the package for the others.
    static func chip(of fqbn: String) -> String? {
        let parts = fqbn.split(separator: ":").map(String.init)
        guard parts.count >= 3, parts[0] == "esp32", parts[1] == "esp32" else { return nil }
        if McuTarget.espVariants.contains(parts[2]) { return parts[2] }
        let fm = FileManager.default
        let places = [platforms, older].flatMap { d in ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { d == platforms || $0.hasPrefix("esp32_esp32_") }.map { d.appendingPathComponent($0) } }
        return places.lazy.compactMap { (try? String(contentsOf: $0.appendingPathComponent("boards.txt"), encoding: .utf8)).flatMap { mcu(of: parts[2], in: $0) } }.first
    }
    static func mcu(of board: String, in text: String) -> String? {
        guard let r = text.range(of: "\n\(board).build.mcu=") else { return nil }
        return text[r.upperBound...].prefix { !$0.isWhitespace }.lowercased().nilIfEmpty
    }

    /// The chips of their boards and of their programs.
    static func used(by known: [KnownBoard]) -> Set<String> {
        let programs = McuToolchain.projects().compactMap { try? String(contentsOf: McuToolchain.projectsDir.appendingPathComponent("\($0)/sketch.yaml"), encoding: .utf8) }.compactMap { McuSketchYAML.lastGood($0)?.fqbn }
        return Set((known.map(\.target.fqbn) + programs).compactMap(chip))
    }

    // MARK: Where they are

    /// arduino-cli names the folder of an older version after the first digits of a hash.
    static func olderName(_ name: String, _ version: String) -> String {
        let sum = SHA256.hash(data: Data("esp32:\(name)@\(version)\(McuPack.esp32.index ?? "")".utf8))
        return "esp32_\(name)_\(version)_" + sum.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    static func folder(_ t: Tool, older saved: Bool) -> URL {
        saved ? older.appendingPathComponent(olderName(t.name, t.version), isDirectory: true) : boards.appendingPathComponent("packages/esp32/tools/\(t.name)/\(t.version)", isDirectory: true)
    }
    static func isEmpty(_ dir: URL) -> Bool { !((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).contains { $0 != ".DS_Store" } }

    /// The versions here, installed or kept for older projects.
    private static func versions() -> [(version: String, older: Bool)] {
        let fm = FileManager.default
        let installed = ((try? fm.contentsOfDirectory(atPath: platforms.path)) ?? []).filter { !$0.hasPrefix(".") }
        let saved = ((try? fm.contentsOfDirectory(atPath: older.path)) ?? []).filter { $0.hasPrefix("esp32_esp32_") }.map { String($0.dropFirst(12).prefix { $0 != "_" }) }
        return installed.map { ($0, false) } + saved.map { ($0, true) }
    }

    // MARK: Before an installation or a build

    /// The other chips get an empty folder; a tool that is already in the other place is copied, which costs nothing on APFS.
    static func lay(_ version: String, for chips: Set<String>, older saved: Bool, in index: Data) {
        let fm = FileManager.default
        for t in tools(version, in: index) {
            let f = folder(t, older: saved)
            if !t.serves(chips) {
                if !fm.fileExists(atPath: f.path) { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
            } else if isEmpty(f), !isEmpty(folder(t, older: !saved)) {
                try? fm.removeItem(at: f)
                try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.copyItem(at: folder(t, older: !saved), to: f)
            }
        }
    }

    static func missing(_ version: String, for chip: String, older saved: Bool, in index: Data) -> [Tool] {
        tools(version, in: index).filter { $0.serves([chip]) && isEmpty(folder($0, older: saved)) }
    }

    /// Downloaded from the maker, its checksum verified, then put in its place whole.
    static func fill(_ tools: [Tool], older saved: Bool, onLine: @escaping @Sendable (String) -> Void) async -> Run {
        let fm = FileManager.default
        for (n, t) in tools.enumerated() {
            let box = downloads.appendingPathComponent("one-\(UUID().uuidString)", isDirectory: true), file = box.appendingPathComponent("archive"), out = box.appendingPathComponent("out", isDirectory: true)
            defer { try? fm.removeItem(at: box) }
            do { try fm.createDirectory(at: out, withIntermediateDirectories: true) } catch { return Run(status: -1, output: error.localizedDescription) }
            let got = await McuToolchain.download(t.url, to: file, onLine: { onLine("\(t.name), \(n + 1) of \(tools.count): \($0)") })
            guard got.status == 0 else { return got }
            guard sha256(of: file) == t.sha256 else { return Run(status: -1, output: "\(t.name) \(t.version) did not arrive whole: its checksum is not the maker's.") }
            onLine("Opening \(t.name)…")
            let open = await Program.run("/usr/bin/tar", ["-xf", file.path, "-C", out.path], timeout: 600)
            guard open.status == 0 else { return open }
            let inside = ((try? fm.contentsOfDirectory(at: out, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter { $0.lastPathComponent != ".DS_Store" }
            let root = inside.count == 1 && (try? inside[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true ? inside[0] : out
            let to = folder(t, older: saved)
            do {
                try? fm.removeItem(at: to)
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: root, to: to)
            } catch { return Run(status: -1, output: error.localizedDescription) }
        }
        return Run(status: 0, output: "")
    }

    static func sha256(of file: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? h.close() }
        var sum = SHA256()
        while let part = try? h.read(upToCount: 4_000_000), !part.isEmpty { sum.update(data: part) }
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Room

    /// The archives, once unpacked.
    static func sweep() {
        for d in ["packages", "libraries"] { for f in (try? FileManager.default.contentsOfDirectory(at: downloads.appendingPathComponent(d), includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) } }
    }

    /// What can go and come back by itself: the tools of the chips nobody uses, and the archives.
    static func spare(for chips: Set<String>) -> [URL] {
        let data = index(), fm = FileManager.default
        let archives = ["packages", "libraries"].flatMap { (try? fm.contentsOfDirectory(at: downloads.appendingPathComponent($0), includingPropertiesForKeys: nil)) ?? [] }
        return archives + versions().flatMap { v in tools(v.version, in: data).filter { !$0.serves(chips) }.map { folder($0, older: v.older) }.filter { !isEmpty($0) } }
    }

    static func free(for chips: Set<String>) {
        let fm = FileManager.default
        for f in spare(for: chips) {
            try? fm.removeItem(at: f)
            if !f.path.hasPrefix(downloads.path) { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
        }
    }
}
