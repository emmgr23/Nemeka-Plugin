import Foundation
import NemekaKit
import Darwin

/// THE SERIAL MONITOR. The port is read off the main thread: a talkative board writes 90 KB a second.
final class SerialMonitor {
    let key: String
    private(set) var path: String
    var name: String
    private(set) var baud: Int
    private(set) var family: McuFamily
    private(set) var isOpen = false
    private(set) var problem: String?
    private(set) var lines: [SerialLine] = []
    private(set) var partial = ""
    var nemekaCanRead = true
    private(set) var wantsOpen = false
    var decoder: McuDecodeTarget?

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let inbox = Inbox()
    private let digester = SerialDigester()
    private(set) var rawBytes = Data()
    func clearRaw() { rawBytes.removeAll(keepingCapacity: true) }
    private var nextID = 0
    var nextLine: Int { nextID }
    private(set) var notices: [String] = []

    func takeNotices() -> String {
        guard !notices.isEmpty else { return "" }
        let text = "NOTICED BY NEMEKA ON THIS SERIAL PORT (measured by code, not a guess):\n" + notices.map { "- " + $0 }.joined(separator: "\n") + "\n"
        notices.removeAll()
        return text
    }
    private var flushScheduled = false
    private var readUpTo = 0
    private(set) var lastOutputAt = Date.distantPast

    static let keptLines = 3000

    init(key: String, path: String, name: String, baud: Int, family: McuFamily) {
        self.key = key; self.path = path; self.name = name; self.baud = baud; self.family = family
    }

    @discardableResult
    func start() -> Bool {
        wantsOpen = true
        guard fd < 0 else { return true }
        let f = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard f >= 0 else {
            problem = errno == EBUSY ? "The port is used by another program (Arduino IDE, screen…)." : "The port could not be opened (\(String(cString: strerror(errno))))."
            return false
        }
        _ = ioctl(f, Serial.tiocexcl)
        guard Serial.configure(f, baud: baud) else {
            Darwin.close(f)
            problem = "The port refused \(baud) bauds."
            return false
        }
        if family == .esp32 { Serial.modem(f, set: false, Serial.dtr | Serial.rts) } else { Serial.modem(f, set: true, Serial.dtr | Serial.rts) }
        fd = f
        problem = nil
        isOpen = true
        let src = Serial.readSource(f, inbox: inbox,
                                    onData: { [weak self] in let me = self; Task { @MainActor in me?.scheduleFlush() } },
                                    onLost: { [weak self] in let me = self; Task { @MainActor in me?.lost() } })
        source = src
        return true
    }

    func follow(_ newPath: String) {
        guard newPath != path else { return }
        let was = wantsOpen
        stop()
        path = newPath
        if was { start() }
    }

    func close() {
        wantsOpen = false
        stop()
    }

    func stop() {
        guard fd >= 0 else { return }
        source?.cancel()
        source = nil
        fd = -1
        isOpen = false
    }

