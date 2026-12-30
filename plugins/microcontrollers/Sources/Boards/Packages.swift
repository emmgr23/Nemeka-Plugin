import Foundation
import NemekaKit

/// BOARD PACKAGES AND LIBRARIES: any version, and the one before is remembered. Nothing updates by itself.
final class McuPackages {
    static let shared = McuPackages()

    private(set) var platforms: [McuPlatformInfo] = []
    private(set) var libraries: [McuLibraryInfo] = []
    private(set) var checking = false
    private(set) var state = PackagesState()
    private var versionCache: [String: [String]] = [:]

    init() {
        state = Store.load(PackagesState.self, from: Self.url) ?? PackagesState()
    }

    nonisolated static var url: URL { McuToolchain.state.appendingPathComponent("board-packages.json") }

    var updates: [McuUpdate] {
        var out: [McuUpdate] = []
        for p in platforms {
            guard let have = p.installed, let latest = p.latest, McuVersion.newer(latest, than: have) else { continue }
            let u = McuUpdate(kind: .platform, id: p.id, name: McuPack.allCases.first { $0.core == p.id }?.title ?? p.name, from: have, to: latest)
            if !state.later.contains(u.laterKey) { out.append(u) }
        }
        for l in libraries {
            guard let latest = l.latest, McuVersion.newer(latest, than: l.version) else { continue }
            let u = McuUpdate(kind: .library, id: l.name, name: l.name, from: l.version, to: latest)
            if !state.later.contains(u.laterKey) { out.append(u) }
        }
        return out
    }

    func later(_ list: [McuUpdate]) {
        state.later.formUnion(list.map(\.laterKey))
        save()
    }

    func checkIfDue() async {
        guard McuToolchain.shared.cliInstalled else { return }
        if let last = state.lastCheck, Date().timeIntervalSince(last) < 24 * 3600 {
            if platforms.isEmpty && libraries.isEmpty { await refresh() }
            return
        }
        await checkForUpdates()
    }

    func checkForUpdates() async {
        guard McuToolchain.shared.cliInstalled, !checking else { return }
        checking = true
        defer { checking = false }
        let r = await McuToolchain.shared.run(["update"], timeout: 300)
        if r.status == 0 {
            state.lastCheck = Date()
            save()
        } else {
            Log.info("Microcontrollers: update check failed: \(McuToolchain.lastLines(r.output))")
        }
        await refresh()
        let n = updates.count
        if n > 0 { Log.info("Microcontrollers: \(n) update(s) available: \(updates.map { "\($0.name) \($0.to)" }.joined(separator: ", ")).") }
    }

    func refresh() async {
        let tc = McuToolchain.shared
        guard tc.cliInstalled else { platforms = []; libraries = []; return }
        let cores = await tc.run(["core", "search", "--format", "json"], timeout: 120)
        var list = McuJSON.platforms(cores.output).filter { p in McuPack.allCases.contains { $0.core == p.id } }
        let installed = McuJSON.platforms(await tc.run(["core", "list", "--format", "json"], timeout: 120).output)
        for i in list.indices {
            if let mine = installed.first(where: { $0.id == list[i].id }) { list[i].installed = mine.installed ?? list[i].installed }
            if list[i].installed == nil { list[i].installed = McuToolchain.installedVersion(for: list[i].id) }
        }
        for p in installed where !list.contains(where: { $0.id == p.id }) && McuPack.allCases.contains(where: { $0.core == p.id }) {
            list.append(p)
        }
        for pack in McuPack.allCases where !list.contains(where: { $0.id == pack.core }) {
            if let v = McuToolchain.installedVersion(for: pack.core) {
                list.append(McuPlatformInfo(id: pack.core, name: pack.title, installed: v, latest: nil, versions: [v]))
            }
        }
        platforms = list
        let libs = await tc.run(["lib", "list", "--format", "json"], timeout: 120)
        libraries = McuJSON.installedLibraries(libs.output).filter { $0.inSketchbook }.sorted { $0.name.lowercased() < $1.name.lowercased() }
        for p in list { versionCache["core:" + p.id] = p.versions }
    }

