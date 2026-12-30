import Foundation
import NemekaKit

/// THE REFERENCE OF MAIXPY, IN THE VERSION OF THIS CAMERA. What a model remembers of MaixPy is often out of date.
nonisolated struct MaixGuide: Codable, Equatable, Sendable {
    var maixpy: String
    var models: [String]
    var fonts: [String]
    var modules: [String: String]

    private static func file(_ version: String) -> URL {
        let safe = version.filter { $0.isLetter || $0.isNumber || $0 == "." }
        return Folder.data.appendingPathComponent(".state/guide/guide-\(safe).json")
    }

    static func exists(_ version: String) -> Bool { FileManager.default.fileExists(atPath: file(version).path) }
    static func load(_ version: String) -> MaixGuide? { Store.load(MaixGuide.self, from: file(version)) }
    func save() { Store.save(self, to: Self.file(maixpy)) }

    /// The newest one kept, for a camera that is not here.
    static func newest() -> MaixGuide? {
        let dir = file("0").deletingLastPathComponent()
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .compactMap { $0.hasPrefix("guide-") && $0.hasSuffix(".json") ? String($0.dropFirst(6).dropLast(5)) : nil }
        return versions.max { $0.compare($1, options: .numeric) == .orderedAscending }.flatMap(load)
    }

    /// Read on the camera itself: every module of its MaixPy, its models and its fonts.
    static let program = """
        import base64, glob, json, os, zlib, maix
        root = os.path.join(os.path.dirname(maix.__file__), "_maix")
        modules = {}
        for d, _, names in os.walk(root):
            for n in names:
                if n.endswith(".pyi"):
                    p = os.path.join(d, n)
                    key = os.path.relpath(p, root)[:-4].replace("/__init__", "").replace("/", ".")
                    if key != "__init__":
                        modules[key] = open(p, encoding="utf-8").read()
        out = {"maixpy": maix.__version__, "modules": modules,
               "models": sorted(glob.glob("/root/models/*.mud")),
               "fonts": sorted(f for f in glob.glob("/maixapp/share/font/*") if f.endswith((".ttf", ".otf")))}
        c = zlib.compressobj(9, zlib.DEFLATED, -15)
        text = base64.b64encode(c.compress(json.dumps(out).encode()) + c.flush()).decode()
        print("NEMEKA-GUIDE-BEGIN")
        for i in range(0, len(text), 4000):
            print(text[i:i + 4000], flush=True)
        print("NEMEKA-GUIDE-END")
        """

    static func read(_ output: String) -> MaixGuide? {
        guard let a = output.range(of: "NEMEKA-GUIDE-BEGIN"), let b = output.range(of: "NEMEKA-GUIDE-END", range: a.upperBound..<output.endIndex),
              let packed = Data(base64Encoded: String(output[a.upperBound..<b.lowerBound]), options: .ignoreUnknownCharacters),
              let plain = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(MaixGuide.self, from: plain)
    }
}

