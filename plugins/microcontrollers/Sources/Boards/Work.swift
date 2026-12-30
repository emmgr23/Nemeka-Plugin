import Foundation
import NemekaKit

/// BUILD, FLASH, LISTEN: the gestures, used by the tools and by the page alike.
final class McuWork {
    static let shared = McuWork()
    private var boards: McuBoards { .shared }
    private var tc: McuToolchain { .shared }
    /// The last project built, by board: “flash” without code takes it.
    private(set) var lastProject: [String: URL] = [:]

    struct Job {
        var code = "", project: String?, files: [String: String] = [:], folder: String?, lastGood = false
        init(code: String = "", project: String? = nil, files: [String: String] = [:], folder: String? = nil, lastGood: Bool = false) {
            self.code = code; self.project = project; self.files = files; self.folder = folder; self.lastGood = lastGood
        }
    }
    struct Built { var result: ToolResult; var project: URL?; var build: URL?; var fqbn = ""; var profile = false }

    /// The end of a long output.
    nonisolated static func end(_ text: String) -> String { text.count > 8_000 ? "(… earlier output cut)\n" + String(text.suffix(8_000)) : text }

    // MARK: Which board

    /// With no board plugged in: the one that last received this program, else the last one seen.
    nonisolated static func fallback(_ project: String?, known: [KnownBoard]) -> String? {
        if let s = project?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
           let b = known.filter({ $0.lastProgram == s || $0.lastProgram?.hasPrefix(s + " ") == true }).max(by: { ($0.lastProgramAt ?? .distantPast) < ($1.lastProgramAt ?? .distantPast) }) { return b.key }
        return known.max(by: { $0.lastSeen < $1.lastSeen })?.key
    }

    func pick(_ wanted: String?) -> (key: String?, problem: String?) {
        if let w = wanted?.trimmingCharacters(in: .whitespaces).lowercased(), !w.isEmpty {
            if let p = boards.ports.first(where: { [$0.path, $0.shortPort, $0.key, boards.displayName($0)].contains { $0.lowercased() == w } }) { boards.chosen = p.key; return (p.key, nil) }
            return (nil, "No plugged board is called “\(wanted ?? "")”.\n" + listing())
        }
        switch boards.ports.count {
        case 0: return (nil, "No board is plugged into this Mac. Ask the user to plug it in with a data USB cable (some cables only charge).")
        case 1: return (boards.ports[0].key, nil)
        default:
            if let c = boards.chosen, boards.port(c) != nil { return (c, nil) }
            return (nil, "Several boards are plugged in: say which one with `board`.\n" + listing())
        }
    }

    // MARK: What there is

