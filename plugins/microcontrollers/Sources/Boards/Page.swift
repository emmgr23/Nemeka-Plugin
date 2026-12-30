import Foundation
import NemekaKit

/// WHAT THE PAGE SHOWS, AND ITS GESTURES. The page asks several times a second: it says what it already has, and only gets the rest.
final class Page {
    static let shared = Page()
    private var boards: McuBoards { .shared }
    private var packs: McuPackages { .shared }
    private var work: McuWork { .shared }
    /// The end of the last gesture made here.
    private var said: (id: Int, text: String, failed: Bool) = (0, "", false)
    private var size = "", spare = "", sizing = false, sized = Date.distantPast

    private var key: String? {
        if let c = boards.chosen, boards.port(c) != nil || boards.board(c) != nil { return c }
        return boards.ports.first?.key ?? boards.known.max { $0.lastSeen < $1.lastSeen }?.key
    }

    func answer(_ a: JSONValue) async -> ToolResult {
        var out: [String: JSONValue] = [:]
        if let what = a["do"]?.stringValue, let reply = await act(what, a) { out["answer"] = reply }
        let state = state()
        let rev = String(state.text.hashValue)
        out["rev"] = .string(rev)
        if a["seen"]?.stringValue != rev { out["state"] = state }
        out["live"] = live(since: a["since"]?.intValue ?? 0, board: a["board"]?.stringValue)
        return .ok("", data: .object(out))
    }

    // MARK: Several times a second

    private func live(since: Int, board: String?) -> JSONValue {
        let tc = McuToolchain.shared
        var out: [String: JSONValue] = ["busy": JSONValue(tc.busy), "progress": .string(tc.progress), "problem": JSONValue(tc.problem), "checking": .bool(packs.checking),
                                        "said": ["id": .number(Double(said.id)), "text": .string(said.text), "failed": .bool(said.failed)], "board": JSONValue(key)]
        guard let key else { return .object(out) }
        if let m = SerialSessions.shared.existing(key) {
            // Another board, or lines erased since: the page starts again.
            let first = m.lines.first?.id ?? m.nextLine, from = board == key && since >= first && since <= m.nextLine ? since : first
            let new = m.lines.suffix(1_500).filter { $0.id >= from }
            out["serial"] = ["open": .bool(m.isOpen), "problem": JSONValue(m.problem), "baud": .number(Double(m.baud)), "canRead": .bool(m.nemekaCanRead), "fresh": .bool(from != since || board != key),
                             "lines": .array(new.map { .string($0.text) }), "next": .number(Double(m.nextLine)), "partial": .string(m.partial), "empty": .bool(m.lines.isEmpty)]
        }
        let d = McuDebugger.shared
        var debug: [String: JSONValue] = ["cannot": JSONValue(d.unavailable(key)), "program": JSONValue(d.program), "at": .string(d.stoppedAt),
                                          "frames": .array(d.frames.map { [.string($0.function), .string($0.place)] }), "variables": .array(d.variables.map { [.string($0.name), .string($0.value), .string($0.type)] })]
        switch d.state {
        case .off: debug["state"] = "off"
        case .starting: debug["state"] = "starting"
        case .running: debug["state"] = "running"
        case .paused: debug["state"] = "paused"
        case .failed(let why): debug["state"] = "failed"; debug["why"] = .string(why)
        }
        out["debug"] = .object(debug)
        return .object(out)
    }

    // MARK: Only when it changes

