import Foundation
import NemekaKit

/// ONE CAMERA: connected, a program running, its lines, its pictures. One gesture at a time.
///
/// Measured on a MaixCAM 2: it hangs up on whoever comes back too early, its menu takes the screen a moment after a program ends,
/// and the first program may find the screen still taken. Each wait below comes from there.
final class MaixCamera {
    enum Phase: Equatable {
        case idle
        case connecting
        case asking
        case ready
        case running
        case installing(Int)
    }
    struct Line: Identifiable, Equatable { let id: Int; let text: String }
    struct Ending: Equatable {
        var code: Int32
        var stopped = false
        var seconds: Double
    }

    let host: String
    private(set) var phase: Phase = .idle
    private(set) var program = ""
    private(set) var ending: Ending?
    private(set) var lines: [Line] = []
    private(set) var perSecond = 0.0
    private(set) var problem: String?

    private var link: MaixLink?
    private var reading: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var startedAt = Date()
    private var stopping = false
    private var hungUpAt = Date.distantPast
    private var enteredAt = Date.distantPast
    private var launched: MaixFrame?
    private var waiting = false

    private var output = MaixOutput()
    private var fresh: [String] = []
    private var flushing: Task<Void, Never>?
    private var lastLine = 0
    private var readUpTo = 0
    private var aside: [String]?

    private var watching = 0
    private var firstPicture = 0
    private var lastJPEG: Data?

    private struct Question { let id: Int; let answer: CheckedContinuation<MaixFrame?, Never> }
    private var questions: [MaixFrame.Command: Question] = [:]
    private var asked = 0

    /// The tests play the camera: no wait for the menu of a real one, and more patience on a busy Mac.
    static var trial = false

    init(host: String) { self.host = host }

    var name: String { MaixCameras.shared.device(host)?.name ?? "The camera" }

    static let keptLines = 400

    private func connect() async -> MaixFailure? {
        closing?.cancel()
        guard link == nil else { return nil }
        guard phase == .idle else { return MaixFailure(message: "Nemeka is already connecting to \(name).") }
        phase = .connecting
        problem = nil
        let gone = Date().timeIntervalSince(hungUpAt)
        if gone < 9 { try? await Task.sleep(for: .seconds(9 - gone)) }
        switch await MaixLink.open(MaixCameras.shared.device(host)?.addresses ?? [host]) {
        case .failure(let why):
            phase = .idle
            return failed("\(name) \(why.message)")
        case .success(let l):
            link = l
            reading = Task { [weak self] in
                for await f in l.said { self?.heard(f) }
                self?.dropped(l)
            }
            guard let a = await ask(MaixFrame(.auth, Data("maixvision".utf8)), for: .authAnswer, within: 10), a.accepted else {
                hangUp()
                return failed("\(name) did not let Nemeka in. If MaixVision is open and connected to it, disconnect it there first.")
            }
            enteredAt = Date()
            l.send(MaixFrame(.pictures, Data([watching > 0 ? 1 : 0])))
            if let i = await ask(MaixFrame(.askInfo), for: .info, within: 3), let info = MaixInfo.read(i.payload) { MaixCameras.shared.note(info, for: host) }
            guard link === l else { return failed("\(name) hung up.") }
            phase = .ready
            Log.info("MaixCAM: \(name) connected, MaixPy \(MaixCameras.shared.card(host).info?.maixpy ?? "unknown").")
            return nil
        }
    }

    private func failed(_ why: String) -> MaixFailure {
        problem = why
        Log.info("MaixCAM: \(why)")
        return MaixFailure(message: why)
    }

    func hangUp() {
        closing?.cancel()
        reading?.cancel()
        link?.close()
        link = nil
        for q in questions.values { q.answer.resume(returning: nil) }
        questions = [:]
        aside = nil
        waiting = false
        perSecond = 0
        hungUpAt = Date()
        phase = .idle
    }

    func leave() { if phase == .ready { hangUp() } }

    private func dropped(_ l: MaixLink) {
        guard link === l else { return }
        let running = phase == .running
        if running { finish(Ending(code: -1, seconds: Date().timeIntervalSince(startedAt))) }
        hangUp()
        if running { problem = "\(name) hung up: unplugged, switched off, or off the network. The program stopped with it." }
        Log.info("MaixCAM: \(name) hung up\(running ? " while \(program) was running" : "").")
    }

