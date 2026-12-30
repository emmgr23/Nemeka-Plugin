import Foundation
import NemekaKit

/// WHAT NEMEKA CAN DO WITH IT.
public enum Microcontrollers {
    public static let version = "1.0.1"

    public static func run() -> Never {
        Plugin.shared.atExit = {
            McuDebugger.shared.stop()
            SerialSessions.shared.stopAll()
        }
        McuBoards.shared.start()
        Task { await McuPackages.shared.checkIfDue() }
        Plugin.shared.start("Microcontrollers", version: version, tools: tools)
    }

    private static func text(_ what: String) -> JSONValue { ["type": "string", "description": .string(what)] }
    private static func number(_ what: String) -> JSONValue { ["type": "number", "description": .string(what)] }
    private static func flag(_ what: String) -> JSONValue { ["type": "boolean", "description": .string(what)] }
    private static let board = text("Only when several boards are plugged in: its port or name, from `boards`.")
    private static let program: [String: JSONValue] = [
        "code": text("The whole Arduino program (one .ino file). Leave it out to use a project as it is, or when the program is already in a file."),
        "file": text("The path of an .ino that is already in the folder of this conversation: it is taken as it is. Never copy its text into `code`."),
        "project": text("A short name for the project, e.g. breathe_led."),
        "files": text("Other files of the project, as one JSON text: {\"pins.h\": \"…\", \"src/display.cpp\": \"…\"}. Only when the program needs them."),
        "folder": text("For an ESP-IDF project only: its folder, inside the folder of this conversation."),
        "lastGood": flag("Build with the exact versions of the last build that worked (its sketch.yaml)."),
        "board": board,
    ]