    private func state() -> JSONValue {
        measure()
        let tc = McuToolchain.shared
        func date(_ d: Date?) -> JSONValue { d.map { .number(($0.timeIntervalSince1970 * 1000).rounded()) } ?? .null }
        func board(_ k: KnownBoard, _ p: McuPort?) -> JSONValue {
            var o: [String: JSONValue] = [
                "key": .string(k.key), "name": .string(k.name), "plugged": .bool(p != nil), "seen": p == nil ? date(k.lastSeen) : .null,
                "target": ["fqbn": .string(k.target.fqbn), "name": .string(McuTarget.name(of: k.target.fqbn)), "baud": .number(Double(k.target.baud)), "options": .object(k.target.options.mapValues(JSONValue.string)),
                           "cdc": .bool(McuTarget.nativeUSB.contains(k.target.fqbn.split(separator: ":").last.map(String.init) ?? ""))],
                "edited": .bool(k.edited == true && k.chip != nil), "program": JSONValue(k.lastProgram?.components(separatedBy: " (").first), "programAt": date(k.lastProgramAt),
            ]
            if let c = k.chip { o["chip"] = ["name": .string(c.chip + (c.crystal.isEmpty ? "" : " · " + c.crystal)), "memory": .string(c.memory), "mac": .string(c.mac)] }
            if let p {
                o["port"] = .string(p.path); o["usb"] = .string(String(format: "%04X:%04X", p.vendorID, p.productID))
                o["as"] = .string([p.vendor, p.product].filter { !$0.isEmpty }.joined(separator: " · "))
                o["esp"] = .bool(boards.guess(p).family == .esp32); o["reading"] = .bool(boards.identifying.contains(p.key)); o["problem"] = JSONValue(boards.identifyProblem[p.key])
            }
            return .object(o)
        }
        let plugged = boards.ports.compactMap { p in boards.board(p.key).map { board($0, p) } }
        let away = boards.known.filter { boards.port($0.key) == nil }.sorted { $0.lastSeen > $1.lastSeen }.prefix(12).map { board($0, nil) }
        let packages: [JSONValue] = McuPack.allCases.map { pack in
            let info = packs.platforms.first { $0.id == pack.core }
            return ["id": .string(pack.core), "name": .string(pack.title), "size": .string(pack.size), "installed": JSONValue(info?.installed ?? McuToolchain.installedVersion(pack)), "latest": JSONValue(info?.latest), "before": JSONValue(packs.previous("core:" + pack.core))]
        }
        return [
            "boards": .array(plugged), "away": .array(away), "choices": .array(McuTarget.choices.map { [.string($0.fqbn), .string($0.name)] }), "speeds": .array(McuTarget.speeds.map { .number(Double($0)) }),
            "cli": .bool(tc.cliInstalled), "esptool": .bool(McuToolchain.esptool != nil), "packs": .array(packages),
            "libraries": .array(packs.libraries.map { ["name": .string($0.name), "version": .string($0.version), "latest": JSONValue($0.latest), "about": .string(packs.reason($0.name) ?? $0.sentence), "before": JSONValue(packs.previous("lib:" + $0.name))] }),
            "updates": .array(packs.updates.map { ["kind": $0.kind == .platform ? "core" : "lib", "id": .string($0.id), "name": .string($0.name), "from": .string($0.from), "to": .string($0.to)] }),
            "checked": date(packs.state.lastCheck), "projects": .array(projects()), "notes": .array(Notes.names().map(JSONValue.string)),
            "size": .string(size), "spare": .string(spare), "idf": ["version": JSONValue(McuIDF.ready), "size": .string(McuIDF.size)],
        ]
    }