    private func rest() {
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.stayVisible()
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled, let self, phase == .ready else { return }
            hangUp()
        }
    }

    private func stayVisible() {
        guard phase == .ready, !waiting, let link else { return }
        waiting = true
        link.send(MaixFrame(.run, Data(Self.waitingScreen.utf8)))
    }
    static let waitingScreen = """
        from maix import image, display, app, time
        image.load_font("sans", "/maixapp/share/font/sans.ttf", size=34)
        image.set_default_font("sans")
        disp = display.Display()
        img = image.Image(disp.width(), disp.height())
        img.clear()
        def line(text, y, scale, color):
            img.draw_string((disp.width() - image.string_size(text, scale=scale).width()) // 2, y, text, color=color, scale=scale)
        line("Nemeka", disp.height() // 2 - 60, 1.4, image.COLOR_WHITE)
        line("Ready for the next program", disp.height() // 2 + 6, 0.7, image.COLOR_GRAY)
        line("The camera's menu comes back by itself", disp.height() // 2 + 42, 0.6, image.COLOR_GRAY)
        disp.show(img)
        while not app.need_exit():
            time.sleep_ms(100)
        """

    private func wake() async {
        closing?.cancel()
        guard waiting else { return }
        _ = await ask(MaixFrame(.stop), for: .stopAnswer, within: 5)
        for _ in 0..<20 where waiting { try? await Task.sleep(for: .milliseconds(50)) }
        waiting = false
    }

    private func ask(_ frame: MaixFrame?, for answer: MaixFrame.Command, within seconds: Double) async -> MaixFrame? {
        guard let link else { return nil }
        asked += 1
        let id = asked
        return await withCheckedContinuation { c in
            questions[answer]?.answer.resume(returning: nil)
            questions[answer] = Question(id: id, answer: c)
            if let frame { link.send(frame) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, questions[answer]?.id == id else { return }
                questions.removeValue(forKey: answer)?.answer.resume(returning: nil)
            }
        }
    }

    private func answered(_ command: MaixFrame.Command, _ f: MaixFrame) { questions.removeValue(forKey: command)?.answer.resume(returning: f) }

    private func heard(_ f: MaixFrame) {
        switch f.command {
        case .output where waiting: break
        case .finished where waiting: waiting = false
        case .output:
            write(output.take(f.payload))
        case .finished:
            write(output.end())
            if aside == nil {
                let p = f.payload
                let code = p.count >= 4 ? Int32(bitPattern: (0..<4).reduce(UInt32(0)) { $0 | UInt32(p[p.startIndex + $1]) << (8 * UInt32($1)) }) : 0
                if code != 0, !stopping, screenWasTaken { relaunch(); return }
                finish(Ending(code: code, stopped: stopping, seconds: Date().timeIntervalSince(startedAt)))
            }
            phase = .ready
            rest()
            answered(.finished, f)
        case .installProgress:
            let done = Int(f.payload.first ?? 0), failed = f.payload.dropFirst().first != 0
            if case .installing = phase { phase = .installing(done) }
            if failed || done >= 100 { answered(.installProgress, f) }
        case .runAnswer where questions[.runAnswer] == nil && !f.accepted && phase == .running:
            write([f.reason])
            finish(Ending(code: 1, seconds: Date().timeIntervalSince(startedAt)))
            phase = .ready
            rest()
        case .some(let c):
            answered(c, f)
        case nil: break
        }
    }

    private var screenWasTaken: Bool {
        launched != nil && Date().timeIntervalSince(startedAt) < (Self.trial ? 300 : 10) && (fresh + lines.map(\.text)).contains { $0.contains("VO init failed") }
    }

    private func relaunch() {
        guard let frame = launched else { return }
        launched = nil
        Log.info("MaixCAM: the screen of \(name) was still taken, \(program) starts again.")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, phase == .running, !stopping else { return }
            flush()
            lines = []; output = MaixOutput(); startedAt = Date()
            link?.send(frame)
        }
    }

    private func finish(_ how: Ending) {
        flush()
        ending = how
        lastJPEG = link?.pictures.latest(after: firstPicture)?.jpeg ?? lastJPEG
        perSecond = 0
        Log.info("MaixCAM: \(program) ended on \(name) after \(Int(how.seconds)) s (\(how.stopped ? "stopped" : "code \(how.code)")).")
    }

    private func write(_ new: [String]) {
        guard !new.isEmpty else { return }
        if aside != nil { aside! += new; return }
        fresh += new
        guard flushing == nil else { return }
        flushing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            self?.flush()
        }
    }

    private func flush() {
        flushing?.cancel()
        flushing = nil
        guard !fresh.isEmpty else { return }
        var all = lines + fresh.suffix(Self.keptLines).map { lastLine += 1; return Line(id: lastLine, text: String($0.prefix(600))) }
        fresh = []
        if all.count > Self.keptLines { all.removeFirst(all.count - Self.keptLines) }
        lines = all
    }

    func run(_ name: String, code: String, archive: Data? = nil) async -> MaixFailure? {
        if let no = await connect() { return no }
        if phase == .running { await stop() }
        await learn()
        await wake()
        let since = Date().timeIntervalSince(enteredAt)
        if since < 1.5, !Self.trial { try? await Task.sleep(for: .seconds(1.5 - since)) }
        guard phase == .ready, let link else { return MaixFailure(message: "\(self.name) is busy. Try again in a moment.") }
        flush()
        program = name; lines = []; ending = nil; problem = nil; lastJPEG = nil; output = MaixOutput(); stopping = false
        readUpTo = lastLine
        firstPicture = link.pictures.number
        startedAt = Date()
        phase = .running
        let frame = MaixFrame(archive == nil ? .run : .runProject, archive ?? Data(code.utf8))
        launched = frame
        guard let a = await ask(frame, for: .runAnswer, within: 20) else {
            hangUp()
            return failed("\(self.name) did not take the program.")
        }
        guard a.accepted else {
            phase = .ready
            rest()
            return failed("\(self.name) refused the program: \(a.reason.isEmpty ? "no reason given" : a.reason).")
        }
        Log.info("MaixCAM: \(name) is running on \(self.name)\(archive.map { " (\($0.count / 1024) KB)" } ?? "").")
        return nil
    }

    func stop() async {
        guard phase == .running else { return }
        stopping = true
        launched = nil
        _ = await ask(MaixFrame(.stop), for: .stopAnswer, within: 5)
        for _ in 0..<20 where phase == .running { try? await Task.sleep(for: .milliseconds(100)) }
        guard phase == .running else { return }
        finish(Ending(code: 0, stopped: true, seconds: Date().timeIntervalSince(startedAt)))
        hangUp()
    }

    func listen(_ seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while phase == .running, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    func unread() -> [String] {
        flush()
        defer { readUpTo = lastLine }
        return lines.filter { $0.id > readUpTo }.map(\.text)
    }

    /// THE PAGE IS LOOKING: pictures come while it keeps asking, and stop three seconds after.
    func seen() -> (number: Int, jpeg: Data)? {
        looked = Date()
        if looking == nil, link != nil {
            looking = Task { [weak self] in
                guard let self else { return }
                await watch { while Date().timeIntervalSince(self.looked) < 3, self.link != nil { self.measure(); try? await Task.sleep(for: .milliseconds(200)) } }
                looking = nil
            }
        }
        if let shot = link?.pictures.latest(after: firstPicture) { return shot }
        return lastJPEG.map { (-1, $0) }
    }
    private var looked = Date.distantPast
    private var looking: Task<Void, Never>?

    private func measure() {
        let rate = phase == .running ? (link?.pictures.perSecond ?? 0).rounded() : 0
        if rate != perSecond { perSecond = rate }
    }

    func watch(_ work: () async -> Void) async {
        watching += 1
        if watching == 1 { link?.send(MaixFrame(.pictures, Data([1]))) }
        await work()
        watching -= 1
        if watching == 0 { link?.send(MaixFrame(.pictures, Data([0]))) }
    }

    func photo(within seconds: Double) async -> Data? {
        guard phase == .running, let link else { return lastJPEG }
        let before = max(link.pictures.number, firstPicture)
        await watch {
            let end = Date().addingTimeInterval(seconds)
            while phase == .running, Date() < end, link.pictures.number <= before, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
        measure()
        return link.pictures.latest(after: firstPicture)?.jpeg ?? lastJPEG
    }

    func question(_ code: String, within seconds: Double) async -> Result<String, MaixFailure> {
        if let no = await connect() { return .failure(no) }
        guard phase == .ready else { return .failure(MaixFailure(message: "\(name) is running \(program). Stop it first.")) }
        await wake()
        guard phase == .ready else { return .failure(MaixFailure(message: "\(name) hung up.")) }
        output = MaixOutput()
        aside = []
        phase = .asking
        defer { aside = nil; if phase == .asking { phase = .ready }; rest() }
        guard let a = await ask(MaixFrame(.run, Data(code.utf8)), for: .runAnswer, within: 10), a.accepted else {
            return .failure(MaixFailure(message: "\(name) did not take Nemeka's question."))
        }
        if phase == .asking, await ask(nil, for: .finished, within: seconds) == nil, phase == .asking {
            _ = await ask(MaixFrame(.stop), for: .stopAnswer, within: 5)
            return .failure(MaixFailure(message: "\(name) took too long to answer."))
        }
        return .success((aside ?? []).joined(separator: "\n"))
    }

    private func learn() async {
        guard let version = MaixCameras.shared.card(host).info?.maixpy, !MaixCameras.shared.knows(version) else { return }
        _ = await learnNow()
    }

    func learnNow() async -> MaixFailure? {
        switch await question(MaixGuide.program, within: 20) {
        case .failure(let no): return no
        case .success(let text):
            guard let guide = MaixGuide.read(text) else {
                Log.info("MaixCAM: the MaixPy guide of \(name) could not be read; its programs run without it.")
                return MaixFailure(message: "The MaixPy guide of \(name) could not be read.")
            }
            guide.save()
            MaixCameras.shared.learned(guide)
            Log.info("MaixCAM: guide of MaixPy \(guide.maixpy) read from \(name), \(guide.modules.count) modules, \(guide.models.count) models.")
            return nil
        }
    }

    func install(_ archive: Data) async -> MaixFailure? {
        if let no = await connect() { return no }
        if phase == .running { await stop() }
        await wake()
        guard phase == .ready else { return MaixFailure(message: "\(name) is busy. Try again in a moment.") }
        phase = .installing(0)
        let a = await ask(MaixFrame(.install, archive), for: .installProgress, within: 90)
        if case .installing = phase { phase = .ready }
        rest()
        guard let a else { return failed("\(name) did not finish the installation.") }
        guard a.payload.first == 100, a.payload.dropFirst().first == 0 else {
            return failed("\(name) could not install it: \(String(decoding: a.payload.dropFirst(2), as: UTF8.self)).")
        }
        return nil
    }
}
