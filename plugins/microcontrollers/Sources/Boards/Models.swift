import Foundation

/// A board seen on a USB serial port. `key` recognises it from one plug to the next.
nonisolated struct McuPort: Identifiable, Equatable, Hashable, Sendable {
    var path: String
    var vendorID: Int
    var productID: Int
    var product: String
    var vendor: String
    var serial: String
    var location: Int

    var id: String { path }

    var key: String {
        serial.isEmpty ? String(format: "%04x:%04x@%x", vendorID, productID, location) : serial
    }

    var shortPort: String { path.replacingOccurrences(of: "/dev/cu.", with: "") }
}

nonisolated enum McuFamily: String, Codable, Sendable, CaseIterable {
    case esp32, rp2040, avr, flipper, unknown
}

nonisolated struct McuGuess: Equatable, Sendable {
    var family: McuFamily
    var name: String
    var certain: Bool
    var fqbn: String?
}

/// What the USB identity already says, before the port is opened.
nonisolated enum McuUSB {
    static func guess(vendorID: Int, productID: Int, product: String) -> McuGuess {
        let p = product.lowercased()
        switch vendorID {
        case 0x303A:
            switch productID {
            case 0x1001:
                return McuGuess(family: .esp32, name: "ESP32 (USB native)", certain: false, fqbn: nil)
            case 0x0002: return McuGuess(family: .esp32, name: "ESP32-S2", certain: true, fqbn: "esp32:esp32:esp32s2")
            case 0x1002, 0x0009: return McuGuess(family: .esp32, name: "ESP32-S3", certain: true, fqbn: "esp32:esp32:esp32s3")
            default: return McuGuess(family: .esp32, name: "ESP32 board", certain: false, fqbn: nil)
            }
        case 0x2341, 0x2A03, 0x1B4F:
            switch productID {
            case 0x0070: return McuGuess(family: .esp32, name: "Arduino Nano ESP32", certain: true, fqbn: "esp32:esp32:nano_nora")
            case 0x0043, 0x0001, 0x0243: return McuGuess(family: .avr, name: "Arduino Uno", certain: true, fqbn: "arduino:avr:uno")
            case 0x0042, 0x0010: return McuGuess(family: .avr, name: "Arduino Mega 2560", certain: true, fqbn: "arduino:avr:mega")
            case 0x8036, 0x0036: return McuGuess(family: .avr, name: "Arduino Leonardo", certain: true, fqbn: "arduino:avr:leonardo")
            case 0x8037, 0x0037: return McuGuess(family: .avr, name: "Arduino Micro", certain: true, fqbn: "arduino:avr:micro")
            default: return McuGuess(family: .avr, name: "Arduino board", certain: false, fqbn: nil)
            }
        case 0x2E8A:
            let pico2 = p.contains("2")
            return McuGuess(family: .rp2040, name: pico2 ? "Raspberry Pi Pico 2" : "Raspberry Pi Pico",
                            certain: false, fqbn: pico2 ? "rp2040:rp2040:rpipico2" : "rp2040:rp2040:rpipico")
        case 0x0483 where productID == 0x5740 && p.contains("flip"):
            return McuGuess(family: .flipper, name: "Flipper Zero", certain: true, fqbn: nil)
        case 0x10C4: return adapter("CP210x")
        case 0x1A86: return adapter("CH340")
        case 0x0403: return adapter("FTDI")
        case 0x067B: return adapter("PL2303")
        default:
            if p.contains("esp32") { return McuGuess(family: .esp32, name: "ESP32 board", certain: false, fqbn: nil) }
            return McuGuess(family: .unknown, name: product.isEmpty ? "USB serial device" : product, certain: false, fqbn: nil)
        }
    }

    private static func adapter(_ chip: String) -> McuGuess {
        McuGuess(family: .esp32, name: "USB-serial board (\(chip))", certain: false, fqbn: nil)
    }

    /// Reading a chip restarts it, and may restart another device behind a serial adapter:
    /// only Espressif's own USB port is read without being asked.
    static func probesByItself(vendorID: Int) -> Bool { vendorID == 0x303A }

    static func isBoard(_ port: McuPort) -> Bool {
        port.vendorID != 0 && port.path.hasPrefix("/dev/cu.")
    }
}

