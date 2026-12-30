import Foundation
import NemekaKit

/// THE CAMERAS, and what is known of each: its MaixPy, what was installed on it, the app it starts with.
final class MaixCameras {
    static let shared = MaixCameras()

    nonisolated struct Card: Codable, Equatable, Sendable {
        var info: MaixInfo?
        var apps: [App]?
        var startsWith: String?
        var seen: Date?
        /// The version of MaixPy before the last change, kept on the camera.
        var before: String?

        /// Another system: its card was flashed, nothing of what was on it is there any more.
        mutating func meet(_ now: MaixInfo) {
            if let info, !info.system.isEmpty, info.system != now.system { apps = nil; startsWith = nil; before = nil }
            info = now
        }
    }
    nonisolated struct App: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var project: String
        var title: String
        var about: String
        var version: String
        var installed: Date
    }
    nonisolated private struct File: Codable, Sendable {
        var hidden: Bool?
        var cards: [String: Card]?
    }

    /// Nemeka looks at the picture when it runs or checks a program. The person can turn it off.
    private(set) var nemekaSees = true
    private(set) var cards: [String: Card] = [:]
    private(set) var guide: MaixGuide?
    private(set) var devices: [Device] = []
    private var index: (version: String, index: MaixIndex)?
    private var live: [String: MaixCamera] = [:]

    static var url: URL { Folder.data.appendingPathComponent(".state/cameras.json") }

    init() {
        if let f = Store.load(File.self, from: Self.url) {
            nemekaSees = f.hidden != true
            cards = f.cards ?? [:]
        }
    }

    private func save() { Store.save(File(hidden: nemekaSees ? nil : true, cards: cards), to: Self.url) }

    func setSees(_ on: Bool) { nemekaSees = on; save() }

    // MARK: Which one

    /// The app says at each call which cameras are here, by which cable or network.
    func meet(_ list: [Device]?) { if let list { devices = list } }
    func device(_ host: String) -> Device? { devices.first { $0.host == host } }

    /// The one of the conversation, else the only one that is on.
    static func pick(_ wanted: String?, among devices: [Device]) -> Result<Device, MaixFailure> {
        let names = { (l: [Device]) in l.map(\.name).joined(separator: ", ") }
        let here = devices.filter(\.here), pool = here.isEmpty ? devices : here
        if let w = wanted?.trimmingCharacters(in: .whitespaces), !w.isEmpty {
            if let d = pool.first(where: { $0.name.localizedCaseInsensitiveContains(w) || $0.host.localizedCaseInsensitiveContains(w) }) { return .success(d) }
            if pool.count != 1 { return .failure(MaixFailure(message: "No camera “\(w)”. There is: \(names(pool)).")) }
        }
        let on = pool.filter(\.online)
        if on.count == 1 { return .success(on[0]) }
        if pool.count == 1 { return .success(pool[0]) }
        return .failure(MaixFailure(message: pool.isEmpty ? "No MaixCAM was found on USB or on this Wi-Fi. Ask the user to switch it on and plug it in, or to add it with Add a device."
                                                          : "Several cameras: \(names(on.isEmpty ? pool : on)). Name one in `camera`."))
    }

    func camera(_ host: String) -> MaixCamera {
        if let c = live[host] { return c }
        let c = MaixCamera(host: host)
        live[host] = c
        return c
    }
    func existing(_ host: String) -> MaixCamera? { live[host] }
    func hangUp() { for c in live.values { c.hangUp() } }

    func card(_ host: String) -> Card { cards[host] ?? Card() }
    func change(_ host: String, _ edit: (inout Card) -> Void) {
        var c = card(host)
        edit(&c)
        guard c != cards[host] else { return }
        cards[host] = c
        save()
    }
    func note(_ info: MaixInfo, for host: String) { change(host) { $0.meet(info); $0.seen = Date() } }

    // MARK: Its guide

    func knows(_ version: String) -> Bool {
        if guide?.maixpy == version { return true }
        guard let g = MaixGuide.load(version) else { return false }
        guide = g
        return true
    }
    func learned(_ g: MaixGuide) { guide = g }

    func guide(for host: String?) -> MaixGuide? {
        if let v = host.flatMap({ card($0).info?.maixpy }), knows(v) { return guide }
        if guide == nil { guide = MaixGuide.newest() }
        return guide
    }

    func search(_ query: String, host: String?) async -> String? {
        guard let g = guide(for: host) else { return nil }
        if index?.version != g.maixpy { index = (g.maixpy, await Task.detached { MaixIndex(g.modules) }.value) }
        return index?.index.search(query)
    }

    // MARK: Programs

    /// Runs a project as it is: the page, and `run` without `code`.
    func launch(_ project: String, on host: String) async -> MaixFailure? {
        guard let code = MaixProjects.code(project) else { return MaixFailure(message: "\(project) is no longer among the projects.") }
        guard !MaixGuard.readsWifiPassword(MaixProjects.everything(project)) else { return MaixFailure(message: "This program reads the camera's Wi-Fi password, so it is not run.") }
        var zip: Data?
        if MaixProjects.files(MaixProjects.project(project)).count > 1 {
            switch await MaixProjects.archive(project) {
            case .failure(let no): return no
            case .success(let z): zip = z
            }
        }
        return await camera(host).run(project, code: code, archive: zip)
    }

    // MARK: The apps on its menu

    private func settle(_ host: String, _ program: String) async -> Result<MaixApps.Listing, MaixFailure> {
        switch await camera(host).question(program, within: 15) {
        case .failure(let no): return .failure(no)
        case .success(let text):
            guard let l = MaixApps.read(text) else { return .failure(MaixFailure(message: "\(camera(host).name) did not say what is installed.")) }
            change(host) { c in
                c.apps = (c.apps ?? []).filter { a in l.apps.contains { $0.id == a.id } }
                c.startsWith = l.startsWith.isEmpty ? nil : l.startsWith
            }
            return .success(l)
        }
    }

    func listApps(_ host: String) async -> Result<MaixApps.Listing, MaixFailure> { await settle(host, MaixApps.list) }
    func start(_ host: String, with id: String?) async -> Result<MaixApps.Listing, MaixFailure> {
        let r = await settle(host, MaixApps.start(with: id ?? ""))
        if let id, case .success(let l) = r, l.startsWith != id { return .failure(MaixFailure(message: "That app is no longer on \(camera(host).name). Install it again first.")) }
        return r
    }
    func uninstall(_ host: String, _ id: String) async -> Result<MaixApps.Listing, MaixFailure> { await settle(host, MaixApps.uninstall(id)) }

    func install(_ project: String, on host: String, startup: Bool = false) async -> Result<App, MaixFailure> {
        var sheet = MaixProjects.sheet(project)
        let id = MaixProjects.appID(project), title = sheet.title ?? MaixProjects.readable(project), about = sheet.about ?? ""
        let version = MaixProjects.next(sheet.version)
        guard MaixProjects.code(project) != nil else { return .failure(MaixFailure(message: "There is no program called \(project).")) }
        guard let icon = MaixProjects.icon(title) else { return .failure(MaixFailure(message: "The icon could not be drawn.")) }
        let files = MaixProjects.files(MaixProjects.project(project)) + [MaixProjects.iconName]
        let yaml = MaixProjects.appYAML(id: id, title: title, about: about, version: version, files: files)
        switch await MaixProjects.archive(project, adding: ["app.yaml": Data(yaml.utf8), MaixProjects.iconName: icon]) {
        case .failure(let no): return .failure(no)
        case .success(let zip):
            let c = camera(host)
            if let no = await c.install(zip) { return .failure(no) }
            sheet.version = version
            MaixProjects.save(sheet, project)
            let app = App(id: id, project: project, title: title, about: about, version: version, installed: Date())
            change(host) { $0.apps = [app] + ($0.apps ?? []).filter { $0.id != id } }
            Log.info("MaixCAM: \(title) \(version) installed on \(c.name) (\(zip.count / 1024) KB).")
            if startup, case .failure(let no) = await start(host, with: id) {
                return .failure(MaixFailure(message: "\(title) is installed, but it could not be set to start with the camera: \(no.message)"))
            }
            return .success(app)
        }
    }
}