    func versions(platform id: String) async -> [String] {
        if let v = versionCache["core:" + id], !v.isEmpty { return v }
        let r = await McuToolchain.shared.run(["core", "search", id, "--format", "json"], timeout: 120)
        let v = McuJSON.platforms(r.output).first { $0.id == id }?.versions ?? []
        versionCache["core:" + id] = v
        return v
    }

    func versions(library name: String) async -> [String] {
        if let v = versionCache["lib:" + name], !v.isEmpty { return v }
        let r = await McuToolchain.shared.run(["lib", "search", name, "--format", "json"], timeout: 120)
        let v = McuJSON.libraryVersions(r.output, name: name)
        versionCache["lib:" + name] = v
        return v
    }

    func previous(_ key: String) -> String? { state.history[key]?.last }

    /// `chip`: the one it is installed for, with those of the boards and programs already here.
    @discardableResult func install(platform id: String, version: String?, chip: String? = nil) async -> Run {
        let before = McuToolchain.installedVersion(for: id)
        let spec = version.map { "\(id)@\($0)" } ?? id
        let chips = Chips.used(by: McuBoards.shared.known).union(chip.map { [$0] } ?? [])
        let r = await McuToolchain.shared.working("Installing \(spec)") {
            let index = await McuToolchain.shared.run(["core", "update-index"], timeout: 300)
            guard index.status == 0 else { return index }
            if id == Chips.core {
                await Task.detached { let data = Chips.index(); if let v = version ?? Chips.newest(in: data) { Chips.lay(v, for: chips, older: false, in: data) } }.value
            }
            let r = await McuToolchain.shared.run(["core", "install", spec], timeout: 1_800)
            await Task.detached { Chips.sweep() }.value
            return r
        }
        if r.status == 0 { remember("core:" + id, before: before, after: McuToolchain.installedVersion(for: id)) }
        await refresh()
        return r
    }

    @discardableResult func install(library name: String, version: String?, reason: String? = nil) async -> Run {
        let before = libraries.first { $0.name == name }?.version
        let spec = version.map { "\(name)@\($0)" } ?? name
        let r = await McuToolchain.shared.working("Installing \(spec)") {
            let r = await McuToolchain.shared.run(["lib", "install", spec], timeout: 600)
            Chips.sweep()
            return r
        }
        await refresh()
        if r.status == 0 {
            remember("lib:" + name, before: before, after: libraries.first { $0.name == name }?.version)
            if let reason, state.reasons[name] == nil { state.reasons[name] = reason; save() }
        }
        return r
    }

    func remove(platform id: String) async {
        _ = await McuToolchain.shared.working("Removing \(id)") { await McuToolchain.shared.run(["core", "uninstall", id], timeout: 300) }
        await refresh()
    }

    func remove(library name: String) async {
        _ = await McuToolchain.shared.working("Removing \(name)") { await McuToolchain.shared.run(["lib", "uninstall", name], timeout: 120) }
        await refresh()
    }

    func reason(_ library: String) -> String? { state.reasons[library] }

    func updateAll(_ list: [McuUpdate]) async {
        for u in list {
            switch u.kind {
            case .platform: await install(platform: u.id, version: u.to)
            case .library: await install(library: u.id, version: u.to)
            }
        }
    }

    private func remember(_ key: String, before: String?, after: String?) {
        guard let before, before != after else { return }
        var h = state.history[key] ?? []
        h.removeAll { $0 == before }
        h.append(before)
        state.history[key] = Array(h.suffix(8))
        save()
    }

    private func save() {
        Store.save(state, to: Self.url)
    }

    func summary() -> String {
        var lines: [String] = []
        for p in platforms where p.installed != nil {
            var l = "- \(p.id) \(p.installed ?? "")"
            if let latest = p.latest, McuVersion.newer(latest, than: p.installed ?? "") { l += " (update available: \(latest))" }
            if let prev = previous("core:" + p.id) { l += " (installed before: \(prev))" }
            lines.append(l)
        }
        if lines.isEmpty { lines.append("- no board package installed") }
        lines.append("Libraries in \(McuToolchain.librariesDir.path):")
        for l in libraries {
            var s = "- \(l.name) \(l.version)"
            if let latest = l.latest, McuVersion.newer(latest, than: l.version) { s += " (update available: \(latest))" }
            if let prev = previous("lib:" + l.name) { s += " (installed before: \(prev))" }
            lines.append(s)
        }
        if libraries.isEmpty { lines.append("- none") }
        return "Board packages:\n" + lines.joined(separator: "\n")
    }
}

