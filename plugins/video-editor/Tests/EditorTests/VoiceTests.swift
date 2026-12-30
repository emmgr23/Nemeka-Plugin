import AVFoundation
import Foundation
import Testing
import MediaProject
import NemekaKit
@testable import Editor

extension FilmSerie {
@MainActor
struct VoiceTests {
    nonisolated static func voice(_ f0: Double, seconds: Double, rate: Double = 48_000) -> [Float] {
        let n = Int(seconds * rate)
        var phase = 0.0
        return (0..<n).map { i in
            let t = Double(i) / rate
            let f = f0 * (1 + 0.01 * sin(2 * .pi * 5 * t))
            phase += 2 * .pi * f / rate
            var v = 0.0
            for k in 1...8 { v += sin(Double(k) * phase) / Double(k) }
            return Float(0.15 * v * (0.6 + 0.4 * sin(2 * .pi * 3 * t)))
        }
    }

    @Test("The pitch of a voice, and voices grouped")
    func pur() throws {
        let low = FilmSpeakers.features(Self.voice(115, seconds: 1.2), rate: 48_000, from: 0, to: 1.2)
        let high = FilmSpeakers.features(Self.voice(230, seconds: 1.2), rate: 48_000, from: 0, to: 1.2)
        let l = try #require(low), h = try #require(high)
        #expect(abs(pow(2, l[0]) - 115) < 8)
        #expect(abs(pow(2, h[0]) - 230) < 15)
        #expect(FilmSpeakers.features([Float](repeating: 0, count: 48_000), rate: 48_000, from: 0, to: 1) == nil)
        let mixed: [[Double]?] = [l, h, l, nil, h, l]
        #expect(FilmSpeakers.cluster(mixed) == [0, 1, 0, nil, 1, 0])
        #expect(Set(FilmSpeakers.cluster([l, l, l, l]).compactMap { $0 }) == [0])
        let w = FilmSpeakers.windows([(start: 0, end: 4.4), (start: 5, end: 6)])
        #expect(w.count == 4 && abs(w[2].end - 4.4) < 1e-9)
        #expect(FilmSpeakers.label(start: 2.6, end: 5.3, turns: w, labels: [0, 0, 1, 0]) == 1)
        #expect(FilmSpeakers.label(start: 9, end: 10, turns: w, labels: [0, 0, 1, 0]) == 0)
        #expect(Set(FilmSpeakers.cluster([l, h, l, h], count: 1).compactMap { $0 }) == [0])
    }

    @Test("Two voices: colours, corrections, names, the .srt", .timeLimit(.minutes(3)))
    func film() async throws {
        let root = try FilmFixtures.folder("voix")
        defer { try? FileManager.default.removeItem(at: root) }
        let rate = 48_000.0
        var all: [Float] = []
        for f in [115.0, 230, 115, 230] { all += Self.voice(f, seconds: 1.5) }
        let url = root.appendingPathComponent("dialogue.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(all.count))!
        buffer.frameLength = AVAudioFrameCount(all.count)
        for i in all.indices { buffer.floatChannelData![0][i] = all[i] }
        try file.write(from: buffer)

        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        let conv = UUID()
        var m = try (store.create("Dialogue", in: conv, width: 1080, height: 1920))
        let id = try m.addMedia(url, probe: try await FilmEngine.probe(url))
        _ = try m.place(media: id, track: "a2", at: 0, from: 0, length: 6)
        _ = try m.subtitles([VoiceSegment(start: 0.05, end: 1.45, text: "Bonjour."), VoiceSegment(start: 1.55, end: 2.95, text: "Salut."),
                             VoiceSegment(start: 3.05, end: 4.45, text: "Ça va ?"), VoiceSegment(start: 4.55, end: 5.95, text: "Oui.")],
                            style: nil, position: nil)
        #expect(store.save(m))
        func cur() -> Film { store.film(m.id, in: conv)! }

        let labels = try await cur().detectSpeakers()
        let caps = cur().captionShots
        #expect(caps.map { labels[$0.id] } == [0, 1, 0, 1])
        #expect(store.handEdit(m.id, in: conv) { try $0.applySpeakers(labels) } == nil)
        #expect(cur().speakers.map(\.name) == ["Speaker 1", "Speaker 2"])
        #expect(cur().speakerStats.map(\.lines) == [2, 2])
        #expect(cur().speakerSpans.map(\.color) == [FilmSpeakers.palette[0], FilmSpeakers.palette[1], FilmSpeakers.palette[0], FilmSpeakers.palette[1]])
        #expect(store.handEdit(m.id, in: conv) { try $0.setSpeaker(caps[3].id, to: "s1") } == nil)
        #expect(cur().speakerStats.map(\.lines) == [3, 1])
        #expect(store.handUndo(m.id, in: conv) == nil)
        #expect(cur().speakerStats.map(\.lines) == [2, 2])
        #expect(store.handEdit(m.id, in: conv, note: "renamed") { try $0.renameSpeaker("s1", "Thomas") } == nil)
        var o = cur().speakerOptions; o.nameOnScreen = true
        #expect(store.handEdit(m.id, in: conv) { try $0.setSpeakerOptions(o) } == nil)
        #expect(cur().captionShots[0].text == "Thomas: Bonjour.")
        #expect(cur().srtSegments.map(\.text) == ["THOMAS: Bonjour.", "SPEAKER 2: Salut.", "THOMAS: Ça va ?", "SPEAKER 2: Oui."])
        #expect(store.handEdit(m.id, in: conv) { try $0.mergeSpeaker("s2", into: "s1") } == nil)
        #expect(cur().speakerStats.count == 1)
        #expect(store.handUndo(m.id, in: conv) == nil)
        #expect(cur().speakerStats.count == 2)
        let notes = try #require(store.consumeUserEdits(for: conv))
        #expect(notes.contains("2 voices"))
    }
}
}
