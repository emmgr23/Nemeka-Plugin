import Foundation
import NemekaKit

/// What GDB answers (its “MI” protocol).
nonisolated indirect enum MIValue: Equatable, Sendable {
    case string(String)
    case tuple([String: MIValue])
    case list([MIValue])

    subscript(key: String) -> MIValue? { if case .tuple(let d) = self { return d[key] }; return nil }
    var text: String? { if case .string(let s) = self { return s }; return nil }
    var items: [MIValue] { if case .list(let l) = self { return l }; return [] }
}

nonisolated struct MIRecord: Equatable, Sendable {
    var kind: Character
    var name: String
    var fields: [String: MIValue]

    static func parse(_ line: String) -> MIRecord? {
        let trimmed = line.drop { $0.isNumber }
        guard let kind = trimmed.first, "^*=~@&".contains(kind) else { return nil }
        var p = Parser(Array(trimmed.dropFirst()))
        if kind == "~" || kind == "@" || kind == "&" {
            return MIRecord(kind: kind, name: "", fields: ["text": .string(p.cstring() ?? "")])
        }
        let name = p.word()
        var fields: [String: MIValue] = [:]
        while p.eat(",") { if let (k, v) = p.result() { fields[k] = v } else { break } }
        return MIRecord(kind: kind, name: name, fields: fields)
    }

    private struct Parser {
        var s: [Character]; var i = 0
        init(_ s: [Character]) { self.s = s }
        var peek: Character? { i < s.count ? s[i] : nil }
        mutating func eat(_ c: Character) -> Bool { if peek == c { i += 1; return true }; return false }
        mutating func word() -> String {
            var out = ""
            while let c = peek, c != ",", c != "=", c != "}", c != "]" { out.append(c); i += 1 }
            return out
        }
        mutating func cstring() -> String? {
            guard eat("\"") else { return nil }
            var out = ""
            while let c = peek {
                i += 1
                if c == "\"" { return out }
                if c == "\\", let n = peek {
                    i += 1
                    switch n { case "n": out.append("\n"); case "t": out.append("\t"); default: out.append(n) }
                } else { out.append(c) }
            }
            return out
        }
        mutating func result() -> (String, MIValue)? {
            let k = word()
            guard eat("="), let v = value() else { return nil }
            return (k, v)
        }
        mutating func value() -> MIValue? {
            if peek == "\"" { return cstring().map { .string($0) } }
            if eat("{") {
                var d: [String: MIValue] = [:]
                while peek != "}", peek != nil { if let (k, v) = result() { d[k] = v }; if !eat(",") { break } }
                _ = eat("}")
                return .tuple(d)
            }
            if eat("[") {
                var l: [MIValue] = []
                while peek != "]", peek != nil {
                    if peek == "\"" || peek == "{" || peek == "[" { if let v = value() { l.append(v) } }
                    else if let (k, v) = result() { l.append(.tuple([k: v])) } else { break }
                    if !eat(",") { break }
                }
                _ = eat("]")
                return .list(l)
            }
            return nil
        }
    }
}

/// INSIDE THE RUNNING PROGRAM, through the board's own USB debug port: GDB, which starts OpenOCD itself.
/// Three facts measured: attaching restarts the board, without its .elf GDB only gives addresses, and a
/// plugin may open no port, not even on this Mac: the two talk through a pipe, never through a port.
final class McuDebugger {
    static let shared = McuDebugger()

    enum State: Equatable { case off, starting(String), running, paused, failed(String) }
    struct Frame: Identifiable, Equatable { var id: Int; var function: String; var place: String }
    struct Variable: Identifiable, Equatable { var id: String { name }; var name: String; var value: String; var type: String }

    private(set) var state: State = .off
    private(set) var stoppedAt = ""
    private(set) var frames: [Frame] = []
    private(set) var variables: [Variable] = []
    private(set) var program: String?
    private(set) var boardKey: String?

    private var gdb: Process?
    private var gdbIn: FileHandle?
    private var rest = ""

