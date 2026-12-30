import Foundation
import Network

/// A picture a tool shows.
public nonisolated struct Picture: Sendable {
    public var type: String
    public var data: Data
    public init(type: String = "image/jpeg", data: Data) { self.type = type; self.data = data }
}

/// What a tool answers.
public nonisolated struct ToolResult: Sendable {
    public var text: String
    public var failed = false
    public var pictures: [Picture] = []
    /// For the page of the plugin.
    public var data: JSONValue?
    /// What stays in the conversation, under the answer.
    public var card: Card?
    public init(text: String, failed: Bool = false, pictures: [Picture] = [], data: JSONValue? = nil, card: Card? = nil) {
        self.text = text; self.failed = failed; self.pictures = pictures; self.data = data; self.card = card
    }
    public static func ok(_ text: String, pictures: [Picture] = [], data: JSONValue? = nil) -> ToolResult { .init(text: text, pictures: pictures, data: data) }
    public static func failure(_ text: String) -> ToolResult { .init(text: text, failed: true) }
}

/// A CARD UNDER THE ANSWER: what was made, its first picture, and each try. The same `key` in the same answer adds to the card already there.
/// A click on it opens the page of the plugin.
public nonisolated struct Card: Sendable {
    public var key: String, title: String, detail: String, step: String, stepDetail: String, failed: Bool
    public init(key: String, title: String, detail: String = "", step: String = "", stepDetail: String = "", failed: Bool = false) {
        self.key = key; self.title = title; self.detail = detail; self.step = step; self.stepDetail = stepDetail; self.failed = failed
    }
    var json: JSONValue { ["key": .string(key), "title": .string(title), "detail": .string(detail), "step": .string(step), "stepDetail": .string(stepDetail), "failed": .bool(failed)] }
}

/// A DEVICE OF THE HOME this plugin is made for (its manifest says which). The app finds it: a plugin never searches the network.
public nonisolated struct Device: Sendable, Equatable {
    /// Its own name on the network: it does not change with its address.
    public var host: String
    /// The name the person sees.
    public var name: String
    /// In the order to try them.
    public var addresses: [String]
    public var online: Bool
    /// “USB”, “Wi-Fi”, or nothing when it is away.
    public var place: String
    /// It is in the conversation that asks.
    public var here: Bool

    public init(host: String, name: String, addresses: [String], online: Bool, place: String = "", here: Bool = false) {
        self.host = host; self.name = name; self.addresses = addresses; self.online = online; self.place = place; self.here = here
    }
    init?(_ j: JSONValue) {
        guard let host = j["host"]?.stringValue, !host.isEmpty else { return nil }
        self.init(host: host, name: j["name"]?.stringValue ?? host, addresses: j["addresses"]?.arrayValue?.compactMap(\.stringValue) ?? [host],
                  online: j["online"]?.boolValue ?? false, place: j["place"]?.stringValue ?? "", here: j["here"]?.boolValue ?? false)
    }
}

/// THE ONLY WAY OUT of the cage is the relay of the app: it lets through what the manifest asks for.
public nonisolated enum Relay {
    public static func through(_ p: NWParameters) -> NWParameters {
        guard let raw = ProcessInfo.processInfo.environment["HTTPS_PROXY"], let u = URL(string: raw), let host = u.host, let port = u.port.flatMap({ NWEndpoint.Port(rawValue: UInt16($0)) }) else { return p }
        let context = NWParameters.PrivacyContext(description: "nemeka relay")
        context.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(host), port: port))]
        p.setPrivacyContext(context)
        return p
    }
}

/// A tool of the plugin. `mark` says what it does: it looks, it changes something, it deletes.
public struct Tool {
    public nonisolated enum Mark: Sendable { case look, change, delete }
    var name: String, text: String, fields: [String: JSONValue], needs: [String], mark: Mark, page: Bool
    var run: @MainActor (JSONValue) async -> ToolResult

