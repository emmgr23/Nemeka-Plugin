import Foundation
import Testing
import MediaProject
import NemekaKit
@testable import Editor

extension FilmSerie {
@MainActor
struct VersionTests {
    private func setup(_ name: String) async throws -> (URL, Films, UUID, Film) {
        let root = try FilmFixtures.folder(name)
        let clip = root.appendingPathComponent("clip.mp4")
        try await FilmFixtures.writeMovie(to: clip, frames: 90)
        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        let conv = UUID()
        var m = try (store.create("Coffee short", in: conv, width: 1080, height: 1920))
        let id = try m.addMedia(clip, probe: try await FilmEngine.probe(clip))
        for from in [0.0, 1.0] { _ = try m.place(media: id, track: "v1", at: nil, from: from, length: 1) }
        #expect(store.save(m))
        return (root, store, conv, m)
    }

    @Test("Versions: a copy, keep one, nothing is lost")
    func versions() async throws {
        let (root, store, conv, a) = try await setup("versions")
        defer { try? FileManager.default.removeItem(at: root) }
        let b = try #require(store.makeVersion(of: a, note: "faster"))
        #expect(b.name == "Coffee short B" && b.letter == "B" && b.versionNote == "faster")
        #expect(store.current(in: conv)?.id == b.id)
        let both = store.versions(of: b)
        #expect(both.map(\.letter) == ["A", "B"])
        #expect(abs(both[0].length - both[1].length) < 0.01)
        let second = try #require(b.shots.first { $0.number == 2 }?.id)
        #expect(store.handEdit(b.id, in: conv) { try $0.deleteClip(second, ripple: true) } == nil)
        #expect(abs((store.film(a.id, in: conv)?.length ?? 0) - 2) < 0.05)
        #expect(abs((store.film(b.id, in: conv)?.length ?? 0) - 1) < 0.05)
        let c = try #require(store.makeVersion(of: store.film(b.id, in: conv)!, note: nil))
        #expect(c.name == "Coffee short C")
        #expect(store.keep(store.film(a.id, in: conv)!))
        #expect(store.versions(of: c).map { $0.kept == true } == [true, false, false])
        #expect(store.current(in: conv)?.id == a.id)
        #expect(store.films(in: conv).count == 3)
        let again = Films(root: root.appendingPathComponent("store", isDirectory: true))
        #expect(again.versions(of: again.film(c.id, in: conv)!).map(\.letter) == ["A", "B", "C"])
        #expect(Films.baseName("Coffee short B", letter: "B") == "Coffee short")
        #expect(Films.baseName("Coffee short", letter: nil) == "Coffee short")
    }

    @Test("Subtitles follow the shots")
    func sousTitresSuivent() async throws {
        let (root, store, conv, a) = try await setup("suivent")
        defer { try? FileManager.default.removeItem(at: root) }
        var m = a
        try m.caption("Un", at: 0.1, length: 0.8)
        try m.caption("Deux", at: 1.1, length: 0.8)
        #expect(store.save(m))
        let first = try #require(m.shots.first { $0.number == 1 })
        try m.trim(first, from: nil, length: 0.5)
        let caps = m.captionShots
        #expect(abs(caps[0].end - 0.5) < 0.05)
        #expect(abs(caps[1].start - 0.6) < 0.05)
        let again = try #require(m.shots.first { $0.number == 1 })
        try m.remove(again)
        #expect(m.captionShots.count == 1)
        #expect(abs(m.captionShots[0].start - 0.1) < 0.05)
        #expect(store.save(m))
        let shot = try #require(m.shots.first { $0.number == 1 })
        #expect(store.handEdit(m.id, in: conv) { try $0.trimEdge(shot.id, start: false, to: 0.5, ripple: true) } == nil)
        #expect((store.film(m.id, in: conv)?.captionShots.first?.end ?? 9) <= 0.51)
    }
}
}