/// What the chip says of itself (esptool 4 and 5).
nonisolated struct McuChip: Codable, Equatable, Sendable {
    var chip: String
    var features: String
    var mac: String
    var flashMB: Int?
    var psramMB: Int?
    var crystal: String

    var variant: String {
        let raw = shortName.lowercased().replacingOccurrences(of: "-", with: "")
        if McuTarget.espVariants.contains(raw) { return raw }
        for v in McuTarget.espVariants.sorted() where v != "esp32" && raw.hasPrefix(v) { return v }
        return raw.hasPrefix("esp32") ? "esp32" : raw
    }

    var shortName: String { chip.split(separator: " ").first.map(String.init) ?? chip }

    static func parse(_ output: String) -> McuChip? {
        var chip = "", features = "", mac = "", crystal = ""
        var flash: Int?
        for raw in output.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Chip is ") {
                chip = String(line.dropFirst("Chip is ".count))
            } else if let v = value(line, "Chip type") {
                chip = v
            } else if let v = value(line, "Features") {
                features = v
            } else if let v = value(line, "MAC"), mac.isEmpty {
                mac = v
            } else if line.hasPrefix("Crystal is ") {
                crystal = String(line.dropFirst("Crystal is ".count))
            } else if let v = value(line, "Crystal frequency") {
                crystal = v
            } else if let v = value(line, "Detected flash size") {
                flash = Int(v.filter(\.isNumber))
            }
        }
        guard !chip.isEmpty else { return nil }
        return McuChip(chip: chip, features: features, mac: mac, flashMB: flash,
                       psramMB: megabytes(after: "PSRAM", in: features), crystal: crystal)
    }

    private static func value(_ line: String, _ key: String) -> String? {
        guard line.hasPrefix(key + ":") else { return nil }
        return line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
    }

    static func megabytes(after word: String, in text: String) -> Int? {
        guard let r = text.range(of: word) else { return nil }
        let rest = text[r.upperBound...].drop { !$0.isNumber }
        let digits = rest.prefix { $0.isNumber }
        guard let n = Int(digits) else { return nil }
        return rest.dropFirst(digits.count).hasPrefix("KB") ? nil : n
    }

    var memory: String {
        var parts: [String] = []
        if let f = flashMB { parts.append("\(f) MB flash") }
        if let p = psramMB { parts.append("\(p) MB PSRAM") }
        return parts.joined(separator: " · ")
    }
}