/// SMALL PROGRAMS THE CAMERA ANSWERS: what is on its menu, what it starts with, removing an app.
nonisolated enum MaixApps {
    struct Installed: Codable, Equatable, Sendable { var id: String; var name: String; var version: String }
    struct Listing: Codable, Equatable, Sendable { var apps: [Installed]; var startsWith: String }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ") + "\""
    }

    static let list = """
        import configparser, json, os
        c = configparser.ConfigParser(interpolation=None, strict=False)
        c.read("/maixapp/apps/app.info", encoding="utf-8")
        p = "/maixapp/auto_start.txt"
        start = open(p).read().strip() if os.path.exists(p) else ""
        print("NEMEKA-APPS " + json.dumps({"apps": [{"id": s, "name": c[s].get("name", s), "version": c[s].get("version", "")} for s in c.sections() if s != "basic"], "startsWith": start}))
        """

    static func start(with id: String) -> String {
        """
        import os
        p, app = "/maixapp/auto_start.txt", \(quoted(id))
        if app and os.path.isdir("/maixapp/apps/" + app):
            open(p, "w").write(app)
        elif not app and os.path.exists(p):
            os.remove(p)
        os.sync()
        """ + "\n" + list
    }

    static func uninstall(_ id: String) -> String {
        """
        import os, subprocess
        p, app = "/maixapp/auto_start.txt", \(quoted(id))
        subprocess.run(["app_store_cli", "uninstall", app], capture_output=True)
        if os.path.exists(p) and open(p).read().strip() == app:
            os.remove(p)
        os.sync()
        """ + "\n" + list
    }

    static func read(_ output: String) -> Listing? {
        for line in output.components(separatedBy: "\n") where line.hasPrefix("NEMEKA-APPS ") {
            return try? JSONDecoder().decode(Listing.self, from: Data(line.dropFirst(12).utf8))
        }
        return nil
    }
}

