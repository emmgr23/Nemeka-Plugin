import AVFoundation
import Foundation
import Testing
import MediaProject
import NemekaKit
@testable import Editor

extension FilmSerie {
@MainActor
struct FadeReverseTests {
    private func setup(_ name: String, music: Bool = false) async throws -> (URL, Films, UUID, UUID, [String]) {
        let root = try FilmFixtures.folder(name)
        let clip = root.appendingPathComponent("clip.mp4")
        try await FilmFixtures.writeMovie(to: clip, frames: 150)
        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        let conv = UUID()
        var m = try (store.create("Fondus", in: conv, width: 1080, height: 1920))
        let id = try m.addMedia(clip, probe: try await FilmEngine.probe(clip))
        var ids: [String] = []
        for from in [0.0, 1.0, 2.0] { ids.append(try m.place(media: id, track: "v1", at: nil, from: from, length: 1).id) }
        if music {
            let tone = root.appendingPathComponent("music.caf")
            try Self.writeTone(to: tone, seconds: 6)
            let mid = try m.addMedia(tone, probe: try await FilmEngine.probe(tone))
            ids.append(try m.place(media: mid, track: "a3", at: 0, from: 0, length: 3).id)
        }
        #expect(store.save(m))
        return (root, store, m.id, conv, ids)
    }

