import Foundation
import NemekaKit

/// WHAT NEMEKA CAN DO WITH IT.
public enum MaixCAM {
    public static let version = "1.0.0"
    private static var store: MaixCameras { .shared }

    public static func run() -> Never {
        Plugin.shared.atExit = { MaixCameras.shared.hangUp() }
        Plugin.shared.start("MaixCAM", version: version, tools: tools)
    }

    private static func text(_ what: String) -> JSONValue { ["type": "string", "description": .string(what)] }
    private static func number(_ what: String) -> JSONValue { ["type": "number", "description": .string(what)] }
    private static func flag(_ what: String) -> JSONValue { ["type": "boolean", "description": .string(what)] }
    private static let which = text("Only when there are several cameras: which one.")
    private static let check = text("What to verify in the picture.")

    /// The camera, then the gesture.
    private static func on(_ a: JSONValue, _ body: @MainActor (MaixCamera) async -> ToolResult) async -> ToolResult {
        store.meet(Call.current?.devices)
        switch MaixCameras.pick(a["camera"]?.stringValue, among: store.devices) {
        case .failure(let no): return .failure(no.message)
        case .success(let d): return await body(store.camera(d.host))
        }
    }

    static let tools: [Tool] = [
        Tool("run", """
            Write a MaixPy program (Python 3, `from maix import ...`), send it to the user's MaixCAM and start it; the previous one stops. Comes back after `seconds` with what it printed, \
            its error if it failed, how many images a second it shows, and the PICTURE ON ITS SCREEN. It keeps running, live on the plugin's page, until the next `run` or `stop`. \
            Without `code` it runs the project as it is on this Mac.
            """, fields: [
                "name": text("The project, e.g. count-cups. The same name to change the same program."), "code": text("The whole main.py. Leave it out to run the project as it is."),
                "note": text("What this version does or changes, one short line in the user's language."), "seconds": number("How long to watch before answering, 1 to 60 (default 6)."), "check": check, "camera": which,
            ]) { a in await on(a) { await start(a, $0) } },
        Tool("look", "The picture on the camera's screen now, and what the program printed since the last look.",
             fields: ["seconds": number("Watch for this long first, up to 60."), "check": check, "camera": which], mark: .look) { a in
            await on(a) { c in
                let seconds = min(60, max(0, a["seconds"]?.doubleValue ?? 0))
                if seconds > 0 { await c.watch { await c.listen(seconds) } }
                return await report(c, check: a["check"]?.stringValue, ran: false)
            }
        },
        Tool("guide", "The MaixPy reference, read from this very camera, in its own version. Several names or words at once: “camera.Camera image.draw_string nn.YOLO11.detect”. Look up every class and method you are not sure of BEFORE the first run, in one call.",
             fields: ["query": text("Names or words, several at once.")], needs: ["query"], mark: .look) { a in await guide(a["query"]?.stringValue ?? "") },
        Tool("stop", "Stop the program that runs on the camera.", fields: ["camera": which], mark: .look) { a in
            await on(a) { c in
                guard c.phase == .running else { return .ok("Nothing is running on \(c.name).") }
                await c.stop()
                return .ok("\(c.program) is stopped. \(c.name) goes back to its own menu in three minutes.")
            }
        },
        Tool("install", "Make a project an app on the camera's menu: it then works without this Mac. The user is asked. Offer it once the program works.", fields: [
            "name": text("The project."), "title": text("Its name on the camera's menu."), "about": text("What it does, one sentence."), "startup": flag("true to start it each time the camera is switched on."), "camera": which,
        ]) { a in await on(a) { await install(a, $0) } },
        Tool("apps", "What is on the camera's menu, and the app it starts with.", fields: ["camera": which], mark: .look) { a in await on(a) { listing(await store.listApps($0.host), $0, "") } },
        Tool("startup", "Choose the app that starts when the camera is switched on, among those installed from here. Without `name`: none.", fields: ["name": text("The project of that app."), "camera": which]) { a in
            await on(a) { c in
                let id = a["name"]?.stringValue.map { MaixProjects.appID(MaixProjects.slug($0)) }.flatMap { $0 == "app_" ? nil : $0 }
                if let id, !(store.card(c.host).apps ?? []).contains(where: { $0.id == id }) { return .failure("Only an app installed from here can start with the camera: \(installed(c.host)).") }
                return listing(await store.start(c.host, with: id), c, id.map { "\($0) now starts with \(c.name). " } ?? "No app starts with \(c.name) any more. ")
            }
        },
        Tool("uninstall", "Remove an app that was installed from here. The user is asked.", fields: ["name": text("Its project or its title."), "camera": which], needs: ["name"], mark: .delete) { a in await on(a) { await uninstall(a, $0) } },
        Tool("page", "The page of the plugin.", fields: ["do": text("A gesture of the page.")], page: true) { a in
            store.meet(Call.current?.devices)
            return await Page.shared.answer(a)
        },
    ]