/// The reference, searched by names or by words.
nonisolated struct MaixIndex: Sendable {
    struct Entry: Equatable, Sendable {
        enum Kind: Sendable { case type, function }
        var module: String
        var owner = ""
        var name: String
        var signature = ""
        var doc: [String] = []
        var fields: [String] = []
        var kind: Kind

        var path: String { [module, owner, name].filter { !$0.isEmpty }.joined(separator: ".") }
        var first: String { doc.first ?? "" }

        init(module: String, owner: String = "", name: String, signature: String = "", doc: [String] = [], kind: Kind) {
            self.module = module; self.owner = owner; self.name = name; self.signature = signature; self.doc = doc; self.kind = kind
        }
    }

    let entries: [Entry]

    init(_ modules: [String: String]) {
        entries = modules.keys.sorted().flatMap { Self.parse($0, modules[$0] ?? "") }
    }

    static func parse(_ module: String, _ source: String) -> [Entry] {
        var out: [Entry] = [], constants: [String] = []
        var owner = "", target: Int?, reading = false
        func add(_ text: String) { if let t = target, !text.isEmpty { out[t].doc.append(text) } }
        func word(_ s: Substring) -> String { String(s.prefix { $0.isLetter || $0.isNumber || $0 == "_" }) }

        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if reading {
                add(plain(line.replacingOccurrences(of: "\"\"\"", with: "")))
                reading = !line.hasSuffix("\"\"\"")
                continue
            }
            let inside = raw.hasPrefix(" ")
            if line.hasPrefix("\"\"\"") {
                add(plain(line.replacingOccurrences(of: "\"\"\"", with: "")))
                reading = line.count == 3 || !line.hasSuffix("\"\"\"")
            } else if line.hasPrefix("class "), !inside {
                owner = word(line.dropFirst(6))
                out.append(Entry(module: module, name: owner, kind: .type))
                target = out.count - 1
            } else if line.hasPrefix("def ") {
                if !inside { owner = "" }
                let name = word(line.dropFirst(4))
                var signature = plain(String(line.dropFirst(4 + name.count)))
                if signature.hasSuffix(":") { signature.removeLast() }
                signature = signature.replacingOccurrences(of: "(self, ", with: "(").replacingOccurrences(of: "(self)", with: "()")
                if name == "__init__" {
                    target = out.lastIndex { $0.kind == .type && $0.name == owner }
                    if let t = target, out[t].signature.isEmpty { out[t].signature = signature.replacingOccurrences(of: " -> None", with: "") }
                } else if name.hasPrefix("_") {
                    target = nil
                } else {
                    out.append(Entry(module: module, owner: owner, name: name, signature: signature, kind: .function))
                    target = out.count - 1
                }
            } else if let colon = line.firstIndex(of: ":"), word(line[...]).count == line.distance(from: line.startIndex, to: colon), colon != line.startIndex {
                let field = plain(String(line.prefix { $0 != "#" && $0 != "=" })).trimmingCharacters(in: .whitespaces)
                if !inside { constants.append(word(line[...])) }
                else if let t = out.lastIndex(where: { $0.kind == .type && $0.name == owner }) { out[t].fields.append(field) }
            }
        }
        for i in out.indices where out[i].doc.first == "Members:" { out[i].doc = ["One of: " + out[i].doc.dropFirst().joined(separator: ", ")] }
        if !constants.isEmpty { out.append(Entry(module: module, name: "constants", doc: [constants.joined(separator: ", ")], kind: .function)) }
        return out
    }

    private static func plain(_ s: String) -> String { s.replacingOccurrences(of: "maix._maix.", with: "") }

    static let most = 7_000

    func search(_ query: String, most: Int = MaixIndex.most) -> String {
        let terms = query.split { $0 == "," || $0 == ";" || $0.isWhitespace }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()`'\"")) }.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return "" }
        var shown: [String] = [], left: [String] = []
        for t in terms {
            let found = named(t)
            if found.isEmpty { left.append(t.lowercased()) } else { shown += found.map(sheet) }
            let others = entries.filter { $0.module.lowercased() == t.lowercased() && $0.owner.isEmpty && !found.contains($0) }
            if !others.isEmpty { shown.append("\(others[0].module) also has: " + others.map { $0.name }.joined(separator: ", ")) }
        }
        if !left.isEmpty || shown.isEmpty { shown += about(terms.map { $0.lowercased() }).map(sheet) }
        var out = "", seen: Set<String> = []
        for s in shown where seen.insert(s).inserted {
            if out.count + s.count > most {
                let room = most - out.count
                if room > 400 { out += s.prefix(room) + "\n(cut: ask for one name at a time to read the rest)\n" }
                break
            }
            out += s + "\n"
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func named(_ term: String) -> [Entry] {
        var parts = term.split(separator: ".").map { $0.lowercased() }
        if parts.first == "maix" { parts.removeFirst() }
        guard let last = parts.last else { return [] }
        let before = parts.dropLast()
        let exact = entries.filter { e in
            guard e.name.lowercased() == last else { return false }
            let module = e.module.lowercased()
            let places: [String] = [e.owner.lowercased(), module] + module.split(separator: ".").map(String.init)
            return before.allSatisfy(places.contains)
        }
        if !exact.isEmpty { return Array((exact.filter { $0.kind == .type } + exact.filter { $0.kind != .type }).prefix(4)) }
        let module = parts.joined(separator: ".")
        return entries.filter { $0.module.lowercased() == module && $0.owner.isEmpty }
    }

    private func about(_ words: [String]) -> [Entry] {
        var ranked: [(entry: Entry, score: Int)] = []
        for e in entries {
            let parts: [String] = [e.module, e.owner] + e.name.split(separator: "_").map(String.init)
            let names = Set(parts.map { $0.lowercased() })
            let path = e.path.lowercased(), text = e.doc.prefix(3).joined(separator: " ").lowercased()
            var score = 0, hits = 0
            for w in words {
                if names.contains(w) { score += 5; hits += 1 }
                else if w.count > 3, path.contains(w) { score += 3; hits += 1 }
                else if w.count > 2, text.contains(w) { score += 2; hits += 1 }
            }
            if hits > 0 { ranked.append((e, score + hits * hits)) }
        }
        return Self.best(ranked, 7)
    }

    private static func best(_ list: [(entry: Entry, score: Int)], _ most: Int) -> [Entry] {
        let sorted = list.sorted { a, b in a.score == b.score ? a.entry.path < b.entry.path : a.score > b.score }
        return sorted.prefix(most).map { $0.entry }
    }

    /// “has no attribute …”: what there is instead.
    func instead(_ error: String) -> String? {
        func quoted(after mark: String) -> String? {
            guard let a = error.range(of: mark + "'"), let b = error[a.upperBound...].firstIndex(of: "'") else { return nil }
            return String(error[a.upperBound..<b])
        }
        let owned = quoted(after: "module ") ?? quoted(after: "Error: ") ?? quoted(after: " from ")
        guard let owned, owned == "maix" || owned.hasPrefix("maix."), let wrong = quoted(after: "attribute ") ?? quoted(after: "import name ") else { return nil }
        let parts = owned.replacingOccurrences(of: "maix._maix.", with: "").split(separator: ".").map(String.init)
        if parts == ["maix"] {
            let modules = Set(entries.map { String($0.module.prefix { $0 != "." }) }).sorted()
            return "maix has no \(wrong). Its modules: \(modules.joined(separator: ", "))."
        }
        let holder = parts.dropLast().joined(separator: "."), last = parts.last ?? ""
        let inClass = entries.contains { $0.kind == .type && $0.name == last && $0.module == holder }
        let owner = inClass ? last : "", module = inClass ? holder : parts.joined(separator: ".")
        let there = entries.filter { $0.module == module && $0.owner == owner && $0.name != "constants" }
        guard !there.isEmpty else { return nil }
        if !inClass, wrong == wrong.uppercased(), let stem = wrong.split(separator: "_").first,
           let all = entries.first(where: { $0.module == module && $0.name == "constants" })?.doc.first {
            let alike = all.components(separatedBy: ", ").filter { $0.hasPrefix(stem) }
            if !alike.isEmpty { return "\(module) has no \(wrong). There are: \(alike.joined(separator: ", "))." }
        }
        let mine = Self.words(wrong), letters = Array(wrong.lowercased())
        let near = Self.best(there.map { e in
            let said = Set(e.first.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
            let score = Self.words(e.name).intersection(mine).count * 6 + said.intersection(mine).count * 5
            return (e, score - Self.distance(Array(e.name.lowercased()), letters))
        }, 3)
        let place = inClass ? "\(module).\(owner)" : module
        var out = "\(place) has no \(wrong). The closest it has:\n" + sheet(near[0])
        for e in near.dropFirst() { out += "\n" + e.path + e.signature + (e.first.isEmpty ? "" : "   # " + e.first) }
        if there.count > 3 { out += "\nAll it has: " + there.map { $0.name }.joined(separator: ", ") }
        return out
    }
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count { (corner, row[j]) = (row[j], min(row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))) }
        }
        return row[b.count]
    }
    private static func words(_ s: String) -> Set<String> { Set(s.lowercased().split(separator: "_").map(String.init)) }

    private func sheet(_ e: Entry) -> String {
        guard e.kind == .type else {
            return "\(e.path)\(e.signature)\n" + e.doc.map { "    " + $0 }.joined(separator: "\n")
        }
        let methods = entries.filter { $0.module == e.module && $0.owner == e.name }
        var out: [String] = [e.path + e.signature]
        out += e.doc.prefix(3).map { "    " + $0 }
        if !e.fields.isEmpty { out.append("  fields: " + e.fields.joined(separator: ", ")) }
        if methods.count > 40 {
            out.append("  " + methods.map { "." + $0.name }.joined(separator: " "))
            out.append("  (\(methods.count) methods: ask for one, for example \(e.path).\(methods[0].name), to read how it is called)")
        } else {
            for m in methods { out.append("  ." + m.name + m.signature + (m.first.isEmpty ? "" : "   # " + m.first)) }
        }
        return out.joined(separator: "\n")
    }
}