    nonisolated static func unreadChip(usb: String, product: String, problem: String?, hasEsptool: Bool, guess: String?, notEspressif: Bool = false) -> String {
        var out = "CHIP NOT READ: only its USB identity is known (\(usb)\(product.isEmpty ? "" : ", \"\(product)\"")), which does not say which chip or which board this is"
        let other = " When the user names a board that is not an ESP32, an Arduino or a Pico, believe them: these tools do not build for it, its maker's own tools do, through runCommand (`read` and `send` still work on its serial port)"
        if notEspressif { return out + ". No ESP32 chip answered on this port: it is another kind of board, so never build or flash it with an ESP32 target." + other + "." }
        if !hasEsptool { out += ". Reading the chip needs esptool, which comes with the ESP32 boards: `install` with target \"esp32\" (the user is asked first), then `boards` again" } else if let problem, !problem.isEmpty { out += ". " + problem }
        if let guess { out += ". Default build target until then: \(guess), a guess, never present it as the recognized board" }
        return out + "." + other + "."
    }

    func listing() -> String {
        var out: [String] = []
        let notes = Notes.names(), projects = McuToolchain.projects()
        if !notes.isEmpty { out.append("Board notes on file: \(notes.joined(separator: ", ")). Read the one of your board (`notes` with its `name`) before writing a program for it.") }
        if !projects.isEmpty {
            out.append("Projects in \(McuToolchain.projectsDir.path): \(projects.prefix(20).joined(separator: ", "))\(projects.count > 20 ? " and \(projects.count - 20) more" : ""). Flash one unchanged with `flash` and its name in `project`, without `code`.")
        }
        let away = boards.known.filter { boards.port($0.key) == nil }.sorted { $0.lastSeen > $1.lastSeen }.prefix(12).map(Self.awayLine)
        if !away.isEmpty { out.append("Known, not plugged in now:\n" + away.joined(separator: "\n")) }
        if boards.ports.isEmpty { return (["No board is plugged in."] + out).joined(separator: "\n") }
        out += boards.ports.map { p in
            let k = boards.board(p.key)
            var parts = ["\(boards.displayName(p)) on \(p.path)"]
            if let c = k?.chip {
                parts.append(c.chip + (c.memory.isEmpty ? "" : ", " + c.memory))
                if let t = k?.target { parts.append("board \(t.full), serial \(t.baud) baud") }
            } else {
                parts.append(Self.unreadChip(usb: String(format: "%04X:%04X", p.vendorID, p.productID), product: p.product, problem: boards.identifyProblem[p.key],
                                             hasEsptool: McuToolchain.esptool != nil, guess: k?.target.full, notEspressif: boards.saidNotEspressif(p.key)))
            }
            if let what = k?.lastProgram { parts.append("last program sent\(k?.lastProgramAt.map { " on " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""): \(what) (recorded, newer than any note)") }
            return "- " + parts.joined(separator: " · ")
        }
        return out.joined(separator: "\n")
    }

    /// A board seen before and not here now: what it is, when, and what was last sent to it.
    nonisolated static func awayLine(_ k: KnownBoard) -> String {
        var parts = [k.name + (k.chip.map { " (\($0.chip)\($0.memory.isEmpty ? "" : ", " + $0.memory))" } ?? ""), "last seen \(k.lastSeen.formatted(date: .abbreviated, time: .omitted))"]
        // A program sent by a long command: its first words are enough.
        let last = k.lastProgram.map { p in let line = p.split(separator: "\n").first.map(String.init) ?? p; return line.count > 110 || line != p ? String(line.prefix(110)) + "\u{2026}" : p }
        parts.append(last.map { "last program sent\(k.lastProgramAt.map { " on " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""): \($0)" } ?? "no program recorded")
        return "- " + parts.joined(separator: " \u{B7} ")
    }

    // MARK: Build

    /// A Wi-Fi password written in the program: refused, the person types it on the board's own page.
    nonisolated static func wifiSecret(in code: String) -> String? {
        if code.range(of: #"WiFi(Multi)?\.(begin|addAP)\s*\(\s*"[^"]*"\s*,\s*"[^"]+"\s*\)"#, options: .regularExpression) != nil { return "the program passes a Wi-Fi password to WiFi.begin." }
        for raw in code.split(separator: "\n") {
            let line = raw.components(separatedBy: "//").first ?? ""
            if line.range(of: #"(?i)\b(wifi_?)?(pass(word)?|psk|pwd)\b\s*(\[\s*\])?\s*=\s*"[^"]+""#, options: .regularExpression) != nil {
                return "the program holds a password constant (\(line.trimmingCharacters(in: .whitespaces).prefix(24))…)."
            }
        }
        return nil
    }

    private static func pathIncludeNote(_ dir: URL) -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let found = files.filter { ["ino", "h", "cpp"].contains($0.pathExtension) }.flatMap { McuBuildOutput.pathIncludes((try? String(contentsOf: $0, encoding: .utf8)) ?? "") }
        return found.first.map { "This program includes a library by its path (\($0)): write #include <\(($0 as NSString).lastPathComponent)> instead, so the build finds the library by its name and sketch.yaml records it. " } ?? ""
    }

    struct NoProgram: Error { let said: String }

    /// A program that is already in a file of the conversation, and the name it gives its project.
    /// A short path is looked for in `folders`, in order.
    nonisolated static func program(at path: String, in folders: [String] = []) -> Result<(code: String, name: String), NoProgram> {
        let full = (path as NSString).expandingTildeInPath
        let places = full.hasPrefix("/") ? [full] : folders.map { (($0 as NSString).expandingTildeInPath as NSString).appendingPathComponent(full) }
        let url = URL(fileURLWithPath: places.first { FileManager.default.fileExists(atPath: $0) } ?? places.first ?? full)
        guard ["ino", "cpp", "c", "txt"].contains(url.pathExtension.lowercased()) else { return .failure(NoProgram(said: "`file` must be the path of an .ino file.")) }
        guard let code = try? String(contentsOf: url, encoding: .utf8) else {
            return .failure(NoProgram(said: "\(url.path) could not be read. This plugin only sees the folder of this conversation: give the full path of a file in it, or the program in `code`."))
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(NoProgram(said: "\(url.lastPathComponent) is empty.")) }
        return .success((code, McuBuildOutput.sketchName(url.deletingPathExtension().lastPathComponent)))
    }

    /// Writes the project, or finds it.
    private func prepare(_ job: Job, key: String) -> (folder: URL?, note: String, problem: String?) {
        let named = job.project.map(McuBuildOutput.sketchName)
        if job.code.isEmpty, job.files.isEmpty {
            if let named, McuToolchain.projects().contains(named) { return (McuToolchain.projectsDir.appendingPathComponent(named, isDirectory: true), "", nil) }
            if named == nil, let last = lastProject[key] { return (last, "", nil) }
            return (nil, "", named.map { "There is no project called \($0) in \(McuToolchain.projectsDir.path). Give its program in `code`." } ?? "Give the program in `code`, or the name of a project in `project`.")
        }
        let name = named ?? "sketch"
        let folder = McuToolchain.projectsDir.appendingPathComponent(name, isDirectory: true), ino = folder.appendingPathComponent(name + ".ino")
        let old = try? String(contentsOf: ino, encoding: .utf8)
        if job.code.isEmpty, old == nil { return (nil, "", "Give the program of \(name) in `code`.") }
        if !job.code.isEmpty, let old, McuBuildOutput.looksLikePlaceholder(job.code, replacing: old) {
            return (nil, "", "Nothing was written: `code` (\(job.code.count) characters) would replace the \(old.count)-character program of \(name). To build or flash that project as it is, give only `project`. To change it, give its whole new code.")
        }
        for file in job.files.keys where file.range(of: #"^(src/)?[A-Za-z0-9_][A-Za-z0-9_.-]*\.(h|hpp|c|cpp|S|ino|csv|txt|json|html|css|js)$"#, options: .regularExpression) == nil {
            return (nil, "", "“\(file)” cannot be a file of the project. Use a name like pins.h or src/display.cpp.")
        }
        var kept: [String] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (file, text) in job.files.merging(job.code.isEmpty ? [:] : [name + ".ino": job.code], uniquingKeysWith: { $1 }) {
                let url = folder.appendingPathComponent(file), was = try? String(contentsOf: url, encoding: .utf8)
                if was == text { continue }
                if was != nil, let copy = McuToolchain.keep(url, of: name) { kept.append(copy) }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url, options: .atomic)
            }
        } catch { return (nil, "", "The program could not be written in \(folder.path): \(error.localizedDescription)") }
        // The monitor listens at the speed the program opens.
        if let b = McuBuildOutput.baud(in: job.code), b > 0, var t = boards.board(key)?.target, b != t.baud { t.baud = b; boards.setTarget(key, t) }
        return (folder, kept.isEmpty ? "" : "\(name) already existed: its previous code is kept in \(kept.joined(separator: ", ")). ", nil)
    }

    func build(_ key: String, _ job: Job) async -> Built {
        func no(_ why: String) -> Built { Built(result: .failure(why)) }
        guard let known = boards.board(key) else { return no("This board is unknown. Plug it in again.") }
        if let raw = job.folder, !raw.isEmpty {
            let folder = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            guard McuIDF.isProject(folder) else {
                return no("\(folder.path) is not an ESP-IDF project this plugin can read (no CMakeLists.txt including project.cmake). It must be in the folder of this conversation. For an Arduino program, give `code` and `project`.")
            }
            return await buildIDF(folder, key: key, known: known)
        }
        if let why = ([job.code] + job.files.values).lazy.compactMap(Self.wifiSecret).first {
            return no("Not built: \(why) A Wi-Fi password is never written in a program nor asked in the chat. Make the board open its own access point with a setup page (WiFiManager, or WebServer) where the user types the network and password, keep them in flash, then build again.")
        }
        // WHAT IS MISSING IS OFFERED, not explained.
        if tc.missing(for: known.target) != nil {
            let pack = known.target.pack
            guard await Plugin.shared.confirm("Install \(pack?.title ?? "Arduino CLI") to build for \(known.name)?",
                                              facts: ["Downloaded from Arduino and the board maker into this plugin's folder, \(pack?.size ?? "about 40 MB"). Once.", "Your Arduino IDE is not touched."],
                                              details: pack.map { "arduino-cli core install \($0.core)" } ?? "Arduino CLI", verb: "Install", always: true) else {
                return no("The user declined installing what this board needs: nothing was built.")
            }
            let r = await installPack(pack, chip: Chips.chip(of: known.target.fqbn))
            if let still = tc.missing(for: known.target) { return no("The installation did not finish. \(McuToolchain.lastLines(r.output)) \(still)") }
        }
        let prepared = prepare(job, key: key)
        guard let folder = prepared.folder else { return no(prepared.problem ?? "No project.") }
        var before = prepared.note
        let name = folder.lastPathComponent
        let target = boards.board(key)?.target ?? known.target
        let buildDir = McuToolchain.buildRoot.appendingPathComponent(McuBuildOutput.sketchName(key) + "/" + name, isDirectory: true)
        let started = Date(), yamlURL = folder.appendingPathComponent("sketch.yaml")
        func took() -> Int { Int(Date().timeIntervalSince(started)) }
        let lastGood = (try? String(contentsOf: yamlURL, encoding: .utf8)).flatMap(McuSketchYAML.lastGood)
        if job.lastGood {
            guard let g = lastGood else { return no("\(name) has no build that worked yet (no sketch.yaml).") }
            // THE VERSIONS THAT WORKED ARE THE ONES INSTALLED: a profile would download them all a second time.
            let same = McuToolchain.installedVersion(for: g.platform) == g.platformVersion && g.libraries.allSatisfy { l in McuPackages.shared.libraries.contains { $0.name == l.key && $0.version == l.value } }
            if let why = await chipTools(g.fqbn, version: g.platformVersion, older: !same) { return no(why) }
            let r = await tc.working("Building \(name) with the versions that worked") {
                await tc.run(["compile"] + (same ? ["--fqbn", g.fqbn] : ["--profile", McuSketchYAML.profile]) + ["--build-path", buildDir.path, folder.path], timeout: 1_800)
            }
            await Task.detached { Chips.sweep() }.value
            let missing = r.status == 0 ? [] : McuBuildOutput.missingHeaders(r.output)
            if missing.isEmpty {
                guard r.status == 0 else { return no(before + "Build with the versions that worked (\(g.platform) \(g.platformVersion)) failed (\(took()) s).\n" + McuBuildOutput.errors(r.output)) }
                lastProject[key] = folder
                let libs = g.libraries.isEmpty ? "" : ", " + g.libraries.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", ")
                return Built(result: .ok(before + "Built \(name) with the versions that worked on \(g.date): \(g.platform) \(g.platformVersion)\(libs) (\(took()) s)."), project: folder, build: buildDir, fqbn: g.fqbn, profile: !same)
            }
            before += "The versions saved on \(g.date) do not list the library that provides \(missing.joined(separator: ", ")), so it was built with the installed versions instead. "
        }
        if let v = McuToolchain.installedVersion(for: Chips.core), let why = await chipTools(target.fqbn, version: v, older: false) { return no(why) }
        var fqbn = target.withRoomyPartition.full
        func compile() async -> Run {
            await tc.working("Building \(name)") { await tc.run(["compile", "--fqbn", fqbn, "--build-path", buildDir.path, folder.path], timeout: 1_800) }
        }
        var r = await compile()
        // An option this board package does not know: the board without options.
        if r.status != 0, !target.options.isEmpty, r.output.lowercased().contains("invalid option") { fqbn = target.fqbn; r = await compile() }
        // A LIBRARY IS MISSING: found in the index, offered, installed, and built again. Twice at most.
        var notFound: [String] = []
        for _ in 0..<2 where r.status != 0 {
            let headers = McuBuildOutput.missingHeaders(r.output).filter { !notFound.contains($0) }
            guard !headers.isEmpty else { break }
            var found: [(header: String, name: String, version: String)] = []
            for h in headers { if let lib = await tc.library(providing: h) { found.append((h, lib.name, lib.version)) } else { notFound.append(h) } }
            guard !found.isEmpty else { break }
            let names = found.map { "\($0.name) \($0.version)" }.joined(separator: ", ")
            guard await Plugin.shared.confirm(found.count == 1 ? "Install the library \(found[0].name)?" : "Install \(found.count) libraries?",
                                              why: "The program needs " + found.map(\.header).joined(separator: ", ") + ", which is not installed.",
                                              facts: [names, "From the Arduino library index, into this plugin's folder."],
                                              details: found.map { "arduino-cli lib install \"\($0.name)\"" }.joined(separator: "\n"), verb: "Install", always: true) else {
                return no("Build failed: the program needs \(names), and the user declined installing it.")
            }
            for lib in found where await McuPackages.shared.install(library: lib.name, version: nil, reason: "Added by Nemeka for “\(name)”").status != 0 { notFound.append(lib.header) }
            r = await compile()
        }
        guard r.status == 0 else {
            var why = before + Self.pathIncludeNote(folder) + "Build failed for \(fqbn) (\(took()) s). Project: \(folder.path)\n" + McuBuildOutput.errors(r.output)
            if !notFound.isEmpty {
                why += "\nNo library of the Arduino index provides \(notFound.joined(separator: ", ")). It may come from the board maker (their demo or GitHub), a different board package version, or a typo. Find where it comes from before trying again."
            }
            if let g = lastGood {
                let now = McuToolchain.installedVersion(for: g.platform) ?? "none"
                var changed = now == g.platformVersion ? [] : ["\(g.platform) \(g.platformVersion) → \(now)"]
                for (lib, v) in g.libraries.sorted(by: { $0.key < $1.key }) {
                    let have = McuPackages.shared.libraries.first { $0.name == lib }?.version ?? "missing"
                    if have != v { changed.append("\(lib) \(v) → \(have)") }
                }
                if !changed.isEmpty {
                    why += "\nThis project built fine on \(g.date) with other versions: \(changed.joined(separator: ", ")). If the error comes from that change, tell the user and build it as it was with lastGood: true (nothing installed is changed), or put an older version back with `install`."
                }
            }
            return no(why)
        }
        lastProject[key] = folder
        if let pack = target.pack, let v = McuToolchain.installedVersion(pack) {
            let libs = McuSketchYAML.usedLibraries(r.output).filter { !McuSketchYAML.isPlatformLibrary($0.path) }
            try? Data(McuSketchYAML.render(fqbn: fqbn, port: boards.port(key)?.path, platform: pack.core, platformVersion: v, indexURL: pack.index, libraries: libs).utf8).write(to: yamlURL, options: .atomic)
        }
        var line = before + Self.pathIncludeNote(folder) + "Built \(name) for \(McuTarget.name(of: target.fqbn)) (\(fqbn)) in \(took()) s."
        if let s = McuBuildOutput.size(r.output) { line += " \(s.bytes / 1024) KB, \(s.percent)% of the space the board keeps for a program." }
        if let m = McuBuildOutput.ram(r.output) { line += " Its variables take \(m.bytes / 1024) KB, \(m.percent)% of the memory (RAM)." }
        return Built(result: .ok(line + " Project: \(folder.path)"), project: folder, build: buildDir, fqbn: fqbn)
    }

    /// The tools of this chip, if they are not here yet: nil, or why not.
    private func chipTools(_ fqbn: String, version: String, older: Bool) async -> String? {
        guard let chip = Chips.chip(of: fqbn) else { return nil }
        let need = await Task.detached { let data = Chips.index(); Chips.lay(version, for: [chip], older: older, in: data); return Chips.missing(version, for: chip, older: older, in: data) }.value
        guard !need.isEmpty else { return nil }
        let name = "ESP32" + (chip == "esp32" ? "" : "-" + chip.dropFirst(5).uppercased()), size = max(1, need.reduce(0) { $0 + $1.bytes } / 1_000_000)
        guard await Plugin.shared.confirm("Get the tools for the \(name)?", facts: ["\(size) MB from Espressif, version \(version), into this plugin's folder. Once.", "Only what this chip needs."],
                                          details: need.map(\.url).joined(separator: "\n"), verb: "Download", always: true) else { return "The user declined downloading the tools of the \(name): nothing was built." }
        let r = await tc.working("Getting the tools for the \(name)") { await Chips.fill(need, older: older, onLine: self.tc.follow()) }
        return r.status == 0 ? nil : "The tools of the \(name) could not be downloaded. " + McuToolchain.lastLines(r.output)
    }

    private func buildIDF(_ folder: URL, key: String, known: KnownBoard) async -> Built {
        func no(_ why: String) -> Built { Built(result: .failure(why)) }
        if McuIDF.ready == nil {
            guard await Plugin.shared.confirm("Install ESP-IDF to build \(folder.lastPathComponent)?", why: "This project is made with Espressif's own framework, not Arduino.",
                                              facts: ["Downloaded from Espressif into this plugin's folder, \(McuIDF.size). Once.", "Only projects like this one need it."], details: McuIDF.mirror, verb: "Install", always: true) else {
                return no("The user declined installing ESP-IDF: nothing was built.")
            }
            let r = await McuIDF.shared.install()
            guard r.status == 0, McuIDF.ready != nil else { return no("ESP-IDF could not be installed. " + McuToolchain.lastLines(r.output)) }
        }
        let started = Date()
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("sdkconfig").path) {
            let chip = known.chip?.variant ?? known.target.fqbn.split(separator: ":").last.map(String.init) ?? "esp32"
            let t = await McuIDF.shared.idf(["-C", folder.path, "set-target", chip], timeout: 600)
            guard t.status == 0 else { return no("idf.py set-target \(chip) failed.\n" + McuBuildOutput.errors(t.output)) }
        }
        let r = await tc.working("Building \(folder.lastPathComponent) with ESP-IDF") { await McuIDF.shared.idf(["-C", folder.path, "build"]) }
        let took = Int(Date().timeIntervalSince(started))
        guard r.status == 0 else { return no("ESP-IDF build failed (\(took) s). Project: \(folder.path)\n" + McuBuildOutput.errors(r.output)) }
        lastProject[key] = folder
        return Built(result: .ok("Built \(folder.lastPathComponent) with ESP-IDF in \(took) s. Project: \(folder.path)"), project: folder, build: folder.appendingPathComponent("build"), fqbn: "idf")
    }

    // MARK: Flash

    /// `asked`: the person clicked it on the page, so nothing is asked again.
    func flash(_ key: String, _ job: Job, listen seconds: Double, asked: Bool = false) async -> ToolResult {
        let built = await build(key, job)
        guard let project = built.project, let buildDir = built.build else { return built.result }
        guard let port = boards.port(key), let known = boards.board(key) else { return .failure("The board is not plugged in any more. The build is ready.") }
        let idf = built.fqbn == "idf", esp32 = idf || built.fqbn.hasPrefix("esp32:"), name = project.lastPathComponent
        // AN ESP32 PROGRAM ONLY GOES TO A CHIP THAT ANSWERED: this port may be any device behind a serial adapter.
        if esp32 {
            if boards.chip(key) == nil { await boards.identify(port, force: true) }
            guard boards.chip(key) != nil else {
                return .failure("Nothing was flashed: no ESP32 chip answered on \(port.path) (\(String(format: "%04X:%04X", port.vendorID, port.productID))). This port may be another device. " + (boards.identifyProblem[key] ?? ""))
            }
        }
        if !asked {
            guard await Plugin.shared.confirm("Flash \(name) on \(known.name)?", facts: ["Replaces the program on the board. It can be flashed again at any time.", port.path],
                                              details: idf ? "idf.py -C \(project.path) -p \(port.path) flash" : "arduino-cli upload -p \(port.path) --fqbn \(built.fqbn) \(project.path)", verb: "Flash") else {
                return .failure("The user declined: nothing was flashed. The build is ready.")
            }
        }
        boards.take(key)
        defer { boards.give(key) }
        let monitor = SerialSessions.shared.monitor(key: key, path: port.path, name: known.name, baud: boards.board(key)?.target.baud ?? 115_200, family: boards.family(key))
        // The debugger holds the chip, the monitor holds the port: both let go before the upload.
        if McuDebugger.shared.state != .off { McuDebugger.shared.stop(); try? await Task.sleep(for: .milliseconds(800)) }
        await monitor.stopAndWait()
        boards.quiet(key, seconds: 60)
        let started = Date()
        let r = await tc.working("Sending \(name) to \(known.name)") {
            if idf { return await McuIDF.shared.idf(["-C", project.path, "-p", port.path, "flash"], timeout: 600) }
            let how = built.profile ? ["--profile", McuSketchYAML.profile] : ["--fqbn", built.fqbn]
            return await tc.run(["upload", "-p", port.path] + how + ["--input-dir", buildDir.path, project.path], timeout: 300)
        }
        let elf = (idf ? McuIDF.elf(in: project) : buildDir.appendingPathComponent(name + ".ino.elf")).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if let elf {
            let chip = boards.chip(key)?.variant ?? ""
            monitor.decoder = McuDecodeTarget(elf: elf, riscv: idf ? ["esp32c", "esp32h", "esp32p"].contains { chip.hasPrefix($0) } : McuDecoder.isRISCV(built.fqbn))
        }
        let took = Int(Date().timeIntervalSince(started))
        guard r.status == 0 else {
            _ = monitor.start()
            var why = McuToolchain.lastLines(r.output)
            if r.output.contains("Resource busy") { why += "\nAnother program holds the port (Arduino IDE, a terminal with screen, another monitor): it is not the board, replugging does not help. Ask the user to close that program." }
            if r.output.contains("Failed to connect") || r.output.contains("No serial data received") { why += "\nThe board did not enter download mode: ask the user to hold BOOT, press RESET, release BOOT, then flash again." }
            return .failure("Flashing failed after \(took) s.\n" + why)
        }
        if let elf { McuDebugger.noteFlashed(key, elf: elf) }
        // THE BOARD COMES BACK: with native USB its port goes away while it restarts.
        func reopened() async -> Bool {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(400))
                if let p = boards.port(key), FileManager.default.fileExists(atPath: p.path) { monitor.follow(p.path); if monitor.start() { return true } }
            }
            return false
        }
        let opened = await reopened()
        monitor.mark("flashed by Nemeka", byNemeka: true)
        boards.noteProgram(key, "\(name) (\(project.path)), flashed by this plugin")
        let done = "Flashed \(name) on \(known.name) in \(took) s."
        guard opened else { return .ok(done + " The serial port did not come back: the board may need a press on RESET.") }
        guard monitor.nemekaCanRead else { return .ok(done + " Reading the serial monitor is turned off by the user.") }
        var heard = await monitor.listen(seconds: seconds), woke = ""
        if esp32, heard.isEmpty || heard.contains("DOWNLOAD("), let p = boards.port(key), await boards.wakeFromDownload(p) {
            _ = await reopened()
            let again = await monitor.listen(seconds: min(seconds, 6))
            woke = "\n(The board stayed silent after the upload; a watchdog restart " + (again.isEmpty ? "was tried and it is still silent.)" : "started the program.)")
            if !again.isEmpty { heard = again }
        }
        return .ok("\(done)\(woke) Serial (\(monitor.baud) baud) after the restart:\n" + Self.end(heard.isEmpty ? "(nothing printed in \(Int(seconds)) s: check Serial.begin and its speed, or read again)" : heard))
    }

    // MARK: Listen and talk

    func open(_ key: String) -> SerialMonitor? {
        guard let p = boards.port(key), let known = boards.board(key) else { return nil }
        let m = SerialSessions.shared.monitor(key: key, path: p.path, name: known.name, baud: known.target.baud, family: boards.family(key))
        if !m.isOpen { m.start() }
        return m
    }

    func read(_ key: String, seconds: Double, hex: Bool) async -> ToolResult {
        guard let m = open(key) else { return .failure("The board is not plugged in.") }
        guard m.nemekaCanRead else { return .failure("The user turned off reading for this serial monitor. Ask them to paste what you need.") }
        guard m.isOpen else { return .failure("The serial port is not open. \(m.problem ?? "")") }
        if hex {
            m.clearRaw()
            _ = await m.listen(seconds: seconds)
            return .ok("Raw bytes from \(m.name) in \(Int(seconds)) s (\(m.rawBytes.count) bytes, \(m.baud) baud):\n" + Self.hexDump(m.rawBytes))
        }
        // What was waiting, then what comes while listening: two different things.
        let waiting = m.readNew()
        let heard = await m.listen(seconds: seconds)
        if !waiting.isEmpty {
            let older = waiting.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n")
            return .ok(m.takeNotices() + "Serial of \(m.name) (\(m.baud) baud).\nPrinted BEFORE this read, not read yet (last 30 lines at most):\n\(Self.end(older))\n\nDuring the \(Int(seconds)) s of this read:\n" + (heard.isEmpty ? "(nothing)" : Self.end(heard)))
        }
        return .ok(m.takeNotices() + "Serial of \(m.name) (\(m.baud) baud):\n" + Self.end(heard.isEmpty ? "(nothing printed in \(Int(seconds)) s)" + (m.lastWords().map { "\n" + $0 } ?? "") : heard))
    }

    func send(_ key: String, _ line: String, seconds: Double) async -> ToolResult {
        guard !line.isEmpty, !line.contains("\n") else { return .failure("Give one line.") }
        guard let m = open(key), m.isOpen else { return .failure("The serial port is not open. \(SerialSessions.shared.existing(key)?.problem ?? "")") }
        m.send(line)
        let heard = await m.listen(seconds: seconds)
        return .ok(m.takeNotices() + "Sent to \(m.name). It answered:\n" + Self.end(heard.isEmpty ? "(nothing)" : heard))
    }

    func reset(_ key: String, seconds: Double) async -> ToolResult {
        guard let m = open(key), m.isOpen else { return .failure("The serial port is not open.") }
        await m.reset()
        var heard = await m.listen(seconds: seconds)
        if heard.contains("DOWNLOAD("), let p = boards.port(key), await boards.wakeFromDownload(p) {
            try? await Task.sleep(for: .milliseconds(1500))
            if let back = boards.port(key) { m.follow(back.path); _ = m.start() }
            let again = await m.listen(seconds: min(seconds, 6))
            heard += "\n(It had restarted in download mode, where the program does not run. A watchdog restart was tried. After it:)\n" + (again.isEmpty ? "(nothing)" : again)
        }
        guard heard.isEmpty else { return .ok("\(m.name) restarted. It printed:\n" + Self.end(heard)) }
        return .ok("The reset lines (DTR and RTS) of \(m.name) were pulsed, the way an ESP32 is restarted. Nothing came back on the serial port, so nothing shows that it restarted."
                   + (boards.saidNotEspressif(key) ? " No ESP32 chip ever answered on this port: on another maker's board these lines may do nothing, or take it OUT of a mode its own tool needs. Do not pulse them before running that tool." : ""))
    }

    nonisolated static func hexDump(_ data: Data) -> String {
        guard !data.isEmpty else { return "(no bytes)" }
        let bytes = Array(data.prefix(2_048))
        let lines = stride(from: 0, to: bytes.count, by: 16).map { start in
            let row = bytes[start..<min(start + 16, bytes.count)]
            return row.map { String(format: "%02X", $0) }.joined(separator: " ").padding(toLength: 47, withPad: " ", startingAt: 0) + "  "
                + String(row.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "." })
        }
        return lines.joined(separator: "\n") + (data.count > 2_048 ? "\n…(\(data.count - 2_048) more bytes)" : "")
    }

    // MARK: Install

    /// Arduino CLI, then the boards. nil: Arduino CLI only.
    func installPack(_ pack: McuPack?, version: String? = nil, chip: String? = nil) async -> Run {
        let cli = await tc.installCLI()
        guard cli.status == 0, let pack else { return cli }
        let r = await McuPackages.shared.install(platform: pack.core, version: version, chip: chip)
        // esptool came with it: the boards whose chip was not read are read now.
        if r.status == 0 { for p in boards.ports where boards.chip(p.key) == nil { await boards.identify(p) } }
        return r
    }

    func install(_ raw: String, version: String?) async -> ToolResult {
        let name = raw.trimmingCharacters(in: .whitespaces), v = version?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        guard !name.isEmpty, name.count < 120, !name.hasPrefix("-"), !name.contains("\n") else { return .failure("Give `target`: esp32, esp8266, pico, avr or a library name.") }
        if let v, v.count >= 30 || !v.allSatisfy({ $0.isNumber || $0.isLetter || ".-+".contains($0) }) { return .failure("Give a version like 3.1.1.") }
        let needsCLI = !tc.cliInstalled
        let cliFact = needsCLI ? ["Arduino CLI is downloaded first, from downloads.arduino.cc: it is the tool that builds and installs."] : []
        if let pack = McuPack(rawValue: name.lowercased()) ?? McuPack.allCases.first(where: { $0.core == name }) {
            let now = McuToolchain.installedVersion(pack)
            if let v, now == v { return .ok("\(pack.title) \(v) is already installed.") }
            guard await Plugin.shared.confirm("Install \(pack.title) \(v ?? "(latest)")?",
                                              facts: cliFact + [now.map { "Replaces \($0). It is remembered: “Go back” puts it back." } ?? "Into this plugin's folder, \(pack.size).", "Projects keep the versions they last built with (sketch.yaml)."],
                                              details: "arduino-cli core install \(pack.core)\(v.map { "@" + $0 } ?? "")", verb: "Install", always: true) else { return .failure("The user declined: the board package was not changed.") }
            let r = await installPack(pack, version: v)
            return r.status == 0 ? .ok("\(pack.title) \(McuToolchain.installedVersion(pack) ?? v ?? "") installed\(now.map { " (was \($0))" } ?? "").") : .failure("\(pack.core) could not be installed. " + McuToolchain.lastLines(r.output))
        }
        let now = McuPackages.shared.libraries.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.version
        guard await Plugin.shared.confirm("Install the library \(name) \(v ?? "(latest)")?", facts: cliFact + [now.map { "Replaces \($0). It is remembered: “Go back” puts it back." } ?? "From the Arduino library index, into this plugin's folder."],
                                          details: "arduino-cli lib install \"\(name)\(v.map { "@" + $0 } ?? "")\"", verb: "Install", always: true) else { return .failure("The user declined: the library was not changed.") }
        if needsCLI { let c = await tc.installCLI(); guard c.status == 0 else { return .failure("Arduino CLI could not be installed. " + McuToolchain.lastLines(c.output)) } }
        let r = await McuPackages.shared.install(library: name, version: v, reason: "Added by Nemeka")
        return r.status == 0 ? .ok("\(name) \(v ?? "latest") installed\(now.map { " (was \($0))" } ?? ""). Its source is under \(McuToolchain.librariesDir.path). " + McuToolchain.lastLines(r.output)) : .failure("\(name) could not be installed. " + McuToolchain.lastLines(r.output))
    }

    // MARK: Measure

    func diagnose(_ key: String, pins raw: String, sda: Int?, scl: Int?) async -> ToolResult {
        let pins = McuDiag.pins(from: raw)
        guard !pins.isEmpty || (sda != nil && scl != nil) else { return .failure("Give `pins` (e.g. \"46,45,42,41\"), or `sda` and `scl`, or `screen: true`, or `missing`.") }
        guard pins.count <= McuDiag.maxPins else { return .failure("At most \(McuDiag.maxPins) pins per test, \(pins.count) given.") }
        let flashed = await flash(key, Job(code: McuDiag.sketch(pins: pins, sda: sda, scl: scl), project: McuDiag.sketchName), listen: 12)
        guard !flashed.failed else { return flashed }
        var serial = flashed.text, report = McuDiag.parse(serial)
        // The test repeats every 5 s: a first pass that was missed is heard again.
        if !report.complete, let m = open(key), m.isOpen { serial += "\n" + (await m.listen(seconds: 8)); report = McuDiag.parse(serial) }
        return .ok(McuDiag.text(report) + "\nThe test program is now on the board: flash the project again when you are done.")
    }
}

