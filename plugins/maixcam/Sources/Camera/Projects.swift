import AppKit
import NemekaKit

/// THE PROGRAMS: one folder each, `main.py` and what goes with it. The person's: they stay if the plugin goes.
nonisolated enum MaixProjects {
    static var projects: URL { Folder.data.appendingPathComponent("Projects", isDirectory: true) }
    static func project(_ slug: String) -> URL { projects.appendingPathComponent(slug, isDirectory: true) }

    struct Sheet: Codable, Equatable, Sendable {
        var title: String?
        var about: String?
        var version: String?
    }
    static let sheetName = ".nemeka.json"
    static let pictureName = "picture.jpg"

    static func sheet(_ slug: String) -> Sheet { Store.load(Sheet.self, from: project(slug).appendingPathComponent(sheetName)) ?? Sheet() }
    static func save(_ sheet: Sheet, _ slug: String) { Store.save(sheet, to: project(slug).appendingPathComponent(sheetName)) }

    static func slug(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return String(words.joined(separator: "-").prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    static func title(_ slug: String) -> String { sheet(slug).title ?? readable(slug) }
    static func readable(_ slug: String) -> String {
        let words = slug.replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    static func appID(_ slug: String) -> String {
        let id = slug.replacingOccurrences(of: "-", with: "_")
        return id.first?.isLetter == true ? id : "app_" + id
    }

    static func write(_ code: String, _ slug: String) -> String? {
        let dir = project(slug)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try code.write(to: dir.appendingPathComponent("main.py"), atomically: true, encoding: .utf8)
            return nil
        } catch { return error.localizedDescription }
    }

    static func code(_ slug: String) -> String? { try? String(contentsOf: project(slug).appendingPathComponent("main.py"), encoding: .utf8) }

    /// Every line that would run, for the questions asked before.
    static func everything(_ slug: String) -> String {
        let dir = project(slug)
        return files(dir).filter { $0.hasSuffix(".py") }.compactMap { try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    }

    static func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [])
            .filter { FileManager.default.fileExists(atPath: project($0).appendingPathComponent("main.py").path) }.sorted()
    }

    static func files(_ dir: URL) -> [String] {
        guard let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        let base = dir.resolvingSymlinksInPath().path + "/"
        for case let u as URL in all where (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            let path = u.resolvingSymlinksInPath().path
            guard path.hasPrefix(base) else { continue }
            let name = String(path.dropFirst(base.count))
            if name != pictureName, !name.hasPrefix("__pycache__/"), !name.contains("/__pycache__/") { out.append(name) }
        }
        return out.sorted()
    }

    static func archive(_ slug: String, adding extra: [String: Data] = [:]) async -> Result<Data, MaixFailure> {
        let dir = project(slug), fm = FileManager.default
        let box = fm.temporaryDirectory.appendingPathComponent("nemeka-maixcam-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: box) }
        let root = box.appendingPathComponent("p", isDirectory: true), zip = box.appendingPathComponent("p.zip")
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            var size = 0
            for name in files(dir) {
                let from = dir.appendingPathComponent(name), to = root.appendingPathComponent(name)
                size += (try? from.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size < 40_000_000 else { return .failure(MaixFailure(message: "The project is over 40 MB, too much to send at once. Leave the big files on the camera.")) }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: from, to: to)
            }
            for (name, data) in extra { try data.write(to: root.appendingPathComponent(name)) }
        } catch { return .failure(MaixFailure(message: "The project could not be packed: \(error.localizedDescription)")) }
        let r = await Program.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", root.path, zip.path], timeout: 60)
        guard r.status == 0, let data = try? Data(contentsOf: zip), !data.isEmpty else {
            return .failure(MaixFailure(message: "The project could not be packed (\(r.output.suffix(200)))."))
        }
        return .success(data)
    }

    static func appYAML(id: String, title: String, about: String, version: String, files: [String]) -> String {
        func safe(_ s: String, _ most: Int) -> String {
            let one = s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return "\"" + String(one.prefix(most)).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "id: \(id)\nname: \(safe(title, 40))\nversion: \(version)\nauthor: Nemeka\nicon: \(iconName)\ndesc: \(safe(about, 160))\nfiles:\n"
            + files.map { "  - \($0)\n" }.joined()
    }
    static let iconName = "nemeka-icon.png"

    static func next(_ version: String?) -> String {
        let p = (version ?? "").split(separator: ".").compactMap { Int($0) }
        return p.count == 3 ? "\(p[0]).\(p[1]).\(p[2] + 1)" : "1.0.0"
    }

    static func icon(_ title: String, side: Int = 128) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let s = CGFloat(side)
        let hue = CGFloat(title.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        let shape = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: s, height: s), xRadius: s * 0.24, yRadius: s * 0.24)
        NSGradient(starting: NSColor(hue: hue, saturation: 0.42, brightness: 0.62, alpha: 1),
                   ending: NSColor(hue: hue, saturation: 0.5, brightness: 0.4, alpha: 1))?.draw(in: shape, angle: -90)
        let letter = String(title.first { $0.isLetter || $0.isNumber } ?? "N").uppercased()
        let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: s * 0.52, weight: .semibold), .foregroundColor: NSColor.white])
        let box = text.boundingRect(with: NSSize(width: s, height: s), options: [.usesDeviceMetrics])
        text.draw(at: NSPoint(x: (s - box.width) / 2 - box.minX, y: (s - box.height) / 2 - box.minY))
        return rep.representation(using: .png, properties: [:])
    }
}