    private static func job(_ a: JSONValue) -> (McuWork.Job?, String?) {
        var files: [String: String] = [:]
        if let raw = a["files"], raw != .null, raw != "" {
            let o = raw.objectValue ?? raw.stringValue.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }?.objectValue
            guard let o else { return (nil, "`files` must be one JSON text: {\"pins.h\": \"…\"}.") }
            files = o.compactMapValues(\.stringValue)
        }
        var code = a["code"]?.stringValue ?? "", project = (a["project"] ?? a["sketch"])?.stringValue?.nilIfEmpty
        // ALREADY IN A FILE: a model that runs on this Mac spends a minute copying a program it has just written.
        if code.isEmpty, let path = a["file"]?.stringValue?.nilIfEmpty {
            switch McuWork.program(at: path, in: [a["folder"]?.stringValue, Call.current?.folder].compactMap(\.self)) {
            case .success(let p): code = p.code; project = project ?? p.name
            case .failure(let why): return (nil, why.said)
            }
        }
        return (McuWork.Job(code: code, project: project, files: files, folder: (a["folder"] ?? a["path"])?.stringValue, lastGood: a["lastGood"]?.boolValue ?? false), nil)
    }

    /// The board, then the gesture. The port is not read by esptool meanwhile.
    private static func on(_ a: JSONValue, _ body: @MainActor (String) async -> ToolResult) async -> ToolResult {
        let (key, problem) = McuWork.shared.pick(a["board"]?.stringValue)
        guard let key else { return .failure(problem ?? "No board.") }
        McuBoards.shared.take(key)
        defer { McuBoards.shared.give(key) }
        return await body(key)
    }

    /// What stays under the answer: the program, where it went, and why it did not.
    private static func card(_ r: ToolResult, _ key: String, _ job: McuWork.Job, _ done: String) -> Card? {
        guard let name = McuWork.shared.lastProject[key]?.lastPathComponent ?? job.project.map(McuBuildOutput.sketchName) else { return nil }
        let words = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "), board = McuBoards.shared.board(key)?.name ?? "the board"
        let why = r.failed ? r.text.split(separator: "\n").first { $0.contains("error:") || $0.contains("rror") }.map(String.init) ?? r.text.split(separator: "\n").first.map(String.init) ?? "" : ""
        return Card(key: name, title: words.prefix(1).uppercased() + words.dropFirst(), detail: r.failed ? "for \(board)" : "\(done) \(board)", step: r.failed ? "Not \(done == "Sent to" ? "sent" : "built") yet" : "", stepDetail: String(why.prefix(180)), failed: r.failed)
    }

    private static func seconds(_ a: JSONValue, _ most: Double = 30) -> Double { min(most, max(2, a["seconds"]?.doubleValue ?? 6)) }

    static let tools: [Tool] = [
        Tool("boards", "The boards plugged into this Mac over USB (ESP32, ESP8266, Arduino, Raspberry Pi Pico), with their chip, memory, port and settings, the last program sent to each, the projects and the board notes on file.", mark: .look) { _ in
            for p in McuBoards.shared.ports where McuBoards.shared.chip(p.key) == nil && McuUSB.probesByItself(vendorID: p.vendorID) { await McuBoards.shared.identify(p) }
            return .ok(McuWork.shared.listing())
        },
        Tool("build", "Write an Arduino program and build it for the board. Compile errors come back: fix and build again. What is missing (board package, library) is found and offered to the user by the build itself: install nothing beforehand.", fields: program) { a in
            let (job, wrong) = job(a)
            guard let job else { return .failure(wrong ?? "") }
            var (key, problem) = McuWork.shared.pick(a["board"]?.stringValue)
            // BUILDING DOES NOT NEED THE BOARD: the last one that had this program, else the last one seen.
            var away: KnownBoard?
            if key == nil, McuBoards.shared.ports.isEmpty, let k = McuWork.fallback(job.project, known: McuBoards.shared.known) { key = k; away = McuBoards.shared.board(k) }
            guard let key else { return .failure(problem ?? "No board.") }
            var r = await McuWork.shared.build(key, job).result
            r.card = card(r, key, job, "Built for")
            if let away, !r.failed { r.text = "No board is plugged in: this was built for \(away.name) (\(away.target.fqbn)), the board last seen with this program. To flash it, ask the user to plug that board in with a data USB cable.\n" + r.text }
            return r
        },
        Tool("flash", "Build (when `code` is given) then send the program to the board, after the user says yes. What the board prints after its restart comes back: use it to check that the program really works.",
             fields: program.merging(["seconds": number("How long to listen afterwards, 2 to 30 (default 6).")]) { $1 }) { a in
            let (job, wrong) = job(a)
            guard let job else { return .failure(wrong ?? "") }
            return await on(a) { key in
                var r = await McuWork.shared.flash(key, job, listen: seconds(a))
                r.card = card(r, key, job, "Sent to")
                return r
            }
        },
        Tool("read", "What the board prints on its serial port: what was waiting, then what comes while listening.",
             fields: ["seconds": number("How long to listen, 2 to 30 (default 6)."), "hex": flag("The raw bytes in hexadecimal, when the text looks empty or garbled."), "baud": number("Change the serial speed first, e.g. 115200."), "board": board], mark: .look) { a in
            await on(a) { key in
                if let b = a["baud"]?.intValue {
                    guard b >= 300, b <= 3_000_000, var t = McuBoards.shared.board(key)?.target else { return .failure("Give a speed, e.g. 115200.") }
                    t.baud = b
                    McuBoards.shared.setTarget(key, t)
                }
                return await McuWork.shared.read(key, seconds: seconds(a), hex: a["hex"]?.boolValue ?? false)
            }
        },
        Tool("send", "Write one line to the board over serial, and read its answer.", fields: ["line": text("The line to write."), "seconds": number("How long to wait for the answer (default 4)."), "board": board], needs: ["line"]) { a in
            await on(a) { await McuWork.shared.send($0, a["line"]?.stringValue ?? "", seconds: min(30, max(1, a["seconds"]?.doubleValue ?? 4))) }
        },
        Tool("reset", "Restart the board, and read what it prints.", fields: ["seconds": number("How long to listen (default 6)."), "board": board]) { a in await on(a) { await McuWork.shared.reset($0, seconds: seconds(a)) } },
        Tool("packages", "The installed board packages and libraries, their versions, the updates available and the version installed before.", mark: .look) { _ in
            await McuPackages.shared.refresh()
            return .ok(McuPackages.shared.summary())
        },
        Tool("install", "Install a board package or an Arduino library, at a given version (an older one to go back) or the latest. The user is asked first.",
             fields: ["target": text("esp32, esp8266, pico, avr, or a library name such as Adafruit NeoPixel."), "version": text("The exact version. Leave it out for the latest.")], needs: ["target"]) { a in
            await McuWork.shared.install(a["target"]?.stringValue ?? "", version: a["version"]?.stringValue)
        },
        Tool("notes", "What was learned about a board MODEL, one note per model, kept across projects. Without `text` it reads the note, without `name` it lists them. With `text` it replaces the note.",
             fields: ["name": text("The board model, as its maker names it."), "text": text("The whole new note. Leave it out to read.")]) { a in Notes.use(name: a["name"]?.stringValue ?? "", text: a["text"]?.stringValue) },
        Tool("diagnose", "MEASURE instead of guessing. With `pins` (and `sda` + `scl` for the I2C bus) it flashes a small test that drives and reads back each pin, lists what answers on I2C, and reads the result: it REPLACES the program on the board, flash the project again afterwards. With `screen: true` it gives a test pattern to put in a screen program. With `missing` it tells which data line does not reach the screen.",
             fields: ["pins": text("The GPIO numbers to test, e.g. \"46,45,42,41\". Never the flash or PSRAM pins."), "sda": number("The I2C data pin."), "scl": number("The I2C clock pin."),
                      "screen": flag("Get the test pattern for a screen."), "missing": text("The bits whose column is absent on the photo of the pattern, e.g. \"13,9,5,1\", or \"none\"."), "board": board]) { a in
            if let missing = a["missing"]?.stringValue { return .ok(McuDiag.missingBits(missing.lowercased().contains("none") ? [] : McuDiag.pins(from: missing))) }
            if a["screen"]?.boolValue == true {
                return .ok("NOTHING WAS FLASHED by this call: it only gives the code below. Put this in the screen program and call it once the screen is initialised, then flash and ask the user for ONE photo taken straight on:\n\n\(McuDiag.patternSnippet)\n\n"
                           + "On the photo: the six bands must be black, red, green, blue, white, grey; then count the 16 columns, bit 15 on the left. Give the bits whose column is absent (or the same as the background) to `diagnose` with `missing`.")
            }
            return await on(a) { await McuWork.shared.diagnose($0, pins: a["pins"]?.stringValue ?? "", sda: a["sda"]?.intValue, scl: a["scl"]?.intValue) }
        },
        Tool("page", "The page of the plugin.", fields: ["do": text("A gesture of the page.")], mark: .change, page: true) { a in await Page.shared.answer(a) },
    ]
}