    // MARK: Run

    /// What the person already let a program touch, on this camera.
    private static var agreed: [String: Set<String>] = [:]
    nonisolated static let noWifiPassword = "Not done: that file of the camera holds the Wi-Fi password, and no program reads it. The user joins a network on the camera itself, in its Settings."

    private static func start(_ a: JSONValue, _ camera: MaixCamera) async -> ToolResult {
        let given = a["code"]?.stringValue.map(unfenced)
        var slug = MaixProjects.slug(a["name"]?.stringValue ?? "")
        if slug.isEmpty { slug = given == nil ? MaixProjects.slug(camera.program) : "program" }
        if let given, !given.isEmpty {
            if MaixGuard.readsWifiPassword(given) { return .failure(noWifiPassword) }
            if let no = MaixProjects.write(given, slug) { return .failure("The program could not be written on this Mac: \(no)") }
        }
        guard !slug.isEmpty, let code = MaixProjects.code(slug) else {
            let names = MaixProjects.names()
            return .failure("There is no program “\(slug)”. Give its whole text in `code`." + (names.isEmpty ? "" : " There are: \(names.suffix(20).joined(separator: ", "))."))
        }
        let everything = MaixProjects.everything(slug)
        if MaixGuard.readsWifiPassword(everything) { return .failure(noWifiPassword) }
        let touches = MaixGuard.touches(everything), about = camera.host + "/" + slug
        if !touches.isEmpty, !agreed[about, default: []].isSuperset(of: touches) {
            guard await Plugin.shared.confirm("Run “\(slug)” on \(camera.name)?", facts: touches, details: code, verb: "Run", always: touches.count > 1 || !touches[0].contains("system commands")) else {
                return .failure("The user did not let this program run: \(touches.joined(separator: " ")) Write it without that, or ask them what they prefer.")
            }
            agreed[about, default: []].formUnion(touches)
        }
        let note = (a["note"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var sheet = MaixProjects.sheet(slug)
        if sheet.about == nil, !note.isEmpty { sheet.about = String(note.prefix(160)); MaixProjects.save(sheet, slug) }
        let seconds = min(60, max(1, a["seconds"]?.doubleValue ?? 6))
        var no: MaixFailure?
        Call.say("Starting \(slug) on \(camera.name)…")
        await camera.watch {
            no = await store.launch(slug, on: camera.host)
            if no == nil { await camera.listen(seconds) }
        }
        if let no {
            var r = ToolResult.failure(no.message)
            r.card = Card(key: slug, title: MaixProjects.title(slug), detail: "on \(camera.name)", step: note, stepDetail: no.message, failed: true)
            return r
        }
        var r = await report(camera, check: a["check"]?.stringValue, ran: true)
        r.card = Card(key: slug, title: MaixProjects.title(slug), detail: "on \(camera.name)" + (!r.failed && camera.perSecond > 0 ? " · \(Int(camera.perSecond)) images a second" : ""),
                      step: note, stepDetail: r.failed ? lastError(camera) : "", failed: r.failed)
        return r
    }

    nonisolated static func unfenced(_ code: String) -> String {
        let t = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("```"), let first = t.firstIndex(of: "\n") else { return code }
        var body = String(t[t.index(after: first)...])
        if body.hasSuffix("```") { body = String(body.dropLast(3)) }
        return body
    }

    private static func lastError(_ c: MaixCamera) -> String {
        c.lines.last { $0.text.range(of: #"^\w*(Error|Exception|Interrupt)\b"#, options: .regularExpression) != nil }.map { String($0.text.prefix(160)) } ?? ""
    }

    // MARK: What it does now

    private static func report(_ c: MaixCamera, check: String?, ran: Bool) async -> ToolResult {
        guard !c.program.isEmpty else { return .failure("Nothing has run on \(c.name) in this session. Start a program with `run`.") }
        let shot = store.nemekaSees ? await c.photo(within: 2.5) : nil
        var head: String
        var failed = false
        switch (c.phase, c.ending) {
        case (.running, _): head = "\(c.program) is running on \(c.name)" + (c.perSecond > 0 ? ", \(Int(c.perSecond)) images a second." : ".")
        case (_, let e?) where e.stopped: head = "\(c.program) was stopped."
        case (_, let e?) where e.code == 0: head = "\(c.program) ended by itself after \(time(e.seconds))."
        case (_, let e?):
            failed = ran
            head = e.code == -1 ? (c.problem ?? "\(c.name) hung up.") : "\(c.program) stopped on an error after \(time(e.seconds)) (exit code \(e.code))."
        default: head = "\(c.program) is not running."
        }
        let said = c.unread()
        head += said.isEmpty ? "\nIt printed nothing\(ran ? "" : " new")." : "\nIt printed:\n" + cap(said)
        if failed, let g = store.guide(for: c.host), let help = await help(said, g) { head += "\n\nFrom the guide of MaixPy \(g.maixpy), on this camera:\n" + help }
        guard store.nemekaSees else {
            return ToolResult(text: head + "\nThe user turned “Nemeka sees” off: you do not get the picture. Go by what the program prints, or ask them what the screen shows.", failed: failed)
        }
        guard let shot else { return ToolResult(text: head + (failed ? "" : "\nIt showed no picture: nothing went through disp.show(img)."), failed: failed) }
        try? shot.write(to: MaixProjects.project(MaixProjects.slug(c.program)).appendingPathComponent(MaixProjects.pictureName), options: .atomic)
        // The app shows the picture to the model, or says it in words to one that cannot see.
        let look = check?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300) ?? ""
        return ToolResult(text: head + "\nThe picture on its screen is attached: compare it with what was asked, point by point (exact texts, boxes and labels, colours, anything cut off, overlapping, misplaced or missing)." + (look.isEmpty ? "" : " Check this in it: \(look)"),
                          failed: failed, pictures: [Picture(data: shot)])
    }

    nonisolated static func time(_ s: Double) -> String { s < 10 ? String(format: "%.1f s", s) : "\(Int(s)) s" }

    nonisolated static func cap(_ lines: [String]) -> String {
        let most = 60
        let kept = lines.count <= most ? lines : lines.prefix(15) + ["(\(lines.count - most) lines left out)"] + lines.suffix(most - 15)
        let text = kept.joined(separator: "\n")
        return text.count > 6_000 ? "(cut)\n" + text.suffix(6_000) : text
    }

    /// A name that does not exist: the closest ones, from the guide.
    nonisolated static func help(_ said: [String], _ guide: MaixGuide) async -> String? {
        guard let line = said.last(where: { $0.contains("has no attribute") || $0.contains("cannot import name") }) else { return nil }
        return await Task.detached { MaixIndex(guide.modules).instead(line) }.value
    }

    private static func guide(_ query: String) async -> ToolResult {
        store.meet(Call.current?.devices)
        guard !query.isEmpty else { return .failure("Say what to look up in `query`: names (camera.Camera nn.YOLO11) or words (draw text).") }
        let host = { if case .success(let d) = MaixCameras.pick(nil, among: store.devices) { d.host } else { nil as String? } }()
        if store.guide(for: host) == nil {
            guard let host else { return .failure("The guide is read from the camera the first time, and no MaixCAM answers.") }
            Call.say("Reading the guide on the camera…")
            if let no = await store.camera(host).learnNow() { return .failure(no.message) }
        }
        let g = store.guide(for: host)
        guard let found = await store.search(query, host: host), !found.isEmpty else {
            return .failure("Nothing in MaixPy \(g?.maixpy ?? "") for “\(query)”. Try a module (camera, display, image, nn, touchscreen, audio, peripheral, network) or another word.")
        }
        let models = g?.models.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") ?? ""
        return .ok("MaixPy \(g?.maixpy ?? ""), from the camera." + (models.isEmpty ? "" : " Models already on it, in /root/models: \(models).") + "\n" + found)
    }

    // MARK: Apps

    private static func installed(_ host: String) -> String {
        let apps = store.card(host).apps ?? []
        return apps.isEmpty ? "it has none" : "it has " + apps.map(\.project).joined(separator: ", ")
    }

    private static func listing(_ r: Result<MaixApps.Listing, MaixFailure>, _ camera: MaixCamera, _ first: String) -> ToolResult {
        switch r {
        case .failure(let no): return .failure(no.message)
        case .success(let l):
            let mine = Set((store.card(camera.host).apps ?? []).map(\.id))
            return .ok(first + "On \(camera.name): " + l.apps.map { "\($0.name) (\($0.id) \($0.version)\(mine.contains($0.id) ? ", installed from here" : "")\(l.startsWith == $0.id ? ", starts with the camera" : ""))" }.joined(separator: "; ") + ".")
        }
    }

    private static func install(_ a: JSONValue, _ camera: MaixCamera) async -> ToolResult {
        let slug = MaixProjects.slug(a["name"]?.stringValue ?? camera.program)
        guard !slug.isEmpty, let code = MaixProjects.code(slug) else { return .failure("There is no program “\(slug)” to install. Run it first.") }
        let everything = MaixProjects.everything(slug)
        if MaixGuard.readsWifiPassword(everything) { return .failure(noWifiPassword) }
        var sheet = MaixProjects.sheet(slug)
        if let t = a["title"]?.stringValue, !t.isEmpty { sheet.title = String(t.prefix(40)) }
        if let t = a["about"]?.stringValue, !t.isEmpty { sheet.about = String(t.prefix(160)) }
        MaixProjects.save(sheet, slug)
        let title = sheet.title ?? MaixProjects.readable(slug), startup = a["startup"]?.boolValue ?? false, touches = MaixGuard.touches(everything)
        guard await Plugin.shared.confirm("Install “\(title)” on \(camera.name)?",
                                          facts: touches + ["It becomes an app on the camera's menu and works without this Mac."] + (startup ? ["It starts by itself each time the camera is switched on."] : []) + ["You can remove it from the plugin's page."],
                                          details: code, verb: "Install", always: !touches.isEmpty) else { return .failure("The user did not want it installed. The program stays as it is.") }
        Call.say("Installing \(title) on \(camera.name)…")
        switch await store.install(slug, on: camera.host, startup: startup) {
        case .failure(let no): return .failure(no.message)
        case .success(let app):
            camera.leave()
            return .ok("\(app.title) \(app.version) is on \(camera.name)'s menu and works without this Mac\(startup ? "; it starts when the camera is switched on" : ""). The camera is back on its menu, where the user can open it. They can remove it from the plugin's page.")
        }
    }

    private static func uninstall(_ a: JSONValue, _ camera: MaixCamera) async -> ToolResult {
        let wanted = MaixProjects.slug(a["name"]?.stringValue ?? "")
        guard let app = (store.card(camera.host).apps ?? []).first(where: { $0.project == wanted || $0.id == MaixProjects.appID(wanted) || MaixProjects.slug($0.title) == wanted }) else {
            return .failure("Only the apps installed from here can be removed: \(installed(camera.host)). The user removes the others on the camera itself.")
        }
        guard await Plugin.shared.confirm("Remove “\(app.title)” from \(camera.name)?", facts: ["The app leaves the camera's menu.", "Its program stays on this Mac."], verb: "Remove", always: true) else { return .failure("The user kept \(app.title) on the camera.") }
        let r = listing(await store.uninstall(camera.host, app.id), camera, "\(app.title) is removed. ")
        camera.leave()
        return r
    }
}