    /// `page`: only the page of the plugin calls it, the model never sees it.
    public init(_ name: String, _ text: String, fields: [String: JSONValue] = [:], needs: [String] = [], mark: Mark = .change, page: Bool = false,
                run: @escaping @MainActor (JSONValue) async -> ToolResult) {
        self.name = name; self.text = text; self.fields = fields; self.needs = needs; self.mark = mark; self.page = page; self.run = run
    }

    var described: JSONValue {
        var o: [String: JSONValue] = [
            "name": .string(name), "description": .string(text),
            "inputSchema": ["type": "object", "properties": .object(fields), "required": .array(needs.map(JSONValue.string))],
            "annotations": ["readOnlyHint": .bool(mark == .look), "destructiveHint": .bool(mark == .delete)],
        ]
        if page { o["_meta"] = ["ui": ["visibility": ["app"]]] }
        return .object(o)
    }
}

/// THE CALL IN PROGRESS: a tool says where it is, and the app keeps waiting for it.
public nonisolated struct Call: Sendable {
    @TaskLocal public static var current: Call?
    /// The folder of the conversation, when the plugin may see it.
    public var folder: String?
    /// The devices this plugin is made for. nil: the app did not say.
    public var devices: [Device]?
    var progress: JSONValue?

    /// “Building…”, shown while the tool works.
    @MainActor public static func say(_ text: String) {
        guard let token = current?.progress else { return }
        Plugin.shared.report(token, text)
    }
}

/// THE PROGRAM: it speaks MCP, one line of JSON per message.
public final class Plugin {
    public static let shared = Plugin()
    private var name = "", version = ""
    private var tools: [Tool] = []
    private var working: [String: Task<Void, Never>] = [:]
    private var asked: [String: CheckedContinuation<JSONValue?, Never>] = [:]
    private var steps = 0.0
    /// The app can ask the person for us.
    private var canAsk = false
    /// Before leaving: what must be stopped.
    public var atExit: @MainActor () -> Void = {}

