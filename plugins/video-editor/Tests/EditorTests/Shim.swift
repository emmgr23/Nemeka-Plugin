import Foundation
import MediaProject
import Testing
@testable import Editor

/// One at a time: several videos written at once choke the encoder.
@Suite(.serialized)
enum FilmSerie {}

extension Films {
    func film(_ id: UUID, in home: UUID) -> Film? { film(id) }
    func makeVersion(of m: Film, note: String?) -> Film? { try? makeVersion(of: m, note: note, in: m.conversation) }
    func keep(_ m: Film) -> Bool { keep(m, in: m.conversation); return true }
    /// What went wrong, or nil.
    func handEdit(_ id: UUID, in home: UUID, note: String? = nil, _ body: (inout Film) throws -> Void) -> String? {
        do { try change(id, by: .user, body); return nil } catch { return error.localizedDescription }
    }
    func handUndo(_ id: UUID, in home: UUID) -> String? { do { _ = try undo(id, by: .user); return nil } catch { return error.localizedDescription } }
    func consumeUserEdits(for home: UUID) -> String? { current(in: home).map { handNotes($0.id) }.flatMap { $0.isEmpty ? nil : $0 } }
}