    private func projects() -> [JSONValue] {
        McuToolchain.projects().map { name -> (String, Date) in
            let v = try? McuToolchain.projectsDir.appendingPathComponent("\(name)/\(name).ino").resourceValues(forKeys: [.contentModificationDateKey])
            return (name, v?.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.map { ["name": .string($0.0), "changed": .number(($0.1.timeIntervalSince1970 * 1000).rounded())] }
    }

    /// How much it all takes: counted aside, every ten minutes at most, and after an installation.
    private func measure() {
        guard !sizing, McuToolchain.shared.busy == nil, Date().timeIntervalSince(sized) > 600 else { return }
        sizing = true
        let chips = Chips.used(by: boards.known)
        Task {
            func weigh(_ paths: [String]) async -> Int64 {
                paths.isEmpty ? 0 : await Program.run("/usr/bin/du", ["-sk"] + paths, timeout: 120).output.split(separator: "\n").compactMap { Int64($0.split(separator: "\t").first ?? "") }.reduce(0, +) * 1024
            }
            let all = await weigh([Folder.data.path, Folder.tools.path]), more = await weigh(Task.detached { Chips.spare(for: chips).map(\.path) }.value)
            if all > 0 { size = ByteCountFormatter.string(fromByteCount: all, countStyle: .file) }
            // Under 200 MB, not worth a question.
            spare = more > 200_000_000 ? ByteCountFormatter.string(fromByteCount: more, countStyle: .file) : ""
            sizing = false; sized = Date()
        }
    }

    // MARK: Its gestures

    private func say(_ r: ToolResult) { said = (said.id + 1, r.text, r.failed) }
    /// Long: the page follows it, it does not wait for it.
    private func long(_ body: @escaping @MainActor () async -> Void) { Task { await body(); sized = .distantPast } }

    private func act(_ what: String, _ a: JSONValue) async -> JSONValue? {
        func s(_ k: String) -> String { a[k]?.stringValue ?? "" }
        let on = s("key").nilIfEmpty ?? key ?? ""
        switch what {
        case "choose": boards.chosen = s("key"); if boards.port(s("key")) != nil { _ = work.open(s("key")) }
        case "open": _ = work.open(on)
        case "close": SerialSessions.shared.existing(on)?.close()
        case "clear": SerialSessions.shared.existing(on)?.clear()
        case "canRead": SerialSessions.shared.existing(on)?.nemekaCanRead = a["on"]?.boolValue ?? true
        case "send": if let m = work.open(on), m.isOpen, !s("line").isEmpty { m.send(String(s("line").prefix(2_000))) }
        case "reset": if let m = work.open(on), m.isOpen { await m.reset() }
        case "transcript": return .string(SerialSessions.shared.existing(on)?.transcript ?? "")
        case "target":
            guard var t = boards.board(on)?.target else { return nil }
            if let f = a["fqbn"]?.stringValue, f != t.fqbn { t.fqbn = f; t.options = [:] }
            if let b = a["baud"]?.intValue { t.baud = b }
            if let c = a["cdc"]?.boolValue { t.options["CDCOnBoot"] = c ? "cdc" : nil }
            if let e = a["erase"]?.boolValue { t.options["EraseFlash"] = e ? "all" : nil }
            boards.setTarget(on, t)
        case "detected": if let p = boards.port(on), let chip = boards.chip(on) { boards.setTarget(on, McuTarget.from(chip: chip, guess: boards.guess(p), port: p), edited: false) }
        case "identify": if let p = boards.port(on) { long { await self.boards.identify(p, force: true) } }
        case "forget": boards.forget(s("key"))
        case "build", "flash":
            guard !on.isEmpty else { say(.failure("Plug a board in first.")); return nil }
            let job = McuWork.Job(project: s("project"))
            long { self.say(what == "flash" ? await self.work.flash(on, job, listen: 4, asked: true) : await self.work.build(on, job).result) }
        case "install":
            // Clicked here, with its size beside the button: that click is the yes.
            let id = s("id"), version = a["version"]?.stringValue
            if s("kind") == "lib" { long { _ = await self.packs.install(library: id, version: version, reason: "Added by you") } } else if s("kind") == "cli" { long { _ = await McuToolchain.shared.installCLI(); await self.packs.refresh() } } else if s("kind") == "idf" { long { _ = await McuIDF.shared.install() } } else {
                long { _ = await self.work.installPack(McuPack.allCases.first { $0.core == id }, version: version) }
            }
        case "remove":
            let id = s("id")
            if s("kind") == "lib" { long { await self.packs.remove(library: id) } } else if s("kind") == "idf" { McuIDF.shared.remove(); sized = .distantPast } else { long { await self.packs.remove(platform: id) } }
        case "free":
            let chips = Chips.used(by: boards.known)
            long { self.spare = ""; _ = await McuToolchain.shared.working("Making room") { await Task.detached { Chips.free(for: chips) }.value; return Run(status: 0, output: "") } }
        case "updateAll": let list = packs.updates; long { await self.packs.updateAll(list) }
        case "later": packs.later(packs.updates)
        case "check": long { await self.packs.checkForUpdates() }
        case "versions": return .array((s("kind") == "lib" ? await packs.versions(library: s("id")) : await packs.versions(platform: s("id"))).prefix(60).map(JSONValue.string))
        case "search":
            let q = s("q").trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty, !q.hasPrefix("-") else { return [] }
            let r = await McuToolchain.shared.run(["lib", "search", q, "--format", "json"], timeout: 60)
            return .array(McuJSON.searchResults(r.output).prefix(20).map { ["name": .string($0.name), "latest": JSONValue($0.latest), "about": .string($0.sentence)] })
        case "note": return .string(Notes.use(name: s("name"), text: nil).text)
        case "code": return .string((try? String(contentsOf: McuToolchain.projectsDir.appendingPathComponent("\(McuBuildOutput.sketchName(s("project")))/\(McuBuildOutput.sketchName(s("project"))).ino"), encoding: .utf8)) ?? "")
        case "debug": McuDebugger.shared.start(on)
        case "pause": McuDebugger.shared.pause()
        case "continue": McuDebugger.shared.resume()
        case "endDebug": McuDebugger.shared.stop()
        default: break
        }
        return nil
    }
}
