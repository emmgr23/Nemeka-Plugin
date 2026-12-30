import AVFoundation
import Foundation
import Testing
import MediaProject
import NemekaKit
@testable import Editor

extension FilmSerie {
@MainActor
struct EditTests {
    private func setup(_ name: String) async throws -> (root: URL, clip: URL, store: Films) {
        let root = try FilmFixtures.folder(name)
        let clip = root.appendingPathComponent("clip.mp4")
        try await FilmFixtures.writeMovie(to: clip, frames: 120)
        return (root, clip, Films(root: root.appendingPathComponent("store", isDirectory: true)))
    }

    @Test("Place, number, trim, undo: each edit is one step")
    func gestes() async throws {
        let (root, clip, store) = try await setup("gestes")
        defer { try? FileManager.default.removeItem(at: root) }
        let conv = UUID()
        var m = try (store.create("Essai", in: conv, width: 320, height: 180))
        let probe = try await FilmEngine.probe(clip)
        #expect(probe.kind == "video" && abs(probe.seconds - 4.004) < 0.05 && probe.width == 320)
        #expect(abs(probe.frames - 120) <= 2)
        let id = try m.addMedia(clip, probe: probe)
        #expect(try m.addMedia(clip, probe: probe) == id)
        _ = try m.place(media: id, track: "v1", at: nil, from: 0, length: 1.5)
        let second = try m.place(media: id, track: "v1", at: nil, from: 2, length: 1.0)
        #expect(second.number == 2)
        #expect(abs(m.length - 2.5) < 0.05)
        let shot2 = try #require(m.shot("2"))
        try m.trim(shot2, from: nil, length: 0.5)
        #expect(abs(m.length - 2.0) < 0.05)
        #expect(m.steps.first?.label.hasPrefix("Trimmed shot 2") == true)
        #expect(try m.undo() != nil)
        #expect(abs(m.length - 2.5) < 0.05)
        #expect(m.shot("9") == nil)
        #expect(throws: (any Error).self) { _ = try m.place(media: id, track: "v1", at: nil, from: 99, length: nil) }
        try m.caption("Hello", at: 0.2, length: 1)
        #expect(m.shots.contains { $0.track == "t1" && $0.text == "Hello" })
        #expect(store.save(m))

        let again = Films(root: store.root)
        let back = try #require(again.current(in: conv))
        #expect(back.name == "Essai" && back.shots.count == m.shots.count)
        #expect(!back.steps.isEmpty)
    }

    @Test("The export has the planned length, no black frame, and replaces nothing")
    func exportEtImages() async throws {
        let (root, clip, store) = try await setup("export")
        defer { try? FileManager.default.removeItem(at: root) }
        var m = try (store.create("Export", in: UUID(), width: 320, height: 180))
        let id = try m.addMedia(clip, probe: try await FilmEngine.probe(clip))
        _ = try m.place(media: id, track: "v1", at: nil, from: 0, length: 2)
        let stills = try await FilmEngine.stills(m.project, at: [0.5, 1.5])
        #expect(stills.count == 2)
        #expect(stills.values.allSatisfy { !FilmEngine.isBlack($0) })
        let out = root.appendingPathComponent("out.mp4")
        let receipt = try await FilmEngine.export(m.project, to: out)
        #expect(abs(receipt.seconds - m.length) < 0.1)
        await #expect(throws: (any Error).self) { _ = try await FilmEngine.export(m.project, to: out) }
    }

    @Test("The shot meant is the one of the track said")
    func referenceParPiste() async throws {
        let (root, clip, store) = try await setup("piste")
        defer { try? FileManager.default.removeItem(at: root) }
        var m = try (store.create("Pistes", in: UUID(), width: 1080, height: 1920))
        let probe = try await FilmEngine.probe(clip)
        let id = try m.addMedia(clip, probe: probe)
        let shot1 = try m.place(media: id, track: "v1", at: nil, from: 0, length: 1)
        var sound = probe
        sound.kind = "audio"
        let musicID = try m.addMedia(root.appendingPathComponent("music.m4a"), probe: sound)
        let music = try m.place(media: musicID, track: "a3", at: 0, from: 0, length: 1)
        try m.caption("Hello", at: 0, length: 1)
        #expect(m.reference(of: music) == "music 1")
        #expect(m.shot("music 1")?.id == music.id)
        #expect(m.shot("music")?.id == music.id)
        #expect(m.shot("1", track: "music")?.id == music.id)
        #expect(m.shot("a3")?.id == music.id)
        #expect(m.shot("1")?.id == shot1.id)
        #expect(m.shot("shot 1")?.id == shot1.id)
        #expect(m.shot("2", track: "music") == nil)
        #expect(m.shot("1", track: "nowhere") == nil)
        #expect(m.shot("caption 1")?.text == "Hello")
        try m.volume(try #require(m.shot("music 1")), db: -18)
        #expect(m.steps.first?.label.contains("music 1") == true)
        #expect(Film.captionHeight("bottom", vertical: true) == 0.26)
        try m.restyle(try #require(m.shot("caption 1")), style: "hook-title", position: "top", outline: 6)
        #expect(throws: (any Error).self) { try m.restyle(try #require(m.shot("music 1")), style: nil, position: "top", outline: nil) }
    }

    private func writeTone(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let total = 48_000 * 9 / 2
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total))!
        buffer.frameLength = AVAudioFrameCount(total)
        let data = buffer.floatChannelData![0]
        for i in 0..<total {
            let t = Double(i) / 48_000
            data[i] = (t < 1 || t >= 3) ? Float(0.2 * sin(2 * .pi * 440 * t)) : 0
        }
        try file.write(from: buffer)
    }

