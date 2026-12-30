import Foundation
import NemekaKit

/// WHAT THE PAGE SHOWS, AND ITS GESTURES. It asks several times a second while a program runs: it says what it already has, and only gets the rest.
final class Page {
    static let shared = Page()
    private var store: MaixCameras { .shared }
    private var chosen: String?
    private var busy: String?
    /// The end of the last gesture made here.
    private var said: (id: Int, text: String, failed: Bool) = (0, "", false)

    private var host: String? {
        if let chosen, store.device(chosen) != nil { return chosen }
        let running = store.devices.first { store.existing($0.host)?.phase == .running }
        return (running ?? store.devices.first { $0.here } ?? store.devices.first { $0.online } ?? store.devices.first)?.host
    }

    func answer(_ a: JSONValue) async -> ToolResult {
        var out: [String: JSONValue] = [:]
        if let what = a["do"]?.stringValue, let reply = await act(what, a) { out["answer"] = reply }
        let state = state()
        let rev = String(state.text.hashValue)
        out["rev"] = .string(rev)
        if a["seen"]?.stringValue != rev { out["state"] = state }
        out["live"] = live(a)
        return .ok("", data: .object(out))
    }

    // MARK: Several times a second

    private func live(_ a: JSONValue) -> JSONValue {
        var out: [String: JSONValue] = ["busy": JSONValue(busy), "said": ["id": .number(Double(said.id)), "text": .string(said.text), "failed": .bool(said.failed)], "camera": JSONValue(host), "step": .string(MaixUpdates.shared.step)]
        guard let host, let c = store.existing(host) else { return .object(out) }
        switch c.phase {
        case .idle: out["phase"] = "idle"
        case .connecting: out["phase"] = "connecting"
        case .asking: out["phase"] = "asking"
        case .ready: out["phase"] = "ready"
        case .running: out["phase"] = "running"
        case .installing(let n): out["phase"] = "installing"; out["done"] = .number(Double(n))
        }
        out["program"] = .string(c.program); out["title"] = .string(c.program.isEmpty ? "" : MaixProjects.title(c.program)); out["rate"] = .number(c.perSecond); out["problem"] = JSONValue(c.problem)
        if c.phase != .running, let e = c.ending { out["end"] = e.stopped ? "stopped" : e.code == 0 ? "itself" : e.code == -1 ? "cut" : "error" }
        // Another program, or lines dropped since: the page starts again.
        let same = a["camera"]?.stringValue == host && a["program"]?.stringValue == c.program, since = a["since"]?.intValue ?? 0
        let fresh = !same || (c.lines.first.map { since < $0.id - 1 } ?? (since != 0)) || since > (c.lines.last?.id ?? since)
        let new = fresh ? c.lines : c.lines.filter { $0.id > since }
        out["lines"] = .array(new.map { .string($0.text) }); out["fresh"] = .bool(fresh); out["next"] = .number(Double(c.lines.last?.id ?? 0))
        if a["looks"]?.boolValue == true, let shot = c.seen(), fresh || shot.number != (a["shot"]?.intValue ?? 0) {
            out["shot"] = .number(Double(shot.number)); out["picture"] = .string(shot.jpeg.base64EncodedString())
        }
        return .object(out)
    }

    // MARK: Only when it changes

    private func state() -> JSONValue {
        let card = host.map { store.card($0) } ?? MaixCameras.Card(), new = MaixUpdates.shared.newer(than: card.info)
        if let i = card.info { Task { await MaixUpdates.shared.check(i) } }
        return [
            "cameras": .array(store.devices.map { ["host": .string($0.host), "name": .string($0.name), "on": .bool($0.online), "place": .string($0.place), "here": .bool($0.here)] }),
            "sees": .bool(store.nemekaSees),
            "model": JSONValue(card.info?.model), "system": JSONValue(card.info?.system), "maixpy": JSONValue(card.info?.maixpy),
            "newer": JSONValue(new?.version), "known": .bool(MaixUpdates.shared.known), "before": JSONValue(card.before),
            "guide": .bool(card.info.map { store.guide?.maixpy == $0.maixpy || MaixGuide.exists($0.maixpy) } ?? false),
            "apps": .array((card.apps ?? []).map { ["id": .string($0.id), "title": .string($0.title), "about": .string($0.about), "version": .string($0.version), "starts": .bool(card.startsWith == $0.id)] }),
            "projects": .array(projects(card)),
        ]
    }

    private func projects(_ card: MaixCameras.Card) -> [JSONValue] {
        let fm = FileManager.default
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return MaixProjects.names().map { n -> (String, Date) in (n, date(MaixProjects.project(n).appendingPathComponent("main.py"))) }.sorted { $0.1 > $1.1 }.map { n, at in
            let s = MaixProjects.sheet(n), picture = MaixProjects.project(n).appendingPathComponent(MaixProjects.pictureName)
            return ["name": .string(n), "title": .string(s.title ?? MaixProjects.readable(n)), "about": .string(s.about ?? ""), "changed": .number((at.timeIntervalSince1970 * 1000).rounded()),
                    "picture": fm.fileExists(atPath: picture.path) ? .number((date(picture).timeIntervalSince1970 * 1000).rounded()) : .null,
                    "installed": .bool(card.apps?.contains { $0.project == n } == true)]
        }
    }

    // MARK: Its gestures

    /// Long: the page follows it, it does not wait for it. One at a time.
    private func long(_ label: String, _ body: @escaping @MainActor () async -> MaixFailure?) {
        guard busy == nil else { return say("One moment: \(busy ?? "").", failed: true) }
        busy = label
        Task {
            let no = await body()
            busy = nil
            if let no { say(no.message, failed: true) }
        }
    }
    private func say(_ text: String, failed: Bool) { said = (said.id + 1, text, failed) }
    private func only<T>(_ r: Result<T, MaixFailure>) -> MaixFailure? { if case .failure(let no) = r { no } else { nil } }

    private func act(_ what: String, _ a: JSONValue) async -> JSONValue? {
        func s(_ k: String) -> String { a[k]?.stringValue ?? "" }
        if what == "choose" { chosen = s("host"); return nil }
        if what == "sees" { store.setSees(a["on"]?.boolValue ?? true); return nil }
        if what == "code" { return JSONValue(MaixProjects.code(MaixProjects.slug(s("project")))) }
        guard let host else { say("Switch your MaixCAM on, and plug it in or put it on this Wi-Fi.", failed: true); return nil }
        let c = store.camera(host), project = MaixProjects.slug(s("project"))
        switch what {
        case "run":
            // Clicked here: what it touches was asked when it was written, or is shown beside its code.
            let name = project.isEmpty ? c.program : project
            long("Starting \(MaixProjects.title(name))") { await self.store.launch(name, on: host) }
        case "stop": Task { await c.stop() }
        case "leave": c.leave()
        case "install":
            long("Installing \(MaixProjects.title(project))") { let r = self.only(await self.store.install(project, on: host)); c.leave(); return r }
        case "startup":
            let id = a["on"]?.boolValue == true ? s("id") : nil
            long("Changing what it starts with") { let r = self.only(await self.store.start(host, with: id)); c.leave(); return r }
        case "uninstall": long("Removing it") { let r = self.only(await self.store.uninstall(host, s("id"))); c.leave(); return r }
        case "update": long("Updating MaixPy") { await MaixUpdates.shared.install(host) }
        case "back": long("Going back") { await MaixUpdates.shared.goBack(host) }
        case "guide": long("Reading the guide on the camera") { await c.learnNow() }
        default: break
        }
        return nil
    }
}