    nonisolated static func tools(variant: String, usbDebugPort: Bool, toolsDir: URL) -> (openocd: URL, scripts: URL, config: String, gdb: URL)? {
        guard usbDebugPort else { return nil }
        func newest(_ name: String) -> URL? {
            let dir = toolsDir.appendingPathComponent(name)
            let v = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.filter { !$0.hasPrefix(".") }
                .sorted { $0.compare($1, options: .numeric) == .orderedAscending }.last
            return v.map { dir.appendingPathComponent($0) }
        }
        guard let ocd = newest("openocd-esp32") else { return nil }
        let scripts = ocd.appendingPathComponent("share/openocd/scripts")
        let config = "board/\(variant)-builtin.cfg"
        guard FileManager.default.fileExists(atPath: scripts.appendingPathComponent(config).path) else { return nil }
        let xtensa = variant == "esp32s3" || variant == "esp32s2" || variant == "esp32"
        let gdbPath = xtensa ? newest("xtensa-esp-elf-gdb")?.appendingPathComponent("bin/xtensa-\(variant)-elf-gdb")
                             : newest("riscv32-esp-elf-gdb")?.appendingPathComponent("bin/riscv32-esp-elf-gdb")
        guard let gdbPath, FileManager.default.isExecutableFile(atPath: gdbPath.path) else { return nil }
        return (ocd.appendingPathComponent("bin/openocd"), scripts, config, gdbPath)
    }

    func unavailable(_ key: String) -> String? {
        let boards = McuBoards.shared
        guard let port = boards.port(key) else { return "The board is not plugged in." }
        guard port.vendorID == 0x303A, port.productID == 0x1001 else {
            return "This board has no debug port on its USB plug (it shows up as a serial adapter). The serial monitor still shows what it prints."
        }
        guard let chip = boards.chip(key) else { return "The chip has not been read yet. Ask Nemeka which board is plugged in, then come back." }
        guard Self.tools(variant: chip.variant, usbDebugPort: true, toolsDir: McuToolchain.packageTools) != nil else {
            return "The debugger tools for \(chip.shortName) are not installed. They come with the ESP32 board package."
        }
        return nil
    }

    private func elf(for key: String) -> URL? {
        guard let path = Self.flashed[key] else { return nil }
        return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    nonisolated static var flashedURL: URL { McuToolchain.state.appendingPathComponent("boards-flashed.json") }
    private static var flashed: [String: String] = Store.load([String: String].self, from: flashedURL) ?? [:]
    static func noteFlashed(_ key: String, elf: URL) {
        flashed[key] = elf.path
        Store.save(flashed, to: flashedURL)
    }

    func start(_ key: String) {
        guard gdb == nil else { return }
        if let why = unavailable(key) { state = .failed(why); return }
        guard let chip = McuBoards.shared.chip(key),
              let t = Self.tools(variant: chip.variant, usbDebugPort: true, toolsDir: McuToolchain.packageTools) else { return }
        boardKey = key
        let elf = elf(for: key)
        program = elf.map { $0.lastPathComponent.replacingOccurrences(of: ".ino.elf", with: "") }
        state = .starting("Connecting to the board…")
        frames = []; variables = []; stoppedAt = ""; rest = ""
        try? FileManager.default.removeItem(at: Self.log)

        let g = Process()
        g.executableURL = t.gdb
        g.arguments = ["--interpreter=mi2", "-nx"] + (elf.map { [$0.path] } ?? [])
        // Handed over as variables: no path is ever written inside a command. And a PATH without Python: Espressif's
        // launcher then takes its GDB without Python, which starts at once.
        g.environment = ProcessInfo.processInfo.environment.merging(["OCD": t.openocd.path, "OCD_SCRIPTS": t.scripts.path, "OCD_CONFIG": t.config, "OCD_LOG": Self.log.path, "PATH": "/bin"]) { $1 }
        // From “/”: GDB climbs the folders to name its own, which the space of a plugin forbids, then crashes on the
        // empty answer when it reads a program (measured, 30 December 2026).
        g.currentDirectoryURL = URL(fileURLWithPath: "/")
        let inPipe = Pipe(), outPipe = Pipe()
        g.standardInput = inPipe; g.standardOutput = outPipe; g.standardError = outPipe
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            guard !text.isEmpty else { h.readabilityHandler = nil; return }
            Task { @MainActor [weak self] in self?.fromGDB(text) }
        }
        g.terminationHandler = { [weak self] ended in Task { @MainActor [weak self] in self?.gdbEnded(ended) } }
        do { try g.run() } catch { state = .failed("GDB could not start (\(error.localizedDescription))."); return }
        gdb = g
        gdbIn = inPipe.fileHandleForWriting
        for c in ["-gdb-set mi-async on", "-gdb-set confirm off", "-gdb-set pagination off", "-gdb-set remotetimeout 20", Self.attach, "-exec-continue"] { send(c) }
        Log.info("Debugger: started for \(chip.shortName) (\(t.config))\(elf.map { ", program \($0.lastPathComponent)" } ?? ", no program file: addresses only").")
    }

