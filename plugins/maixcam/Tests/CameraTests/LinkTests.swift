import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
@testable import Camera
@testable import NemekaKit

/// A CAMERA PLAYED ON THIS MAC: the same port, the same frames as a real one. It says what was done to it, and plays the faults seen
/// on the real one: the screen still taken, the link cut, a program already running.
nonisolated final class FakeCamera: @unchecked Sendable {
    enum Act: Sendable { case output(String), picture, wait(Double), end(Int32), hangUp }
    private let queue = DispatchQueue(label: "fake-maixcam")
    private let listener: NWListener
    private var connection: NWConnection?
    private var reader = MaixReader()
    private var scripts: [[Act]]
    private var running = false
    private var pictures = true
    private var heard: [UInt8] = []
    private var texts: [String] = []
    private var sent = 0
    private var run = 0
    var film = FakeCamera.jpeg

    init(_ scripts: [[Act]]) throws {
        self.scripts = scripts
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        let how = NWParameters.tcp
        how.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: how, on: .any)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            connection = c
            c.start(queue: queue)
            listen(c)
        }
    }

    func start() async -> UInt16 {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            let once = Once()
            listener.stateUpdateHandler = { if case .ready = $0, once.take() { k.resume() } }
            listener.start(queue: queue)
        }
        return listener.port?.rawValue ?? 0
    }
    func close() { listener.cancel(); connection?.cancel(); queue.async { self.run += 1 } }
    var commands: [UInt8] { queue.sync { heard } }
    var programs: [String] { queue.sync { texts } }
    var picturesSent: Int { queue.sync { sent } }

    private func listen(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            for f in data.map({ self.reader.take($0) }) ?? [] { answer(f) }
            listen(c)
        }
    }

    private func say(_ raw: MaixFrame.Command, _ payload: Data) {
        connection?.send(content: MaixFrame(raw, payload).encoded, contentContext: .init(identifier: "f", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]), completion: .idempotent)
    }

    private func answer(_ f: MaixFrame) {
        heard.append(f.raw)
        switch f.command {
        case .auth: say(.authAnswer, Data([1]))
        case .askInfo: say(.info, Data(#"{"sysVer":"fake","maixpyVer":"0.0.0","apiKey":"x","device":"MaixCAM2"}"#.utf8))
        case .pictures: pictures = f.payload.first == 1
        case .stop:
            if running { running = false; run += 1; say(.finished, Data([0, 0, 0, 0])) }
            say(.stopAnswer, Data([1]))
        case .run, .runProject:
            texts.append(String(decoding: f.payload, as: UTF8.self))
            guard !running else { say(.runAnswer, Data([0]) + Data("code already running".utf8)); return }
            running = true
            run += 1
            say(.runAnswer, Data([1]))
            play(scripts.isEmpty ? [.end(0)] : scripts.removeFirst(), run)
        case .install:
            for (n, text) in [(0, "start"), (60, "check app format"), (100, "install done")] { say(.installProgress, Data([UInt8(n), 0]) + Data(text.utf8)) }
        default: break
        }
    }

    private func play(_ acts: [Act], _ mine: Int) {
        guard run == mine, let first = acts.first else { return }
        let rest = Array(acts.dropFirst())
        switch first {
        case .output(let t): say(.output, Data(t.utf8))
        case .picture: if pictures { sent += 1; say(.picture, Data([1]) + film) }
        case .end(let code): running = false; withUnsafeBytes(of: UInt32(bitPattern: code).littleEndian) { say(.finished, Data($0)) }
        case .hangUp: connection?.cancel(); return
        case .wait(let s): queue.asyncAfter(deadline: .now() + s) { self.play(rest, mine) }; return
        }
        play(rest, mine)
    }

    static let jpeg: Data = {
        let c = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        let out = NSMutableData(), d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        CGImageDestinationFinalize(d)
        return out as Data
    }()
}

/// One at a time: the played camera has one port.
@Suite(.serialized) @MainActor
struct LinkTests {
    private func with(_ scripts: [[FakeCamera.Act]], _ body: (MaixCamera, FakeCamera) async throws -> Void) async throws {
        let fake = try FakeCamera(scripts)
        MaixLink.port = await fake.start()
        MaixCameras.shared.learned(MaixGuide(maixpy: "0.0.0", models: [], fonts: [], modules: [:]))
        MaixCamera.trial = true
        let camera = MaixCamera(host: "127.0.0.1")
        try await body(camera, fake)
        camera.hangUp()
        fake.close()
    }

    private func until(_ done: () -> Bool) async {
        let end = Date().addingTimeInterval(60)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func runReadAndKnowHowItEnded() async throws {
        try await with([[.output("-- [I] driver\nhel"), .output("lo\n"), .picture, .picture, .wait(0.2), .output("end"), .end(0)]]) { c, fake in
            await c.watch {
                #expect(await c.run("trial", code: "print(1)") == nil)
                #expect(c.program == "trial")
                await c.listen(60)
            }
            #expect(c.phase == .ready && c.ending?.code == 0 && c.ending?.stopped == false)
            #expect(c.unread() == ["hello", "end"] && c.unread().isEmpty)
            #expect(await c.photo(within: 1) == FakeCamera.jpeg)
            #expect(fake.commands.prefix(4) == [1, 14, 12, 3])
        }
    }

    @Test func nobodyLooksNoPictureIsSent() async throws {
        let film = (0..<9_000).flatMap { _ in [FakeCamera.Act.picture, .wait(0.01)] }
        try await with([film]) { c, fake in
            #expect(await c.run("film", code: "x") == nil)
            try await Task.sleep(for: .milliseconds(300))
            #expect(fake.picturesSent == 0)
            #expect(await c.photo(within: 60) == FakeCamera.jpeg)
            await until { fake.commands.filter { $0 == 14 }.count == 3 }
            let after = fake.picturesSent
            try await Task.sleep(for: .milliseconds(300))
            #expect(after > 0 && fake.picturesSent == after)
            // The page looks: pictures come, and stop when it no longer asks.
            await until { (c.seen()?.number ?? 0) > after }
            #expect(c.seen()?.jpeg == FakeCamera.jpeg && fake.picturesSent > after)
        }
    }

    @Test func anErrorGivesItsCodeAndANewProgramStopsTheOld() async throws {
        try await with([[.wait(300), .end(0)], [.output("Traceback\nNameError: name 'x' is not defined\n"), .end(1)]]) { c, fake in
            #expect(await c.run("one", code: "x") == nil)
            #expect(await c.run("two", code: "x") == nil)
            await c.listen(60)
            #expect(c.program == "two" && c.ending?.code == 1 && c.lines.last?.text.hasPrefix("NameError") == true)
            #expect(fake.commands.filter { $0 == 7 }.count == 1)
        }
    }

    @Test func aScreenStillTakenIsTriedAgainOnce() async throws {
        let taken: [FakeCamera.Act] = [.output("RuntimeError: : Unknown error: VO init failed\n"), .end(1)]
        try await with([taken, [.output("ok\n"), .end(0)]]) { c, _ in
            #expect(await c.run("trial", code: "x") == nil)
            await c.listen(60)
            #expect(c.ending?.code == 0 && c.lines.map(\.text) == ["ok"])
        }
        try await with([taken, taken]) { c, fake in
            #expect(await c.run("trial", code: "x") == nil)
            await c.listen(60)
            #expect(c.ending?.code == 1 && fake.programs.filter { $0 == "x" }.count == 2)
        }
    }

    @Test func betweenTwoProgramsTheScreenSaysWhoHoldsIt() async throws {
        try await with([[.output("a\n"), .end(0)], [.output("noise of the wait\n"), .wait(300)], [.output("b\n"), .end(0)]]) { c, fake in
            #expect(await c.run("one", code: "x") == nil)
            await c.listen(60)
            await until { fake.programs.count == 2 }
            #expect(fake.programs == ["x", MaixCamera.waitingScreen] && c.phase == .ready && c.program == "one" && c.lines.map(\.text) == ["a"])
            #expect(await c.run("two", code: "x") == nil)
            await c.listen(60)
            #expect(c.lines.map(\.text) == ["b"] && c.ending?.code == 0)
            #expect(Array(fake.programs.prefix(3)) == ["x", MaixCamera.waitingScreen, "x"])
        }
    }

    @Test func unpluggedWhileItRunsNothingWaitsForever() async throws {
        try await with([[.output("start\n"), .wait(0.2), .hangUp]]) { c, _ in
            #expect(await c.run("trial", code: "x") == nil)
            await c.listen(60)
            #expect(c.phase == .idle && c.ending?.code == -1 && c.problem?.contains("hung up") == true && c.lines.first?.text == "start")
        }
    }

    @Test func aQuestionStaysApartAndAnAppInstalls() async throws {
        let apps: [FakeCamera.Act] = [.output("NEMEKA-APPS {\"apps\": [], \"startsWith\": \"\"}\n"), .end(0)]
        try await with([[.output("for them\n"), .end(0)], apps, apps]) { c, _ in
            #expect(await c.run("theirs", code: "x") == nil)
            await c.listen(60)
            let said = try await c.question(MaixApps.list, within: 60).get()
            #expect(MaixApps.read(said) == .init(apps: [], startsWith: ""))
            #expect(c.lines.map(\.text) == ["for them"] && c.program == "theirs")
            #expect(await c.install(Data("zip".utf8)) == nil && c.phase == .ready)
        }
    }

    @Test func nobodyThereTheReasonInSeconds() async throws {
        MaixLink.port = 9
        MaixCamera.trial = true
        let c = MaixCamera(host: "127.0.0.1")
        let no = await c.run("trial", code: "x")
        #expect(no?.message.contains("does not answer") == true && c.phase == .idle && c.problem != nil)
    }
}