/// MAIXPY ITSELF: the last version for this camera, and the way back. The version it has is kept on the camera first,
/// and put back if the new one does not open.
final class MaixUpdates {
    static let shared = MaixUpdates()

    nonisolated struct Release: Equatable, Sendable {
        var version: String
        var url: URL
        var device: String
    }

    private var found: [String: Release] = [:]
    private(set) var known = false
    private(set) var step = ""
    private var asked: (at: Date, device: String)?

    func newer(than info: MaixInfo?) -> Release? {
        guard let info, let r = found[info.device], info.maixpy.compare(r.version, options: .numeric) == .orderedAscending else { return nil }
        return r
    }

    /// Once a day, when the page shows it.
    func check(_ info: MaixInfo?) async {
        guard let info else { return }
        if let asked, asked.device == info.device, Date().timeIntervalSince(asked.at) < 86_400 { return }
        asked = (Date(), info.device)
        let r = await Program.run("/usr/bin/curl", ["-fsSL", "-H", "Accept: application/vnd.github+json", "https://api.github.com/repos/sipeed/MaixPy/releases?per_page=20"], timeout: 20)
        guard r.status == 0 else { return }
        known = true
        found[info.device] = Self.latest(in: Data(r.output.utf8), for: info.device)
    }

    nonisolated static func latest(in data: Data, for device: String) -> Release? {
        struct Wire: Decodable { struct Asset: Decodable { var name: String; var browser_download_url: String }; var tag_name: String; var prerelease: Bool?; var assets: [Asset] }
        guard let list = try? JSONDecoder().decode([Wire].self, from: data) else { return nil }
        let two = device.lowercased().hasPrefix("maixcam2")
        let all = list.filter { $0.prerelease != true }.compactMap { r -> Release? in
            let v = r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name
            guard v.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil,
                  let a = r.assets.first(where: { $0.name.lowercased().hasPrefix("maixpy-\(v)-") && $0.name.hasSuffix(two ? "_aarch64.whl" : "-py3-none-any.whl") }),
                  let url = URL(string: a.browser_download_url), url.host() == "github.com" else { return nil }
            return Release(version: v, url: url, device: device)
        }
        return all.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
    }