/// The Arduino board and its options, chosen from the chip: what the Arduino IDE asks in six menus.
nonisolated struct McuTarget: Codable, Equatable, Sendable {
    var fqbn: String
    var options: [String: String]
    var baud: Int

    var full: String {
        options.isEmpty ? fqbn : fqbn + ":" + options.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    /// 8 MB or more: Arduino's own table for that size gives the program 3 MB instead of 1.25, and keeps the saved settings.
    var withRoomyPartition: McuTarget {
        let prefix = "esp32:esp32:"
        guard options["PartitionScheme"] == nil, fqbn.hasPrefix(prefix),
              Self.espVariants.contains(String(fqbn.dropFirst(prefix.count))) else { return self }
        let scheme: String?
        switch options["FlashSize"] {
        case "8M": scheme = "default_8MB"
        case "16M", "32M": scheme = "app3M_fat9M_16MB"
        default: scheme = nil
        }
        guard let scheme else { return self }
        var t = self
        t.options["PartitionScheme"] = scheme
        return t
    }

    static let espVariants: Set<String> = ["esp32", "esp32s2", "esp32s3", "esp32c2", "esp32c3", "esp32c5", "esp32c6", "esp32h2", "esp32p4"]
    static let nativeUSB: Set<String> = ["esp32s2", "esp32s3", "esp32c3", "esp32c5", "esp32c6", "esp32h2", "esp32p4"]

    static func from(chip: McuChip?, guess: McuGuess, port: McuPort) -> McuTarget {
        if let fqbn = guess.fqbn, guess.certain, chip == nil || fqbn.hasPrefix("esp32:esp32:nano") {
            return McuTarget(fqbn: fqbn, options: [:], baud: 115_200)
        }
        if let chip, let fixed = forChip(chip) { return fixed }
        guard let chip, espVariants.contains(chip.variant) else {
            return McuTarget(fqbn: guess.fqbn ?? "esp32:esp32:esp32", options: [:], baud: 115_200)
        }
        var options: [String: String] = [:]
        let v = chip.variant
        if let mb = chip.flashMB, [2, 4, 8, 16, 32].contains(mb), v != "esp32c2" { options["FlashSize"] = "\(mb)M" }
        if let mb = chip.psramMB, mb > 0, v == "esp32" || v == "esp32s2" || v == "esp32s3" {
            options["PSRAM"] = (v == "esp32s3" && mb >= 8) ? "opi" : "enabled"
        }
        if port.vendorID == 0x303A, nativeUSB.contains(v) {
            options["CDCOnBoot"] = "cdc"
        }
        return McuTarget(fqbn: "esp32:esp32:\(v)", options: options, baud: 115_200)
    }

    static func forChip(_ chip: McuChip) -> McuTarget? {
        chip.variant.hasPrefix("esp8266") ? McuTarget(fqbn: "esp8266:esp8266:nodemcuv2", options: [:], baud: 115_200) : nil
    }

    static let choices: [(fqbn: String, name: String)] = [
        ("esp32:esp32:esp32", "ESP32 Dev Module"),
        ("esp32:esp32:esp32s2", "ESP32S2 Dev Module"),
        ("esp32:esp32:esp32s3", "ESP32S3 Dev Module"),
        ("esp32:esp32:esp32c3", "ESP32C3 Dev Module"),
        ("esp32:esp32:esp32c6", "ESP32C6 Dev Module"),
        ("esp32:esp32:esp32h2", "ESP32H2 Dev Module"),
        ("esp32:esp32:nano_nora", "Arduino Nano ESP32"),
        ("esp32:esp32:XIAO_ESP32S3", "Seeed XIAO ESP32S3"),
        ("esp32:esp32:XIAO_ESP32C3", "Seeed XIAO ESP32C3"),
        ("esp8266:esp8266:nodemcuv2", "NodeMCU 1.0 (ESP8266)"),
        ("esp8266:esp8266:generic", "Generic ESP8266 Module"),
        ("esp8266:esp8266:d1_mini", "Wemos D1 mini (ESP8266)"),
        ("rp2040:rp2040:rpipico", "Raspberry Pi Pico"),
        ("rp2040:rp2040:rpipicow", "Raspberry Pi Pico W"),
        ("rp2040:rp2040:rpipico2", "Raspberry Pi Pico 2"),
        ("arduino:avr:uno", "Arduino Uno"),
        ("arduino:avr:nano", "Arduino Nano"),
        ("arduino:avr:mega", "Arduino Mega 2560"),
        ("arduino:avr:leonardo", "Arduino Leonardo")
    ]

    static func name(of fqbn: String) -> String {
        choices.first { $0.fqbn == fqbn }?.name ?? fqbn
    }

    var pack: McuPack? { McuPack.allCases.first { fqbn.hasPrefix($0.core + ":") } }

    static let speeds = [9_600, 19_200, 38_400, 57_600, 74_880, 115_200, 230_400, 460_800, 921_600]
}

nonisolated enum McuPack: String, CaseIterable, Codable, Sendable {
    case esp32, pico, avr
    case esp8266

    var core: String {
        switch self { case .esp32: "esp32:esp32"; case .pico: "rp2040:rp2040"; case .avr: "arduino:avr"; case .esp8266: "esp8266:esp8266" }
    }
    var title: String {
        switch self { case .esp32: "ESP32 boards (Espressif)"; case .pico: "Pico boards (RP2040, RP2350)"; case .avr: "Arduino boards (Uno, Mega, Nano)"; case .esp8266: "ESP8266 boards (NodeMCU, Wemos)" }
    }
    var size: String {
        switch self { case .esp32: "600 MB to 1 GB, only for your chips"; case .pico: "about 200 MB"; case .avr: "about 60 MB"; case .esp8266: "about 150 MB" }
    }
    var index: String? {
        switch self {
        case .esp32: "https://espressif.github.io/arduino-esp32/package_esp32_index.json"
        case .pico: "https://github.com/earlephilhower/arduino-pico/releases/download/global/package_rp2040_index.json"
        case .esp8266: "https://arduino.esp8266.com/stable/package_esp8266com_index.json"
        case .avr: nil
        }
    }

    static func forFamily(_ family: McuFamily) -> McuPack? {
        switch family { case .esp32: .esp32; case .rp2040: .pico; case .avr: .avr; case .flipper, .unknown: nil }
    }
}

/// What the compiler said, read.
nonisolated enum McuBuildOutput {
    static func size(_ output: String) -> (bytes: Int, percent: Int)? {
        guard let line = output.components(separatedBy: .newlines).first(where: { $0.contains("Sketch uses") }) else { return nil }
        let numbers = line.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }

    static func ram(_ output: String) -> (bytes: Int, percent: Int)? {
        guard let line = output.components(separatedBy: .newlines).first(where: { $0.contains("Global variables use") }) else { return nil }
        let numbers = line.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count >= 2, line.contains("%") else { return nil }
        return (numbers[0], numbers[1])
    }

    static func errors(_ output: String) -> String {
        let lines = output.components(separatedBy: .newlines)
        let kept = lines.filter { $0.contains("error:") || $0.contains("Error") || $0.contains("undefined reference") || $0.contains("No such file") }
        let picked = kept.isEmpty ? Array(lines.suffix(30)) : Array(kept.prefix(30))
        return picked.joined(separator: "\n")
    }

    /// For the page: what the compiler reproaches, by line, else the last words of the program.
    static func why(_ output: String) -> String {
        let found = output.components(separatedBy: .newlines).compactMap { line -> String? in
            guard let r = line.range(of: "error: ") else { return nil }
            let said = String(line[r.upperBound...]), place = line[..<r.lowerBound].split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let at = place.firstIndex(where: { Int($0) != nil }), at > 0 else { return said }
            let file = (place[at - 1] as NSString).lastPathComponent
            return file.hasSuffix(".ino") ? "Line \(place[at]): \(said)" : "\(file), line \(place[at]): \(said)"
        }
        guard !found.isEmpty else { return McuToolchain.lastLines(output) }
        return found.prefix(3).joined(separator: "  ·  ") + (found.count > 3 ? "  ·  and \(found.count - 3) more" : "")
    }

    static func sketchName(_ raw: String) -> String {
        let mapped = raw.unicodeScalars.map { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") ? Character($0) : "_" }
        var s = String(mapped)
        while s.contains("__") { s = s.replacingOccurrences(of: "__", with: "_") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        if s.isEmpty { s = "sketch" }
        if let first = s.first, first.isNumber { s = "s_" + s }
        return String(s.prefix(60))
    }

    static func looksLikePlaceholder(_ code: String, replacing old: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let isProgram = trimmed.contains("setup(") || trimmed.contains("app_main(") || trimmed.contains("loop(")
        return trimmed.count < 200 && !isProgram && old.count > 1_000
    }

    static func pathIncludes(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("#include"), let q = line.firstIndex(of: "\"") else { return nil }
            let rest = line[line.index(after: q)...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            let path = String(rest[..<end])
            return path.contains("libraries/") ? path : nil
        }
    }

    static func missingHeaders(_ output: String) -> [String] {
        var out: [String] = []
        for line in output.components(separatedBy: .newlines) {
            guard let r = line.range(of: "fatal error: ") else { continue }
            let rest = line[r.upperBound...]
            guard let colon = rest.range(of: ": No such file") else { continue }
            let header = rest[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
            if !header.isEmpty, !header.contains(" "), !out.contains(header) { out.append(header) }
        }
        return out
    }

    static func library(providing header: String, in json: String) -> (name: String, version: String)? {
        guard let start = json.firstIndex(of: "{"),
              let data = String(json[start...]).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let libs = root["libraries"] as? [[String: Any]] else { return nil }
        let stem = ((header as NSString).deletingPathExtension).lowercased().filter { $0.isLetter || $0.isNumber }
        var hits: [(name: String, version: String, score: Int)] = []
        for lib in libs {
            guard let name = lib["name"] as? String, let latest = lib["latest"] as? [String: Any] else { continue }
            let provides = latest["provides_includes"] as? [String] ?? []
            guard provides.contains(header) else { continue }
            let simple = name.lowercased().filter { $0.isLetter || $0.isNumber }
            let score = simple == stem ? 0 : (simple.contains(stem) || stem.contains(simple)) ? 1 : 2
            hits.append((name, latest["version"] as? String ?? "", score))
        }
        guard let best = hits.min(by: { $0.score < $1.score }) else { return nil }
        return (best.name, best.version)
    }

    static func baud(in code: String) -> Int? {
        guard let r = code.range(of: "Serial.begin(") else { return nil }
        return Int(code[r.upperBound...].prefix { $0.isNumber })
    }
}

nonisolated struct KnownBoard: Codable, Equatable, Sendable, Identifiable {
    var key: String
    var name: String
    var chip: McuChip?
    var target: McuTarget
    var lastSeen: Date
    var lastPort: String
    var edited: Bool?
    var notEspressif: Bool?
    var lastProgram: String?
    var lastProgramAt: Date?

    var id: String { key }
}

nonisolated struct McuUsedLibrary: Equatable, Sendable {
    var name: String
    var version: String
    var path: String
}

/// The exact versions of the last build that worked, in the project's sketch.yaml: an arduino-cli profile.
nonisolated enum McuSketchYAML {
    static let profile = "nemeka_last_good"

    static func usedLibraries(_ output: String) -> [McuUsedLibrary] {
        var out: [McuUsedLibrary] = []
        var inTable = false
        for raw in output.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Used library") { inTable = true; continue }
            if line.hasPrefix("Used platform") || line.isEmpty { inTable = false; continue }
            guard inTable, let slash = line.range(of: " /") else { continue }
            let path = String(line[line.index(after: slash.lowerBound)...]).trimmingCharacters(in: .whitespaces)
            let words = line[..<slash.lowerBound].split(separator: " ").map(String.init)
            guard words.count >= 2 else { continue }
            out.append(McuUsedLibrary(name: words.dropLast().joined(separator: " "), version: words.last ?? "", path: path))
        }
        return out
    }

    static func isPlatformLibrary(_ path: String) -> Bool {
        path.contains("/hardware/") && path.contains("/packages/")
    }

    struct LastGood: Equatable, Sendable {
        var date: String
        var fqbn: String
        var platform: String
        var platformVersion: String
        var libraries: [String: String]
    }

    static func render(fqbn: String, port: String?, platform: String, platformVersion: String, indexURL: String?,
                       libraries: [McuUsedLibrary], date: Date = Date()) -> String {
        let day = ISO8601DateFormatter().string(from: date)
        var y = "# Written by Nemeka after a build that worked. Build it again the same way:\n"
        y += "#   arduino-cli compile --profile \(profile)\n"
        y += "default_fqbn: \(fqbn)\n"
        if let port { y += "default_port: \(port)\n" }
        y += "profiles:\n  \(profile):\n    notes: built fine by Nemeka on \(day)\n    fqbn: \(fqbn)\n"
        y += "    platforms:\n      - platform: \(platform) (\(platformVersion))\n"
        if let indexURL { y += "        platform_index_url: \(indexURL)\n" }
        if !libraries.isEmpty {
            y += "    libraries:\n"
            for l in libraries { y += "      - \(l.name) (\(l.version))\n" }
        }
        return y
    }

    static func lastGood(_ yaml: String) -> LastGood? {
        var g = LastGood(date: "", fqbn: "", platform: "", platformVersion: "", libraries: [:])
        var inProfile = false, inLibs = false
        for raw in yaml.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("  \(profile):") { inProfile = true; continue }
            if inProfile, !raw.hasPrefix(" "), !raw.isEmpty, !raw.hasPrefix("#") { inProfile = false }
            guard inProfile else { continue }
            if line.hasPrefix("notes: built fine by Nemeka on ") { g.date = String(line.dropFirst("notes: built fine by Nemeka on ".count)) }
            else if line.hasPrefix("fqbn: ") { g.fqbn = String(line.dropFirst(6)) }
            else if line.hasPrefix("libraries:") { inLibs = true }
            else if line.hasPrefix("platforms:") { inLibs = false }
            else if line.hasPrefix("- platform: "), let (n, v) = split(String(line.dropFirst("- platform: ".count))) { g.platform = n; g.platformVersion = v }
            else if inLibs, line.hasPrefix("- "), let (n, v) = split(String(line.dropFirst(2))) { g.libraries[n] = v }
        }
        return g.platform.isEmpty ? nil : g
    }

    private static func split(_ s: String) -> (String, String)? {
        guard s.hasSuffix(")"), let open = s.lastIndex(of: "(") else { return nil }
        let name = s[..<open].trimmingCharacters(in: .whitespaces)
        let v = s[s.index(after: open)..<s.index(before: s.endIndex)]
        return name.isEmpty ? nil : (name, String(v))
    }
}

/// A crash in clear: the addresses of a backtrace, turned into functions and lines by addr2line.
nonisolated enum McuDecoder {
    static func addresses(in line: String) -> [String] {
        let hex = "0x[0-9a-fA-F]{8}"
        if line.contains("Backtrace:") {
            guard let re = try? NSRegularExpression(pattern: "(\(hex)):\(hex)") else { return [] }
            let ns = line as NSString
            return re.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        }
        var out: [String] = []
        for key in ["MEPC", "RA"] {
            guard let re = try? NSRegularExpression(pattern: "\\b\(key)\\s*:\\s*(\(hex))") else { continue }
            let ns = line as NSString
            if let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) { out.append(ns.substring(with: m.range(at: 1))) }
        }
        return out
    }

    static func format(_ output: String) -> [String] {
        output.components(separatedBy: .newlines).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.contains("?? ??:0"), !line.hasSuffix("at ??:?") else { return nil }
            if let colon = line.range(of: ": "), line.hasPrefix("0x") { line = String(line[colon.upperBound...]) }
            let inlined = line.hasPrefix("(inlined by)")
            line = line.replacingOccurrences(of: "(inlined by) ", with: "")
            if let at = line.range(of: " at ", options: .backwards) {
                let file = (String(line[at.upperBound...]) as NSString).lastPathComponent
                line = String(line[..<at.lowerBound]) + " at " + file
            }
            return (inlined ? "  ↳ " : "↳ ") + line
        }
    }

    static func isRISCV(_ fqbn: String) -> Bool {
        let v = fqbn.split(separator: ":").dropFirst(2).first.map(String.init) ?? ""
        return v.hasPrefix("esp32") && McuTarget.espVariants.contains(v) && !Chips.xtensa.contains(v)
    }
}
