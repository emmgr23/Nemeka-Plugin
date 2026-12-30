import Foundation
import Testing
import MediaProject
import NemekaKit
@testable import Editor

extension FilmSerie {
@MainActor
struct HandTests {
    private func setup() async throws -> (URL, Films, UUID, UUID, [String]) {
        let root = try FilmFixtures.folder("retouche")
        let clip = root.appendingPathComponent("clip.mp4")
        try await FilmFixtures.writeMovie(to: clip, frames: 150)
        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        let conv = UUID()
        var m = try (store.create("Retouche", in: conv, width: 1080, height: 1920))
        let probe = try await FilmEngine.probe(clip)
        let id = try m.addMedia(clip, probe: probe)
        var ids: [String] = []
        for from in [0.0, 1.0, 2.0] { ids.append(try m.place(media: id, track: "v1", at: nil, from: from, length: 1).id) }
        try m.caption("Hello", at: 0.2, length: 0.8)
        #expect(store.save(m))
        return (root, store, m.id, conv, ids)
    }

    @Test("Each edit of the hand is one step")
    func gestes() async throws {
        let (root, store, mid, conv, ids) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        func m() -> Film { store.film(mid, in: conv)! }
        #expect(abs(m().length - 3) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.trimEdge(ids[1], start: false, to: 1.6, ripple: true) } == nil)
        #expect(abs(m().length - 2.6) < 0.05)
        #expect(m().authoredSteps.first?.byUser == true)
        #expect(m().authoredSteps.first?.label.contains("shortened by 0.4") == true)
        #expect(store.handEdit(mid, in: conv) { try $0.reorder(ids[2], before: ids[0]) } == nil)
        #expect(m().shot("1")?.id == ids[2])
        // A moment out of everything, one step.
        let whole = m().length
        #expect(store.handEdit(mid, in: conv) { try $0.cut(from: 0.5, length: 0.5) } == nil && abs(m().length - whole + 0.5) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.cut(from: 99, length: 1) } != nil)
        #expect(store.handUndo(mid, in: conv) == nil && abs(m().length - whole) < 0.05)
        // By its place in seconds, as Nemeka says it: last, then first again.
        #expect(store.handEdit(mid, in: conv) { try $0.place(ids[2], at: 99) } == nil && m().shot("3")?.id == ids[2])
        #expect(store.handEdit(mid, in: conv) { try $0.place(ids[2], at: 0) } == nil && m().shot("1")?.id == ids[2])
        #expect(store.handEdit(mid, in: conv) { try $0.split(ids[2], at: 0.5) } == nil)
        #expect(m().shots.filter { $0.number != nil }.count == 4)
        let before = m().steps.count
        #expect(store.handEdit(mid, in: conv) { try $0.split(ids[0], at: 0.1) } != nil)
        #expect(m().steps.count == before)
        #expect(store.handEdit(mid, in: conv) { try $0.duplicate(ids[0]) } == nil)
        #expect(m().shots.filter { $0.number != nil }.count == 5)
        #expect(abs(m().length - 3.6) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.deleteClip(ids[0], ripple: true) } == nil)
        #expect(abs(m().length - 2.6) < 0.05)
        let note = try #require(store.consumeUserEdits(for: conv))
        #expect(note.contains("by hand") && note.contains("Shot 2 shortened"))
        #expect(store.consumeUserEdits(for: conv) == nil)
        #expect(store.handUndo(mid, in: conv) == nil)
        #expect(abs(m().length - 3.6) < 0.05)
        #expect(store.consumeUserEdits(for: conv)?.contains("undid Deleted") == true)
    }

    @Test("Speed, fades, held picture, marker, subtitle, tracks")
    func inspecteur() async throws {
        let (root, store, mid, conv, ids) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        func m() -> Film { store.film(mid, in: conv)! }
        #expect(store.handEdit(mid, in: conv) { try $0.setSpeed(ids[0], 2) } == nil)
        #expect(m().details(of: ids[0])?.speed == 2)
        #expect(abs((m().details(of: ids[0])?.length ?? 0) - 0.5) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.setFades(ids[1], fadeIn: 0.3, fadeOut: 0.5) } == nil)
        #expect(abs((m().details(of: ids[1])?.fadeOut ?? 0) - 0.5) < 0.05)
        #expect(store.handEdit(mid, in: conv) { try $0.freeze(ids[1], at: 1.0) } == nil)
        #expect(m().details(of: ids[1])?.frozen == true)
        #expect(store.handEdit(mid, in: conv) { try $0.freeze(ids[1], at: nil) } == nil)
        #expect(m().details(of: ids[1])?.frozen == false)
        #expect(store.handEdit(mid, in: conv) { try $0.detachSound(ids[2]) } != nil)
        #expect(store.handEdit(mid, in: conv) { try $0.addMarker(at: 1.2) } == nil)
        #expect(m().markerTimes.count == 1)
        let cap = try #require(m().shot("caption 1")?.id)
        #expect(store.handEdit(mid, in: conv) { try $0.setCaptionText(cap, "Bonjour") } == nil)
        #expect(m().details(of: cap)?.text == "Bonjour")
        #expect(store.handEdit(mid, in: conv) { try $0.setCaptionSize(cap, "L") } == nil)
        #expect(m().details(of: cap)?.captionSize == "L")
        #expect(store.handEdit(mid, in: conv) { try $0.setTrackVolume("v1", db: -6) } == nil)
        #expect(m().trackDetails("v1")?.volumeDb == -6)
        #expect(store.handEdit(mid, in: conv) { try $0.setTrackMuted("v1", true) } == nil)
        #expect(m().trackDetails("v1")?.muted == true)
        #expect(store.handEdit(mid, in: conv) { try $0.setDucking(false) } == nil)
        #expect(m().trackDetails("a3")?.ducking == false)
    }
}
}