    nonisolated static func program(wheel: String?, back: String?, site: String = "") -> String {
        """
        import glob, json, os, shutil, subprocess, sys, tarfile
        SITE, WHEEL, BACK = \(MaixApps.quoted(site)), \(MaixApps.quoted(wheel ?? "")), \(MaixApps.quoted(back ?? ""))
        import maix
        real = os.path.dirname(os.path.dirname(maix.__file__))
        SITE = SITE or real
        KEEP = "/root/nemeka-maixpy" + ("" if SITE == real else "-trial")
        os.makedirs(KEEP, exist_ok=True)
        env = dict(os.environ, PYTHONPATH=SITE, PYTHONDONTWRITEBYTECODE="1")

        def parts():
            return [p for p in [os.path.join(SITE, "maix")] + glob.glob(os.path.join(SITE, "[Mm]aix[Pp]y-*.dist-info")) if os.path.exists(p)]

        def version():
            r = subprocess.run([sys.executable, "-c", "import maix; from maix import image, display, camera, nn, app, time; print('V', maix.__version__)"],
                               capture_output=True, text=True, env=env, cwd="/", timeout=60)
            said = [l for l in r.stdout.splitlines() if l.startswith("V ")]
            return said[-1][2:] if said else ""

        def put_back(v):
            for p in parts():
                shutil.rmtree(p)
            with tarfile.open(os.path.join(KEEP, v + ".tar")) as t:
                t.extractall(SITE)

        old, problem = version(), ""
        if BACK:
            if os.path.exists(os.path.join(KEEP, BACK + ".tar")):
                put_back(BACK)
            else:
                problem = "the version kept on the camera is gone"
        else:
            half = os.path.join(KEEP, old + ".tar.part")
            with tarfile.open(half, "w") as t:
                for p in parts():
                    t.add(p, os.path.basename(p))
            os.replace(half, os.path.join(KEEP, old + ".tar"))
            r = subprocess.run([sys.executable, "-m", "pip", "install", "--no-deps", "--upgrade", "--force-reinstall", "--no-cache-dir", "--target", SITE, WHEEL],
                               capture_output=True, text=True, timeout=240)
            if r.returncode != 0:
                problem = (r.stderr.strip().splitlines() or ["pip failed"])[-1]
            elif not version():
                problem = "the new version does not open on this camera"
            if problem:
                put_back(old)
            else:
                mine = "-" + os.path.basename(WHEEL).split("-")[1] + ".dist-info"
                for p in parts()[1:]:
                    if not p.endswith(mine):
                        shutil.rmtree(p)
        os.sync()
        print("NEMEKA-MAIXPY " + json.dumps({"before": old, "now": version(), "problem": problem}))
        """
    }

    nonisolated struct Outcome: Codable, Equatable, Sendable { var before: String; var now: String; var problem: String }
    nonisolated static func read(_ output: String) -> Outcome? {
        for line in output.components(separatedBy: "\n") where line.hasPrefix("NEMEKA-MAIXPY ") { return try? JSONDecoder().decode(Outcome.self, from: Data(line.dropFirst(14).utf8)) }
        return nil
    }

    func install(_ host: String) async -> MaixFailure? {
        guard let r = newer(than: MaixCameras.shared.card(host).info) else { return MaixFailure(message: "It already has the last version.") }
        step = "Installing \(r.version)…"
        return await run(Self.program(wheel: r.url.absoluteString, back: nil), host) { $0.before }
    }
    func goBack(_ host: String) async -> MaixFailure? {
        guard let old = MaixCameras.shared.card(host).before else { return MaixFailure(message: "There is no version to go back to.") }
        step = "Going back to \(old)…"
        return await run(Self.program(wheel: nil, back: old), host) { _ in nil }
    }

    private func run(_ program: String, _ host: String, keep: (Outcome) -> String?) async -> MaixFailure? {
        let store = MaixCameras.shared, camera = store.camera(host)
        defer { step = ""; camera.leave() }
        switch await camera.question(program, within: 300) {
        case .failure(let no): return no
        case .success(let text):
            guard let o = Self.read(text) else { return MaixFailure(message: "\(camera.name) did not say how it went. Restart it, then look at its version here.") }
            Log.info("MaixCAM: MaixPy \(o.before) → \(o.now) on \(camera.name)\(o.problem.isEmpty ? "" : ": \(o.problem)").")
            store.change(host) { c in
                if !o.now.isEmpty { c.info?.maixpy = o.now }
                if o.problem.isEmpty { c.before = keep(o) }
            }
            return o.problem.isEmpty ? nil : MaixFailure(message: "MaixPy was not changed: \(o.problem). \(camera.name) still has \(o.now).")
        }
    }
}