nonisolated struct PackagesState: Codable, Equatable, Sendable {
    var history: [String: [String]] = [:]
    var reasons: [String: String] = [:]
    var lastCheck: Date?
    var later: Set<String> = []
}

nonisolated struct McuUpdate: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case platform, library }
    var kind: Kind
    var id: String
    var name: String
    var from: String
    var to: String
    var laterKey: String { "\(id)@\(to)" }
}

nonisolated struct McuPlatformInfo: Equatable, Sendable {
    var id: String
    var name: String
    var installed: String?
    var latest: String?
    var versions: [String]
}

nonisolated struct McuLibraryInfo: Equatable, Sendable, Identifiable {
    var name: String
    var version: String
    var latest: String?
    var sentence: String
    var inSketchbook: Bool
    var id: String { name }
}

nonisolated enum McuVersion {
    static func newer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }
    static func sortedNewestFirst(_ list: [String]) -> [String] {
        Array(Set(list)).sorted { newer($0, than: $1) }
    }
}

/// The answers of arduino-cli, read without trusting their exact shape: it changed between versions.
nonisolated enum McuJSON {
    static func object(_ text: String) -> Any? {
        guard let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...].utf8))
    }

    static func list(_ any: Any?, key: String) -> [[String: Any]] {
        if let d = any as? [String: Any], let l = d[key] as? [[String: Any]] { return l }
        return any as? [[String: Any]] ?? []
    }

    static func platforms(_ text: String) -> [McuPlatformInfo] {
        list(object(text), key: "platforms").compactMap { p in
            let meta = p["metadata"] as? [String: Any] ?? [:]
            guard let id = (p["id"] as? String) ?? (meta["id"] as? String) else { return nil }
            let releases = p["releases"] as? [String: Any] ?? [:]
            var versions = Array(releases.keys)
            let installed = nonEmpty(p["installed_version"] as? String) ?? nonEmpty(p["installed"] as? String)
            let latest = nonEmpty(p["latest_version"] as? String) ?? nonEmpty(p["latest"] as? String)
            versions += [installed, latest].compactMap { $0 }
            let newest = latest.flatMap { releases[$0] as? [String: Any] }
            let name = (newest?["name"] as? String) ?? (p["name"] as? String) ?? id
            return McuPlatformInfo(id: id, name: name, installed: installed, latest: latest,
                                   versions: McuVersion.sortedNewestFirst(versions))
        }
    }

    static func installedLibraries(_ text: String) -> [McuLibraryInfo] {
        list(object(text), key: "installed_libraries").compactMap { item in
            guard let lib = item["library"] as? [String: Any], let name = lib["name"] as? String else { return nil }
            let release = item["release"] as? [String: Any]
            let location = "\(lib["location"] ?? "")".lowercased()
            let mine = location.isEmpty || location == "user" || location == "1" || location.contains("user")
            return McuLibraryInfo(name: name, version: lib["version"] as? String ?? "",
                                  latest: nonEmpty(release?["version"] as? String),
                                  sentence: lib["sentence"] as? String ?? release?["sentence"] as? String ?? "",
                                  inSketchbook: mine)
        }
    }

    static func libraryVersions(_ text: String, name: String) -> [String] {
        let libs = list(object(text), key: "libraries")
        guard let lib = libs.first(where: { ($0["name"] as? String)?.caseInsensitiveCompare(name) == .orderedSame }) else { return [] }
        var v = Array((lib["releases"] as? [String: Any] ?? [:]).keys)
        v += lib["available_versions"] as? [String] ?? []
        if let latest = (lib["latest"] as? [String: Any])?["version"] as? String { v.append(latest) }
        return McuVersion.sortedNewestFirst(v)
    }

    static func searchResults(_ text: String) -> [McuLibraryInfo] {
        list(object(text), key: "libraries").compactMap { lib in
            guard let name = lib["name"] as? String else { return nil }
            let latest = lib["latest"] as? [String: Any]
            return McuLibraryInfo(name: name, version: "", latest: latest?["version"] as? String,
                                  sentence: latest?["sentence"] as? String ?? "", inSketchbook: false)
        }
    }

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }
}