    public func start(_ name: String, version: String, tools: [Tool]) -> Never {
        self.name = name; self.version = version; self.tools = tools
        signal(SIGPIPE, SIG_IGN)
        Thread.detachNewThread {
            while let line = readLine() {
                guard let m = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { Plugin.shared.heard(m) } }
            }
            // The app closed its side: nothing stays behind.
            DispatchQueue.main.async { MainActor.assumeIsolated { Plugin.shared.leave() } }
        }
        dispatchMain()
    }

    private func leave() {
        atExit()
        Program.stopAll()
        exit(0)
    }

    private func write(_ m: JSONValue) {
        var line = Data(m.text.utf8)
        line.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: line)
    }

    private func heard(_ m: JSONValue) {
        let params = m["params"] ?? [:]
        guard let method = m["method"]?.stringValue else {
            // An answer to one of our questions.
            if let id = m["id"]?.stringValue { asked.removeValue(forKey: id)?.resume(returning: m["error"].map { ["nemeka.why": .string($0["message"]?.stringValue ?? "It did not work.")] } ?? m["result"]) }
            return
        }
        guard let id = m["id"], id != .null else {
            if method == "notifications/cancelled", let which = params["requestId"] { working.removeValue(forKey: which.text)?.cancel() }
            return
        }
        func reply(_ result: JSONValue) { write(["jsonrpc": "2.0", "id": id, "result": result]) }
        switch method {
        case "initialize":
            canAsk = params["capabilities"]?["elicitation"] != nil
            reply(["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]], "serverInfo": ["name": .string(name), "version": .string(version)]])
        case "ping": reply([:])
        case "tools/list": reply(["tools": .array(tools.map(\.described))])
        case "tools/call":
            guard let tool = tools.first(where: { $0.name == params["name"]?.stringValue }) else {
                return write(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "There is no tool with this name."]])
            }
            let call = Call(folder: params["_meta"]?["dev.emmgr.nemeka/folder"]?.stringValue,
                            devices: params["_meta"]?["dev.emmgr.nemeka/devices"]?.arrayValue?.compactMap(Device.init), progress: params["_meta"]?["progressToken"])
            working[id.text] = Task {
                let r = await Call.$current.withValue(call) { await tool.run(params["arguments"] ?? [:]) }
                working[id.text] = nil
                var content: [JSONValue] = [["type": "text", "text": .string(r.text)]]
                content += r.pictures.map { ["type": "image", "mimeType": .string($0.type), "data": .string($0.data.base64EncodedString())] }
                var out: [String: JSONValue] = ["content": .array(content), "isError": .bool(r.failed)]
                if let d = r.data { out["structuredContent"] = d }
                if let c = r.card { out["_meta"] = ["dev.emmgr.nemeka/card": c.json] }
                reply(.object(out))
            }
        default: write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method."]])
        }
    }

    /// WHAT IS SAID IN A SOUND of the plugin's folder, written by the dictation the person chose. Needs the permission `speech`.
    public nonisolated struct Spoken: Sendable { public var text: String; public var lines: [(start: Double, end: Double, text: String)] }
    public nonisolated struct Refused: Error, LocalizedError, Sendable { public var message: String; public var errorDescription: String? { message } }
    public func written(_ path: String) async throws -> Spoken {
        let id = UUID().uuidString
        var meta: [String: JSONValue] = [:]
        meta["dev.emmgr.nemeka/for"] = Call.current?.progress
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<JSONValue?, Never>) in
                if Task.isCancelled { return c.resume(returning: nil) }
                asked[id] = c
                write(["jsonrpc": "2.0", "id": .string(id), "method": "dev.emmgr.nemeka/transcribe", "params": ["path": .string(path), "_meta": .object(meta)]])
            }
        } onCancel: { Task { @MainActor in Plugin.shared.asked.removeValue(forKey: id)?.resume(returning: nil) } }
        if let why = answer?["nemeka.why"]?.stringValue { throw Refused(message: why) }
        guard let answer, let text = answer["text"]?.stringValue else { throw Refused(message: "It was stopped.") }
        return Spoken(text: text, lines: (answer["segments"]?.arrayValue ?? []).compactMap { s in
            guard case .number(let a)? = s["start"], case .number(let b)? = s["end"], let t = s["text"]?.stringValue else { return nil }
            return (a, b, t)
        })
    }

    fileprivate func report(_ token: JSONValue, _ text: String) {
        steps += 1
        write(["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progressToken": token, "progress": .number(steps), "message": .string(String(text.prefix(200)))]])
    }

    /// ASKS THE PERSON, through the app: never a window of our own. False when they say no, or when the app cannot ask.
    /// `always`: asked even when they chose to be asked nothing (a download).
    public func confirm(_ title: String, why: String? = nil, facts: [String] = [], details: String? = nil, verb: String, always: Bool = false) async -> Bool {
        guard canAsk else { return false }
        let id = UUID().uuidString
        let message = ([title, why] + facts).compactMap { $0 }.joined(separator: "\n")
        // Which call it is asked for: two conversations may be working at once.
        var meta: [String: JSONValue] = ["dev.emmgr.nemeka/confirm": ["title": .string(title), "why": JSONValue(why), "facts": .array(facts.map(JSONValue.string)),
                                                                      "details": JSONValue(details), "verb": .string(verb), "always": .bool(always)]]
        meta["dev.emmgr.nemeka/for"] = Call.current?.progress
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<JSONValue?, Never>) in
                if Task.isCancelled { return c.resume(returning: nil) }
                asked[id] = c
                write(["jsonrpc": "2.0", "id": .string(id), "method": "elicitation/create",
                       "params": ["message": .string(message), "requestedSchema": ["type": "object", "properties": [:]], "_meta": .object(meta)]])
            }
        } onCancel: { Task { @MainActor in Plugin.shared.asked.removeValue(forKey: id)?.resume(returning: nil) } }
        return answer?["action"]?.stringValue == "accept"
    }
}

/// Its log: the error output, which Nemeka keeps.
public nonisolated enum Log {
    public static func info(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