    func stopAndWait() async {
        guard fd >= 0 else { return }
        stop()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in Serial.queue.async { c.resume() } }
        try? await Task.sleep(for: .milliseconds(150))
    }

    private func lost() {
        guard fd >= 0 else { return }
        stop()
        problem = "The board went away (unplugged or restarting)."
    }

    func setBaud(_ value: Int) {
        guard value != baud, value > 0 else { return }
        baud = value
        if fd >= 0 { stop(); start() }
    }

    func setFamily(_ f: McuFamily) { family = f }

    func send(_ text: String) {
        guard fd >= 0 else { return }
        let data = Array((text + "\n").utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        appendLine("› " + text, byNemeka: false)
    }

    func reset() async {
        guard fd >= 0 else { return }
        mark("reset")
        switch family {
        case .avr:
            Serial.modem(fd, set: false, Serial.dtr)
            try? await Task.sleep(for: .milliseconds(60))
            Serial.modem(fd, set: true, Serial.dtr)
        default:
            Serial.modem(fd, set: false, Serial.dtr)
            Serial.modem(fd, set: true, Serial.rts)
            try? await Task.sleep(for: .milliseconds(120))
            guard fd >= 0 else { return }
            Serial.modem(fd, set: false, Serial.rts)
        }
    }

    func mark(_ what: String, byNemeka: Bool = false) {
        let time = Clock.now()
        appendLine("● \(what) · \(time)", byNemeka: byNemeka)
    }

    var transcript: String {
        (lines.map(\.text) + (partial.isEmpty ? [] : [partial])).joined(separator: "\n")
    }

    func clear() {
        lines.removeAll()
        readUpTo = nextID
    }

    func readNew() -> String {
        let new = lines.filter { $0.id >= readUpTo }
        readUpTo = nextID
        var text = new.map(\.text).joined(separator: "\n")
        if !partial.isEmpty { text += (text.isEmpty ? "" : "\n") + partial }
        return text
    }

    func tail(_ n: Int) -> String {
        readUpTo = nextID
        return (lines.suffix(n).map(\.text) + (partial.isEmpty ? [] : [partial])).joined(separator: "\n")
    }

    nonisolated static func bootloaderDone(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("entry 0x")
    }

    func listen(seconds: Double) async -> String {
        let start = nextID
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            let quietFor = Self.bootloaderDone(lines.last?.text ?? "") ? 6.0 : 1.5
            if nextID > start + 2, Date().timeIntervalSince(lastOutputAt) > quietFor { break }
            if !isOpen { break }
        }
        readUpTo = nextID
        return (lines.filter { $0.id >= start }.map(\.text) + (partial.isEmpty ? [] : [partial])).joined(separator: "\n")
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            flushScheduled = false
            flush()
        }
    }

    private func flush() {
        let arrived = inbox.take()
        guard !arrived.isEmpty else { return }
        rawBytes.append(arrived)
        if rawBytes.count > 8_192 { rawBytes = rawBytes.suffix(8_192) }
        let digester = self.digester
        digester.queue.async { [weak self] in
            let d = digester.digest(arrived)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(d) } }
        }
    }

    private func apply(_ d: SerialDigester.Digest) {
        var added: [SerialLine] = []
        added.reserveCapacity(d.items.count + 1)
        if d.skipped > 0 {
            added.append(SerialLine(id: nextID, text: "● \(d.skipped) lines skipped: the board writes faster than they can be shown", byNemeka: true))
            nextID += 1
        }
        var crashes: [[String]] = []
        for item in d.items {
            switch item {
            case .line(let text, let addresses):
                added.append(SerialLine(id: nextID, text: text, byNemeka: false))
                nextID += 1
                if !addresses.isEmpty { crashes.append(addresses) }
            case .notice(let notice):
                notices.append(notice)
                Log.info("Serial watch on \(name): \(notice)")
                added.append(SerialLine(id: nextID, text: "● Nemeka noticed: \(notice)", byNemeka: true))
                nextID += 1
            }
        }
        if notices.count > 5 { notices.removeFirst(notices.count - 5) }
        if d.items.contains(where: { if case .line = $0 { true } else { false } }) { lastBoardLineAt = Date() }
        var all = lines
        all.append(contentsOf: added)
        if all.count > Self.keptLines { all.removeFirst(all.count - Self.keptLines) }
        lines = all
        if partial != d.partial { partial = d.partial }
        lastOutputAt = Date()
        if let dec = decoder { for a in crashes { decode(a, with: dec) } }
    }

    private func decode(_ addresses: [String], with d: McuDecodeTarget) {
        guard let tool = McuToolchain.addr2line(riscv: d.riscv) else { return }
        Task {
            let r = await Program.run(tool.path, ["-pfiaC", "-e", d.elf.path] + addresses, timeout: 10)
            let lines = McuDecoder.format(r.output)
            for l in lines { appendLine(l, byNemeka: false) }
            if lines.isEmpty { appendLine("↳ (this crash is not in the program Nemeka flashed last)", byNemeka: false) }
        }
    }

    private(set) var lastBoardLineAt: Date?

    func lastWords(now: Date = Date()) -> String? {
        let own = lines.filter { !$0.byNemeka }.suffix(8)
        guard !own.isEmpty, let at = lastBoardLineAt else { return nil }
        let ago = Int(now.timeIntervalSince(at))
        return "Its last lines, \(ago < 120 ? "\(ago) s" : "\(ago / 60) min") ago (already read before, shown so you know its state):\n"
            + own.map(\.text).joined(separator: "\n")
    }

    private func appendLine(_ text: String, byNemeka: Bool) {
        if !byNemeka { lastBoardLineAt = Date() }
        lines.append(SerialLine(id: nextID, text: String(text.prefix(2_000)), byNemeka: byNemeka))
        nextID += 1
        if lines.count > Self.keptLines { lines.removeFirst(lines.count - Self.keptLines) }
    }

    nonisolated final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ d: Data) {
            lock.lock()
            data.append(d)
            if data.count > 1_048_576 { data = data.suffix(524_288) }
            lock.unlock()
        }
        func take() -> Data { lock.lock(); defer { data = Data(); lock.unlock() }; return data }
    }
}

