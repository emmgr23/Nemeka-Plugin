import Foundation

public nonisolated struct Run: Sendable {
    public var status: Int32
    public var output: String
    public init(status: Int32, output: String) { self.status = status; self.output = output }
}

/// A PROGRAM STARTED OFF THE MAIN THREAD, its output read as it comes: the last line says where it is.
public nonisolated enum Program {
    private static let running = Running()

    /// It stops with the call that started it: a build nobody waits for any more does not go on.
    public static func run(_ tool: String, _ args: [String], timeout: Double, environment: [String: String] = [:], folder: String? = nil,
                           onLine: @escaping @Sendable (String) -> Void = { _ in }) async -> Run {
        let p = Process()
        return await withTaskCancellationHandler { await start(p, tool, args, timeout, environment, folder, onLine) } onCancel: { running.stop(p) }
    }

    private static func start(_ p: Process, _ tool: String, _ args: [String], _ timeout: Double, _ environment: [String: String], _ folder: String?, _ onLine: @escaping @Sendable (String) -> Void) async -> Run {
        await withCheckedContinuation { (cont: CheckedContinuation<Run, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
                if let folder { p.currentDirectoryURL = URL(fileURLWithPath: folder) }
                let pipe = Pipe()
                p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
                let heard = Heard()
                let done = DispatchSemaphore(value: 0)
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let data = h.availableData
                    guard !data.isEmpty else { h.readabilityHandler = nil; done.signal(); return }
                    let text = String(decoding: data, as: UTF8.self)
                    heard.append(text)
                    if let last = text.components(separatedBy: CharacterSet(charactersIn: "\r\n")).map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { !$0.isEmpty }) {
                        onLine(String(last.prefix(160)))
                    }
                }
                do { if try !running.launch(p) { pipe.fileHandleForReading.readabilityHandler = nil; return cont.resume(returning: Run(status: -2, output: "(stopped)")) } } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    return cont.resume(returning: Run(status: -1, output: error.localizedDescription))
                }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                p.waitUntilExit()
                killer.cancel()
                running.remove(p)
                // A child it left behind may hold the pipe open: the end is not waited for without limit.
                _ = done.wait(timeout: .now() + 1)
                pipe.fileHandleForReading.readabilityHandler = nil
                let cut = p.terminationReason == .uncaughtSignal
                cont.resume(returning: Run(status: cut ? -2 : p.terminationStatus, output: heard.text + (cut ? "\n(stopped after \(Int(timeout)) s)" : "")))
            }
        }
    }

    static func stopAll() { running.stop() }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Process] = [], refused: [ObjectIdentifier] = []
        /// False: it was stopped before it started.
        func launch(_ p: Process) throws -> Bool {
            try lock.withLock {
                if let i = refused.firstIndex(of: ObjectIdentifier(p)) { refused.remove(at: i); return false }
                try p.run()
                all.append(p)
                return true
            }
        }
        func stop(_ p: Process) { lock.withLock { if all.contains(where: { $0 === p }) { if p.isRunning { p.terminate() } } else if p.processIdentifier == 0 { refused.append(ObjectIdentifier(p)) } } }
        func remove(_ p: Process) { lock.withLock { all.removeAll { $0 === p } } }
        func stop() { lock.withLock { all }.forEach { if $0.isRunning { $0.terminate() } } }
    }

    /// Only the end counts: an installation prints thousands of progress bars.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var kept = ""
        func append(_ s: String) { lock.withLock { kept += s; if kept.utf8.count > 600_000 { kept = String(kept.suffix(200_000)) } } }
        var text: String { lock.withLock { kept } }
    }
}

/// THE FOLDERS OF THE PLUGIN: its projects, and its big tools.
public nonisolated enum Folder {
    private static func from(_ key: String) -> URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment[key] ?? NSTemporaryDirectory() + key, isDirectory: true) }
    public static let data = from("NEMEKA_DATA")
    public static let tools = from("NEMEKA_TOOLS")
}

/// WHAT IT KEEPS, as JSON. Written aside then put in place; a file that cannot be read is set aside, never replaced by an empty one.
public nonisolated enum Store {
    public static func load<T: Decodable>(_ type: T.Type, from file: URL) -> T? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: file)) } catch {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: aside)
            Log.info("\(file.lastPathComponent) could not be read and was kept as \(aside.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    public static func save(_ value: some Encodable, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            return true
        } catch { Log.info("\(file.lastPathComponent) could not be saved: \(error.localizedDescription)"); return false }
    }
}
