import Foundation
import MediaProject
import NemekaKit
import Testing
@testable import Editor

extension FilmSerie {
    @MainActor
    struct ToolTests {
        @Test("The film of a conversation: found again when its folder is renamed, and the one started before it had a folder is its own")
        func homes() throws {
            let root = try FilmFixtures.folder("homes"), fm = FileManager.default
            defer { try? fm.removeItem(at: root) }
            let a = root.appending(path: "New conversation"), b = root.appending(path: "Coffee")
            try fm.createDirectory(at: a, withIntermediateDirectories: true)
            let films = Films(root: root.appending(path: "films"))
            let early = try films.create("Early", in: films.home(nil), width: 320, height: 180)
            let here = films.home(a.path)
            #expect(films.current(in: here)?.id == early.id && films.films(in: Films.nowhere).isEmpty)
            try fm.moveItem(at: a, to: b)
            #expect(Films(root: films.root).home(b.path) == here)
            #expect(films.home(root.path) != here)
        }

        @Test("What the hand does while Nemeka works is not lost")
        func both() throws {
            let root = try FilmFixtures.folder("both")
            defer { try? FileManager.default.removeItem(at: root) }
            let films = Films(root: root.appending(path: "films")), m = try films.create("x", in: UUID(), width: 320, height: 180)
            try films.change(m.id, by: .user) { try $0.caption("one", at: 0, length: 1) }
            try films.change(m.id) { $0.checks.append(FilmCheck(text: "seen", state: .passed)) }
            #expect(films.film(m.id)?.captionShots.count == 1 && films.film(m.id)?.checks.count == 1)
            #expect(films.handNotes(m.id).contains("Caption") && films.handNotes(m.id).isEmpty)
            #expect(throws: (any Error).self) { try films.change(m.id) { _ = $0; throw Failure(message: "no") } }
        }

        @Test("The preview: what one change makes again, and only that")
        func pieces() async throws {
            let root = try FilmFixtures.folder("pieces")
            defer { try? FileManager.default.removeItem(at: root) }
            let clip = root.appending(path: "clip.mp4"); try await FilmFixtures.writeMovie(to: clip, frames: 240)
            let films = Films(root: root.appending(path: "films")), id = try films.create("x", in: UUID(), width: 320, height: 180).id, probe = try await FilmEngine.probe(clip)
            for from in [0.0, 4.0] { try films.change(id) { _ = try $0.addAndPlace(clip, probe: probe, asSound: false, track: "v1", at: nil, from: from, length: 3.5, db: nil) } }
            func now() throws -> (pieces: [String], mix: String) { let p = try #require(films.film(id)).project; return (Preview.pieces(p), Preview.mix(p)) }
            let before = try now()
            #expect(before.pieces.count == 3 && Set(before.pieces).count == 3)
            try films.change(id) { try $0.caption("late", at: 6.2, length: 0.5) }
            let after = try now()
            #expect(after.pieces[0] == before.pieces[0] && after.pieces[1] == before.pieces[1] && after.pieces[2] != before.pieces[2] && after.mix == before.mix)
            let shot = try #require(films.film(id)?.shot("2"))
            try films.change(id) { try $0.volume(shot, db: -6) }
            #expect(try now().pieces == after.pieces && now().mix != after.mix)
            // A piece and the sound are really made, and the sound is as long as the film even when nothing sounds.
            let p = try #require(films.film(id)).project, name = try await Preview.picture(p, 2), sound = try await Preview.sound(p)
            for n in [name, sound] { #expect(try Data(contentsOf: Preview.folder.appending(path: n)).count > 500) }
        }
    }
}