/// WHAT WAS LEARNED OF A BOARD MODEL, one note per model, kept across projects.
nonisolated enum Notes {
    static let longest = 12_000

    static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let mapped = String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
        return String(mapped.split(separator: "-").joined(separator: "-").prefix(80))
    }

    static func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: McuToolchain.notesDir.path)) ?? []).filter { $0.hasSuffix(".md") && !$0.hasSuffix(".previous.md") }.map { String($0.dropLast(3)) }.sorted()
    }

    static func file(_ slug: String) -> URL { McuToolchain.notesDir.appendingPathComponent(slug + ".md") }

    static func use(name: String, text: String?) -> ToolResult {
        let slug = slug(name), all = names()
        if slug.isEmpty { return .ok(all.isEmpty ? "No board note yet." : "Board notes: " + all.joined(separator: ", ") + ".") }
        let url = file(slug), exists = FileManager.default.fileExists(atPath: url.path)
        guard let text else {
            guard exists else { return .ok("No note for \(slug) yet." + (all.isEmpty ? "" : " Notes on file: " + all.joined(separator: ", ") + ".")) }
            do { return .ok(try String(contentsOf: url, encoding: .utf8)) } catch { return .failure("The note \(slug) exists but could not be read: \(error.localizedDescription)") }
        }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return .failure("Give the whole note in `text`. To read it, omit `text`.") }
        guard body.count <= longest else { return .failure("The note is \(body.count) characters, the limit is \(longest). Keep what was measured, drop the story.") }
        do {
            try FileManager.default.createDirectory(at: McuToolchain.notesDir, withIntermediateDirectories: true)
            if exists { try Data(contentsOf: url).write(to: file(slug + ".previous"), options: .atomic) }
            try Data((body + "\n").utf8).write(to: url, options: .atomic)
        } catch { return .failure("The note \(slug) was not saved: \(error.localizedDescription)") }
        return .ok("Saved the note \(slug) (\(body.count) characters)" + (exists ? ", the previous one is kept as \(slug).previous.md." : "."))
    }
}

extension String {
    nonisolated var nilIfEmpty: String? { isEmpty ? nil : self }
}