    @Test("A film without a picture")
    func audioSeul() async throws {
        let root = try FilmFixtures.folder("audio")
        defer { try? FileManager.default.removeItem(at: root) }
        let tone = root.appendingPathComponent("voice.caf")
        try writeTone(to: tone)
        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        var m = try (store.create("Interview", in: UUID(), width: 1080, height: 1920))
        let probe = try await FilmEngine.probe(tone)
        #expect(probe.kind == "audio")
        let id = try m.addMedia(tone, probe: probe)
        _ = try m.place(media: id, track: "a2", at: nil, from: 0, length: nil)
        #expect(m.isAudioOnly)
        #expect(m.shot("section 1") != nil)
        #expect(abs(m.length - 4.5) < 0.1)
        let found = try await FilmEngine.silences(of: m.project, threshold: -45, minimum: 1)
        #expect(found.count == 1)
        let cut = try m.cutSilences(found, keep: 0.25)
        #expect(cut.count == 1 && abs(cut.seconds - 1.5) < 0.2)
        #expect(abs(m.length - 3.0) < 0.2)
        #expect(m.shots.filter { $0.number != nil }.count == 2)
        #expect(m.steps.first?.label.hasPrefix("Removed 1 silence") == true)
        let before = try #require(try await FilmEngine.listen(m.project).lufs)
        try m.level(by: -23 - before, track: nil, label: "Level")
        let after = try #require(try await FilmEngine.listen(m.project).lufs)
        #expect(abs(after - (-23)) < 1.5)
        let out = root.appendingPathComponent("interview.m4a")
        let r = try await FilmEngine.exportAudioOnly(m.project, to: out)
        #expect(abs(r.seconds - m.length) < 0.15)
        let file = try await FilmEngine.hearing(ofFile: out)
        #expect(abs((file.lufs ?? 0) - after) < 1.5)
        let project = m.project
        await #expect(throws: (any Error).self) { _ = try await FilmEngine.exportAudioOnly(project, to: out) }
        _ = try m.undo()
        _ = try m.undo()
        #expect(abs(m.length - 4.5) < 0.1)
    }

    @Test("Cuts, bars, stored paths")
    func pursFilm() {
        let ranges = Film.cutRanges([.init(start: 0.0, length: 2), .init(start: 3, length: 0.4), .init(start: 5, length: 2)], keep: 0.25, length: 7)
        #expect(ranges.count == 2)
        #expect(abs(ranges[0].start - 0.25) < 0.001 && abs(ranges[1].end - 6.75) < 0.001)
        #expect(FilmEngine.bars(levels: [-60, -30, 0, -120], count: 2) == [0.5, 1])
        let stored = FilmEngine.storedPath(URL(fileURLWithPath: "/Users/emm/clip.mov"), root: URL(fileURLWithPath: "/a/b", isDirectory: true))
        #expect(stored == "../../Users/emm/clip.mov")
        #expect(URL(fileURLWithPath: "/a/b", isDirectory: true).appendingPathComponent(stored).standardizedFileURL.path == "/Users/emm/clip.mov")
    }

    @Test("Silences, even times, free names, spoken tracks")
    func pur() throws {
        let s = FilmEngine.silences(levels: [-20, -60, -60, -60, -20, -60, -20], window: 0.1, minimum: 0.25)
        #expect(s.count == 1 && abs(s[0].start - 0.1) < 0.001 && abs(s[0].length - 0.3) < 0.001)
        #expect(Editor.evenTimes(length: 8, count: 4) == [1, 3, 5, 7])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in ["Coffee.mp4", "Coffee 2.mp4"] { try Data().write(to: folder.appendingPathComponent(n)) }
        #expect(Editor.freeName("Coffee", ext: "mp4", in: folder).lastPathComponent == "Coffee 3.mp4")
        #expect(Editor.freeName("short.mp4", ext: "mp4", in: folder).lastPathComponent == "short.mp4")
        #expect(Editor.freeName("interview.mov", ext: "m4a", in: folder).lastPathComponent == "interview.m4a")
        #expect(Film.track(named: "music", kind: "audio") == "a3")
        #expect(Film.track(named: nil, kind: "audio") == "a2")
        #expect(Film.track(named: nil, kind: "video") == "v1")
        #expect(Film.clock(65) == "1:05")
        #expect(Film.clock(2.5) == "0:02.5")
    }
}
}