    nonisolated static var log: URL { McuToolchain.state.appendingPathComponent("debugger.log") }

    /// OpenOCD at the other end of a pipe: its three ports stay closed. When GDB leaves, the program goes on:
    /// left alone, the board stayed frozen where it was paused (measured, 30 December 2026).
    nonisolated static let attach: String = {
        let line = #"target extended-remote | exec "$OCD" -s "$OCD_SCRIPTS" -c "log_output {$OCD_LOG}" -c "gdb_port pipe" -c "tcl_port disabled" -c "telnet_port disabled" -f "$OCD_CONFIG" -c "init" -c "[target current] configure -event gdb-detach {resume}""#
        return "-interpreter-exec console \"" + line.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }()

    /// Why it did not reach the board: what OpenOCD calls an error, else its last words.
    nonisolated static func reason(_ log: String) -> String {
        let errors = log.components(separatedBy: .newlines).filter { $0.contains("Error:") }.map { String($0[$0.range(of: "Error:")!.upperBound...]).trimmingCharacters(in: .whitespaces) }
        return errors.isEmpty ? McuToolchain.lastLines(log) : errors.prefix(2).joined(separator: ". ")
    }

    private func gdbEnded(_ ended: Process) {
        guard ended === gdb else { return }
        gdb = nil; gdbIn = nil
        if case .failed = state { return }
        if state != .off { fail("The debugger stopped.") }
    }

    private func fail(_ message: String) {
        let said = Self.reason((try? String(contentsOf: Self.log, encoding: .utf8)) ?? "")
        state = .failed("The debugger could not reach the board. " + (said.isEmpty ? message : said))
        Log.info("Debugger: \(message) \(said)")
        let g = gdb
        gdb = nil; gdbIn = nil
        if let g, g.isRunning { g.terminate() }
    }

    private func send(_ command: String) {
        guard let gdbIn else { return }
        try? gdbIn.write(contentsOf: Data((command + "\n").utf8))
    }

    private func fromGDB(_ text: String) {
        rest += text
        while let nl = rest.firstIndex(of: "\n") {
            let line = String(rest[rest.startIndex..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
            rest.removeSubrange(rest.startIndex...nl)
            guard let r = MIRecord.parse(line) else { continue }
            apply(r)
        }
    }

    private func apply(_ r: MIRecord) {
        switch (r.kind, r.name) {
        case ("*", "running"):
            state = .running; frames = []; variables = []; stoppedAt = ""
        case ("*", "stopped"):
            state = .paused
            stoppedAt = r.fields["frame"].map(Self.place) ?? ""
            send("-stack-list-frames 0 7")
            send("-stack-list-variables --simple-values")
        case ("^", "done"):
            if let stack = r.fields["stack"] {
                frames = stack.items.enumerated().compactMap { i, f in
                    guard let fr = f["frame"] else { return nil }
                    return Frame(id: i, function: fr["func"]?.text ?? "??", place: Self.where_(fr))
                }
            }
            if let vars = r.fields["variables"] {
                variables = vars.items.compactMap { v in
                    guard let n = v["name"]?.text else { return nil }
                    return Variable(name: n, value: v["value"]?.text ?? "…", type: v["type"]?.text ?? "")
                }
            }
        case ("^", "error"):
            let msg = r.fields["msg"]?.text ?? "GDB reported an error."
            if msg.contains("is running") { break }
            Log.info("Debugger: \(msg)")
            if case .starting = state { fail(msg) }
        default: break
        }
    }

    nonisolated static func where_(_ frame: MIValue) -> String {
        if let file = frame["file"]?.text, let line = frame["line"]?.text { return "\((file as NSString).lastPathComponent):\(line)" }
        return frame["addr"]?.text ?? ""
    }
    nonisolated static func place(_ frame: MIValue) -> String {
        let f = frame["func"]?.text ?? "??"
        let w = where_(frame)
        return f == "??" ? w : "\(f)() · \(w)"
    }

    func pause() { if state == .running { send("-exec-interrupt") } }
    func resume() { if state == .paused { send("-exec-continue") } }

    func stop() {
        if gdb != nil {
            if state == .running { send("-exec-interrupt") }
            send("-target-detach"); send("-gdb-exit")
        }
        let g = gdb
        gdb = nil; gdbIn = nil
        state = .off; frames = []; variables = []; stoppedAt = ""; boardKey = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            if let g, g.isRunning { g.terminate() }
        }
        Log.info("Debugger: stopped, the board runs on.")
    }
}
