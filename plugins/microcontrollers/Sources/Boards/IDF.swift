import Foundation
import NemekaKit

/// ESP-IDF, ESPRESSIF'S OWN FRAMEWORK. Some makers only give examples made with it (a CMakeLists.txt, a main folder).
/// Everything comes from Espressif into the plugin's folder: no Homebrew, no password, nothing left behind.
final class McuIDF {
    static let shared = McuIDF()

    nonisolated static let root = Folder.tools.appendingPathComponent("IDF", isDirectory: true)
    nonisolated static let list = "https://dl.espressif.com/dl/esp-idf/idf_versions.txt"
    nonisolated static let mirror = "https://dl.espressif.com/github_assets/espressif/esp-idf/releases/download"
    /// Its own Python: the Mac has none that is recent enough.
    #if arch(arm64)
    nonisolated static let python = ("https://github.com/astral-sh/python-build-standalone/releases/download/20251014/cpython-3.12.12%2B20251014-aarch64-apple-darwin-install_only.tar.gz")
    #else
    nonisolated static let python = ("https://github.com/astral-sh/python-build-standalone/releases/download/20251014/cpython-3.12.12%2B20251014-x86_64-apple-darwin-install_only.tar.gz")
    #endif
    nonisolated static let size = "about 4 GB"

    /// The version that is ready: its name is written last, once everything is there.
    nonisolated static var ready: String? {
        guard let v = try? String(contentsOf: root.appendingPathComponent("ready"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("esp-idf-\(v)/tools/idf.py").path) else { return nil }
        return v
    }

    nonisolated private static var pythonURL: URL { root.appendingPathComponent("python/bin/python3") }
    nonisolated private static func environment(_ version: String) -> [String: String] {
        ["IDF_PATH": root.appendingPathComponent("esp-idf-\(version)").path, "IDF_TOOLS_PATH": root.appendingPathComponent("tools").path,
         "IDF_GITHUB_ASSETS": "dl.espressif.com/github_assets", "PATH": pythonURL.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"]
    }

    /// The newest stable one of “v6.1.1, v5.5.7, release/v6.2, master”.
    nonisolated static func stable(_ text: String) -> String? {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.range(of: #"^v\d+\.\d+(\.\d+)?$"#, options: .regularExpression) != nil }
            .max { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    func install() async -> Run {
        await McuToolchain.shared.working("Installing ESP-IDF") {
            let fm = FileManager.default, follow = McuToolchain.shared.follow()
            try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
            let listed = Self.root.appendingPathComponent("versions.txt")
            let l = await McuToolchain.download(Self.list, to: listed, timeout: 60)
            guard l.status == 0, let version = (try? String(contentsOf: listed, encoding: .utf8)).flatMap(Self.stable) else { return Run(status: -1, output: "Espressif's list of versions could not be read. " + l.output) }
            if !fm.isExecutableFile(atPath: Self.pythonURL.path) {
                let file = Self.root.appendingPathComponent("python.tar.gz")
                defer { try? fm.removeItem(at: file) }
                let got = await McuToolchain.download(Self.python, to: file, onLine: follow)
                guard got.status == 0 else { return got }
                let r = await Program.run("/usr/bin/tar", ["-xzf", file.path, "-C", Self.root.path], timeout: 300)
                guard r.status == 0 else { return r }
            }
            let source = Self.root.appendingPathComponent("esp-idf-\(version)")
            if !fm.fileExists(atPath: source.appendingPathComponent("tools/idf.py").path) {
                let file = Self.root.appendingPathComponent("esp-idf.zip")
                defer { try? fm.removeItem(at: file) }
                let got = await McuToolchain.download("\(Self.mirror)/\(version)/esp-idf-\(version).zip", to: file, timeout: 3_600, onLine: follow)
                guard got.status == 0 else { return got }
                McuToolchain.shared.say("Opening ESP-IDF \(version)…")
                let r = await Program.run("/usr/bin/ditto", ["-xk", file.path, Self.root.path], timeout: 1_800)
                guard r.status == 0 else { return r }
            }
            let env = Self.environment(version), script = source.appendingPathComponent("tools/idf_tools.py").path
            for step in [["install", "--targets=all"], ["install", "cmake", "ninja"], ["install-python-env"]] {
                let r = await Program.run(Self.pythonURL.path, [script, "--non-interactive"] + step, timeout: 3_600, environment: env, onLine: follow)
                guard r.status == 0 else { return r }
            }
            do { try Data(version.utf8).write(to: Self.root.appendingPathComponent("ready"), options: .atomic) } catch { return Run(status: -1, output: error.localizedDescription) }
            return Run(status: 0, output: version)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: Self.root) }

    /// `idf.py`, in the environment ESP-IDF asks for.
    func idf(_ arguments: [String], timeout: Double = 1_800) async -> Run {
        guard let version = Self.ready else { return Run(status: -1, output: "ESP-IDF is not installed.") }
        var env = Self.environment(version)
        let tools = env["IDF_PATH"]! + "/tools/"
        let e = await Program.run(Self.pythonURL.path, [tools + "idf_tools.py", "--non-interactive", "export", "--format", "key-value"], timeout: 120, environment: env)
        env = Self.exported(e.output, over: env)
        let python = env["IDF_PYTHON_ENV_PATH"].map { $0 + "/bin/python" } ?? Self.pythonURL.path
        return await Program.run(python, [tools + "idf.py"] + arguments, timeout: timeout, environment: env, onLine: McuToolchain.shared.follow())
    }

    /// “PATH=/a:/b:$PATH” and the others.
    nonisolated static func exported(_ text: String, over env: [String: String]) -> [String: String] {
        var out = env
        for line in text.components(separatedBy: .newlines) {
            guard let eq = line.firstIndex(of: "="), line.range(of: #"^[A-Z][A-Z0-9_]*="#, options: .regularExpression) != nil else { continue }
            let key = String(line[..<eq])
            out[key] = String(line[line.index(after: eq)...]).replacingOccurrences(of: "$PATH", with: env["PATH"] ?? "").replacingOccurrences(of: "%PATH%", with: env["PATH"] ?? "")
        }
        return out
    }

    /// A folder whose CMakeLists.txt includes the project.cmake of ESP-IDF.
    nonisolated static func isProject(_ folder: URL) -> Bool {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("CMakeLists.txt"), encoding: .utf8) else { return false }
        return text.contains("project.cmake") && text.contains("project(")
    }

    /// What it just built, to decode a crash.
    nonisolated static func elf(in project: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: project.appendingPathComponent("build"), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files.filter { $0.pathExtension == "elf" }.max { date($0) < date($1) }
    }
}