nonisolated enum Serial {
    static let queue = DispatchQueue(label: "nemeka.serial", qos: .userInitiated)
    static let tiocexcl: UInt = 0x2000_740D
    static let tiocmbis: UInt = 0x8004_746C
    static let tiocmbic: UInt = 0x8004_746B
    static let iossiospeed: UInt = 0x8008_5402
    static let dtr: Int32 = 0x002
    static let rts: Int32 = 0x004
    static let crtscts: tcflag_t = 0x0003_0000

    static func readSource(_ f: Int32, inbox: SerialMonitor.Inbox,
                           onData: @escaping @Sendable () -> Void,
                           onLost: @escaping @Sendable () -> Void) -> DispatchSourceRead {
        let src = DispatchSource.makeReadSource(fileDescriptor: f, queue: queue)
        src.setEventHandler { [weak src] in
            var buffer = [UInt8](repeating: 0, count: 16_384)
            let n = read(f, &buffer, buffer.count)
            if n > 0 {
                inbox.add(Data(buffer[0..<n]))
                onData()
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                src?.cancel()
                onLost()
            }
        }
        src.setCancelHandler { close(f) }
        src.resume()
        return src
    }

    static func configure(_ fd: Int32, baud: Int) -> Bool {
        var t = termios()
        guard tcgetattr(fd, &t) == 0 else { return false }
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~crtscts
        cfsetspeed(&t, speed_t(baud))
        if tcsetattr(fd, TCSANOW, &t) == 0 { return true }
        cfsetspeed(&t, speed_t(9_600))
        guard tcsetattr(fd, TCSANOW, &t) == 0 else { return false }
        var speed = speed_t(baud)
        return ioctl(fd, iossiospeed, &speed) == 0
    }

    static func modem(_ fd: Int32, set: Bool, _ bits: Int32) {
        var b = bits
        _ = ioctl(fd, set ? tiocmbis : tiocmbic, &b)
    }
}

final class SerialSessions {
    static let shared = SerialSessions()
    private(set) var monitors: [String: SerialMonitor] = [:]

    func monitor(key: String, path: String, name: String, baud: Int, family: McuFamily) -> SerialMonitor {
        if let m = monitors[key] {
            m.follow(path)
            return m
        }
        let m = SerialMonitor(key: key, path: path, name: name, baud: baud, family: family)
        monitors[key] = m
        return m
    }

    func existing(_ key: String) -> SerialMonitor? { monitors[key] }

    func stopAll() { monitors.values.forEach { $0.stop() } }
}

nonisolated struct McuDecodeTarget: Equatable, Sendable {
    var elf: URL
    var riscv: Bool
}

nonisolated final class SerialDigester: @unchecked Sendable {
    enum Item: Sendable {
        case line(String, addresses: [String])
        case notice(String)
    }
    struct Digest: Sendable {
        var items: [Item] = []
        var partial = ""
        var skipped = 0
    }

    static let maxLines = 600

    let queue = DispatchQueue(label: "nemeka.serial-digest", qos: .userInitiated)
    private var rest = Data()
    private var partial = ""
    private var watch = SerialWatch()

    func digest(_ arrived: Data, now: Date = Date()) -> Digest {
        var data = rest + arrived
        if data.count > 262_144 { data = data.suffix(262_144) }
        let decoded = TerminalText.decode(data)
        rest = decoded.rest
        var finished: [String] = []
        var p = partial
        TerminalText.apply(decoded.text, lines: &finished, partial: &p)
        partial = String(p.suffix(4_000))
        var out = Digest(partial: partial)
        let shownFrom = max(0, finished.count - Self.maxLines)
        out.skipped = shownFrom
        for (i, raw) in finished.enumerated() {
            let text = String(raw.prefix(2_000))
            let ours = text.hasPrefix("● ") || text.hasPrefix("› ") || text.hasPrefix("↳ ") || text.hasPrefix("  ↳ ")
            let notice = ours ? nil : watch.feed(text, at: now)
            if i >= shownFrom {
                out.items.append(.line(text, addresses: text.contains("0x") ? McuDecoder.addresses(in: text) : []))
            }
            if let notice { out.items.append(.notice(notice)) }
        }
        return out
    }
}

nonisolated struct SerialLine: Identifiable, Equatable, Sendable {
    let id: Int
    var text: String
    var byNemeka = false
}

nonisolated enum Clock {
    static func now() -> String { Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()) }
}