    private static func writeTone(to url: URL, seconds: Int) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let total = 48_000 * seconds
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total))!
        buffer.frameLength = AVAudioFrameCount(total)
        let data = buffer.floatChannelData![0]
        for i in 0..<total { data[i] = Float(0.2 * sin(2 * .pi * 440 * Double(i) / 48_000)) }
        try file.write(from: buffer)
    }

    @Test("The curve of a fade")
    func courbe() {
        let both = Film.opacityCurve(duration: 30, fadeIn: 9, fadeOut: 15)!
        #expect(both.map(\.frame) == [0, 9, 15, 30])
        #expect(both.map(\.value) == [0, 1, 1, 0])
        #expect(Film.opacityCurve(duration: 30, fadeIn: 0, fadeOut: 9)!.map(\.frame) == [0, 21, 30])
        #expect(Film.opacityCurve(duration: 30, fadeIn: 15, fadeOut: 15)!.map(\.frame) == [0, 15, 30])
        #expect(Film.opacityCurve(duration: 30, fadeIn: 0, fadeOut: 0) == nil)
    }

    @Test("Fades touch the picture and follow its trim")
    func fondusImage() async throws {
        let (root, store, mid, conv, ids) = try await setup("fondus")
        defer { try? FileManager.default.removeItem(at: root) }
        func m() -> Film { store.film(mid, in: conv)! }
        #expect(store.handEdit(mid, in: conv) { try $0.setFades(ids[1], fadeIn: 0.3, fadeOut: 0.3) } == nil)
        #expect(m().hasPictureFade(ids[1]))
        #expect(abs((m().details(of: ids[1])?.fadeIn ?? 0) - 0.3) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.trimEdge(ids[1], start: false, to: 1.6, ripple: true) } == nil)
        #expect(m().hasPictureFade(ids[1]))
        #expect(abs((m().details(of: ids[1])?.fadeOut ?? 0) - 0.3) < 0.05)
        let s = try #require(m().details(of: ids[1])?.start)
        let first = s + 0.005, later = s + 0.45
        let frames = try await FilmEngine.stills(m().project, at: [first, later])
        #expect(frames[first].map(FilmEngine.isBlack) == true)
        #expect(frames[later].map(FilmEngine.isBlack) == false)
        #expect(store.handEdit(mid, in: conv) { try $0.setFades(ids[1], fadeIn: 0, fadeOut: 0) } == nil)
        #expect(!m().hasPictureFade(ids[1]))
        #expect(m().steps.first?.label.contains("No fades") == true)
    }

    @Test("Reverse a shot, then back")
    func inverser() async throws {
        let (root, store, mid, conv, ids) = try await setup("inverse")
        defer { try? FileManager.default.removeItem(at: root) }
        func m() -> Film { store.film(mid, in: conv)! }
        let length = m().length
        let source = try #require(m().reverseSource(of: ids[1]))
        #expect(abs(source.range.lowerBound - 1) < 0.05 && abs(source.range.upperBound - 2) < 0.05)
        let out = try await FilmEngine.reversed(source: source.url, range: source.range, fps: source.fps)
        defer { try? FileManager.default.removeItem(at: out.url) }
        #expect(out.probe.kind == "video")
        #expect(store.handEdit(mid, in: conv) { try $0.reverse(ids[1], rendered: out.url, probe: out.probe) } == nil)
        #expect(m().isReversed(ids[1]))
        #expect(m().reverseSource(of: ids[1]) == nil)
        #expect(abs(m().length - length) < 0.05)
        #expect(m().steps.first?.label.contains("backwards") == true)
        #expect(store.handEdit(mid, in: conv) { try $0.reverse(ids[1], rendered: nil, probe: nil) } == nil)
        #expect(!m().isReversed(ids[1]))
        #expect(abs((m().details(of: ids[1])?.sourceIn ?? 0) - 1) < 0.05)
    }

    @Test("Music ends with the pictures; the note about the hand survives a restart")
    func musiqueEtNote() async throws {
        let (root, store, mid, conv, ids) = try await setup("musique", music: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func m() -> Film { store.film(mid, in: conv)! }
        #expect(abs((m().details(of: ids[3]).map { $0.start + $0.length } ?? 0) - 3) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.trimEdge(ids[2], start: false, to: 2.6, ripple: true) } == nil)
        #expect(abs((m().details(of: ids[3]).map { $0.start + $0.length } ?? 0) - 2.6) < 0.05)
        #expect(m().steps.first?.label == "Music ends with the picture")
        let again = Films(root: root.appendingPathComponent("store", isDirectory: true))
        let note = try #require(again.consumeUserEdits(for: conv))
        #expect(note.contains("shortened") && !note.contains("Music ends"))
        #expect(again.consumeUserEdits(for: conv) == nil)
        let third = Films(root: root.appendingPathComponent("store", isDirectory: true))
        #expect(third.consumeUserEdits(for: conv) == nil)
    }

    @Test("The mix is ready for the dictation", .timeLimit(.minutes(3)))
    func dictee() async throws {
        let root = try FilmFixtures.folder("dictee")
        defer { try? FileManager.default.removeItem(at: root) }
        let tone = root.appendingPathComponent("voice.caf")
        try Self.writeTone(to: tone, seconds: 3)
        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        var m = try (store.create("Voix", in: UUID(), width: 1080, height: 1920))
        let id = try m.addMedia(tone, probe: try await FilmEngine.probe(tone))
        _ = try m.place(media: id, track: "a2", at: 0, from: 0, length: 3)
        let wav = root.appendingPathComponent("voice.wav")
        try await FilmEngine.voiceFile(m.project, through: root.appendingPathComponent("mix.caf"), to: wav)
        let heard = try AVAudioFile(forReading: wav)
        #expect(heard.fileFormat.sampleRate == 16_000 && heard.fileFormat.channelCount == 1 && abs(Double(heard.length) / 16_000 - 3) < 0.1)
        let n = try m.subtitles([VoiceSegment(start: 0, end: 1.0166, text: "Un."), VoiceSegment(start: 1.0166, end: 2.0333, text: "Deux."),
                                 VoiceSegment(start: 2.0333, end: 3, text: "Trois.")], style: nil, position: nil)
        #expect(n == 3)
        let out = try await FilmEngine.exportAudioOnly(m.project, to: root.appendingPathComponent("voix.m4a"))
        #expect(abs(out.seconds - 3) < 0.1)
        let segs = [VoiceSegment(start: 0, end: 1, text: "Un.")]
        #expect(Subtitles.srt(segs).hasPrefix("1\n00:00:00,000 --> 00:00:01,000\nUn."))
    }

    @Test("Without times, sentences are laid on the voice")
    func tempsSurLaVoix() {
        let phrases = FilmTiming.phrases("Bonjour, et merci d'être là. Vous ouvrez un café ce printemps, c'est bien ça ? Oui.")
        #expect(phrases.first == "Bonjour, et merci d'être là.")
        #expect(phrases.allSatisfy { $0.count <= FilmTiming.maxChars })
        #expect(phrases.last == "Oui.")
        let speech = FilmTiming.speech(silences: [(start: 2, length: 1), (start: 5, length: 1)], length: 8)
        #expect(speech.count == 3)
        #expect(speech[1].start == 3 && speech[1].end == 5)
        let timed = FilmTiming.timed("Une phrase assez longue ici. Courte. Encore une phrase.", speech: speech)
        #expect(timed.count == 3)
        #expect(timed[0].start == 0)
        #expect(timed.last!.end <= 8.0001)
        #expect(zip(timed, timed.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 })
        #expect(timed.allSatisfy { $0.end - $0.start >= 0.5 })
        #expect(timed.contains { abs($0.start - 3) < 1e-6 } || timed.contains { abs($0.start - 6) < 1e-6 })
        #expect(FilmTiming.timed("", speech: speech).isEmpty)
    }
}
}
