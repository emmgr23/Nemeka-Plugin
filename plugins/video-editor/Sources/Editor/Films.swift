import Foundation
import NemekaKit
import MediaProject

/// A FILM: its project with its whole history, and what was checked on it (frames looked at, sound heard, the exported file).
nonisolated struct Film: Codable, Identifiable, Sendable {
    var id: UUID
    var conversation: UUID
    var name: String
    var created: Date
    var history: ProjectHistory
    var looked: [FilmFrame] = []
    var heard: [VoiceSegment] = []
    var measures: FilmMeasures?
    var checks: [FilmCheck] = []
    var lastExport: String?
    var sound: FilmSound?
    /// What the person changed by hand and Nemeka has not read yet.
    var handNotes: [String] = []
    var speakers: [FilmSpeaker] = []
    var speakerOptions = FilmSpeakerOptions()
    /// Versions of one film: `family` is the id of version A.
    var family: UUID?
    var letter: String?
    var kept: Bool?
    var versionNote: String?
    var editAuthor: Author = .model

    init(id: UUID = UUID(), conversation: UUID, name: String, created: Date = .now, project: MediaProject.Project) {
        self.id = id
        self.conversation = conversation
        self.name = name
        self.created = created
        self.history = ProjectHistory(project: project)
    }

    var project: MediaProject.Project { history.project }
    var revision: Int { history.project.revision }
    var length: Double { FilmEngine.length(project) }
    var shots: [FilmEngine.Shot] { FilmEngine.shots(project) }
    var size: (width: Int, height: Int) {
        (project["format"]?.object["width"]?.int ?? 1080, project["format"]?.object["height"]?.int ?? 1920)
    }

    enum CodingKeys: String, CodingKey { case id, conversation, name, created, history, looked, heard, measures, checks, lastExport, sound, handNotes, speakers, speakerOptions, family, letter, kept, versionNote }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A field added later never makes a film unreadable.
        id = try c.decode(UUID.self, forKey: .id)
        conversation = try c.decode(UUID.self, forKey: .conversation)
        name = try c.decode(String.self, forKey: .name)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? .distantPast
        history = try c.decode(ProjectHistory.self, forKey: .history)
        looked = try c.decodeIfPresent([FilmFrame].self, forKey: .looked) ?? []
        heard = try c.decodeIfPresent([VoiceSegment].self, forKey: .heard) ?? []
        measures = try c.decodeIfPresent(FilmMeasures.self, forKey: .measures)
        checks = try c.decodeIfPresent([FilmCheck].self, forKey: .checks) ?? []
        lastExport = try c.decodeIfPresent(String.self, forKey: .lastExport)
        sound = try c.decodeIfPresent(FilmSound.self, forKey: .sound)
        handNotes = try c.decodeIfPresent([String].self, forKey: .handNotes) ?? []
        speakers = try c.decodeIfPresent([FilmSpeaker].self, forKey: .speakers) ?? []
        speakerOptions = try c.decodeIfPresent(FilmSpeakerOptions.self, forKey: .speakerOptions) ?? FilmSpeakerOptions()
        family = try c.decodeIfPresent(UUID.self, forKey: .family)
        letter = try c.decodeIfPresent(String.self, forKey: .letter)
        kept = try c.decodeIfPresent(Bool.self, forKey: .kept)
        versionNote = try c.decodeIfPresent(String.self, forKey: .versionNote)
    }

    var lastTouched: Date {
        ([created, measures?.measured, sound?.measured] + history.undoEntries.map(\.date)).compactMap { $0 }.max() ?? created
    }
}

nonisolated struct FilmFrame: Codable, Equatable, Sendable {
    var seconds: Double
    var file: String
    var flagged: Bool
}

nonisolated struct FilmMeasures: Codable, Equatable, Sendable {
    var file: String
    var length: Double
    var planned: Double
    var bytes: Int64
    var lufs: Double?
    var longestSilence: Double?
    var measured: Date
}

nonisolated struct FilmSound: Codable, Equatable, Sendable {
    var lufs: Double?
    var peakDb: Double?
    var voiceLUFS: Double?
    var musicLUFS: Double?
    var longestSilence: Double?
    var bars: [Float]?
    var measured: Date
    var musicUnderVoice: Double? {
        guard let v = voiceLUFS, let m = musicLUFS else { return nil }
        return v - m
    }
}

nonisolated struct FilmCheck: Codable, Equatable, Sendable, Identifiable {
    enum State: String, Codable, Sendable { case passed, fixed, open }
    var id: UUID = UUID()
    var text: String
    var state: State
    var at: Double?
}

nonisolated struct VoiceSegment: Codable, Equatable, Sendable { var start: Double; var end: Double; var text: String }

nonisolated enum Subtitles {
    static func srt(_ lines: [VoiceSegment]) -> String {
        func stamp(_ t: Double) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        return lines.enumerated().map { "\($0 + 1)\n\(stamp($1.start)) --> \(stamp($1.end))\n\($1.text)\n" }.joined(separator: "\n")
    }
}

/// WHOSE FILMS: each conversation has its own. The app gives its folder; a folder that is renamed keeps its films (its file number stays the same).
nonisolated struct Home: Codable, Sendable { var id: UUID; var path: String; var node: String? }

/// EVERY FILM, one file each, written aside then put in place. A film changes only through `change`: read again, changed, saved, in one go.
final class Films {
    static let shared = Films(root: Folder.data.appending(path: "films"))
    /// No conversation: the films started from the page.
    static let nowhere = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    let root: URL
    private(set) var all: [Film] = []
    private var homes: [Home] = []
    private(set) var shown: [String: UUID] = [:]

    init(root: URL) {
        self.root = root
        homes = Store.load([Home].self, from: root.appending(path: "homes.json")) ?? []
        shown = Store.load([String: UUID].self, from: root.appending(path: "shown.json")) ?? [:]
        let fm = FileManager.default
        for folder in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where UUID(uuidString: folder.lastPathComponent) != nil {
            for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where UUID(uuidString: f.deletingPathExtension().lastPathComponent) != nil && f.pathExtension == "json" {
                if let film = Store.load(Film.self, from: f) { all.append(film) }
            }
        }
        all.sort { $0.created < $1.created }
    }

    // MARK: Whose

    func home(_ folder: String?) -> UUID {
        guard let folder, !folder.isEmpty else { return Self.nowhere }
        var s = stat()
        let node = stat(folder, &s) == 0 ? "\(s.st_dev):\(s.st_ino)" : nil
        if let i = homes.firstIndex(where: { $0.path == folder || ($0.node != nil && $0.node == node) }) {
            if homes[i].path != folder || homes[i].node != node {
                homes[i].path = folder; homes[i].node = node
                Store.save(homes, to: root.appending(path: "homes.json"))
            }
            return homes[i].id
        }
        let new = Home(id: UUID(), path: folder, node: node)
        homes.append(new)
        // A film just started from the page, before the first message gave the conversation its folder: it is this conversation's.
        for var m in all where m.conversation == Self.nowhere && m.lastTouched > Date(timeIntervalSinceNow: -3_600) {
            let old = root.appending(path: "\(Self.nowhere.uuidString)/\(m.id.uuidString).json")
            m.conversation = new.id
            if save(m) { try? FileManager.default.removeItem(at: old) }
        }
        Store.save(homes, to: root.appending(path: "homes.json"))
        return new.id
    }

    func films(in home: UUID) -> [Film] { all.filter { $0.conversation == home } }
    func film(_ id: UUID?) -> Film? { all.first { $0.id == id } }

    /// The film being worked on here: the one chosen, or the newest.
    func current(in home: UUID) -> Film? {
        let m = film(shown[home.uuidString]) ?? films(in: home).last
        // Without a conversation, yesterday's film does not come back by itself: the page lists it.
        return home == Self.nowhere && (m?.lastTouched ?? .distantPast) < Date(timeIntervalSinceNow: -3_600) && !opened.contains(home) ? nil : m
    }

    private var opened: Set<UUID> = []
    func show(_ id: UUID, in home: UUID) {
        opened.insert(home)
        guard shown[home.uuidString] != id else { return }
        shown[home.uuidString] = id
        Store.save(shown, to: root.appending(path: "shown.json"))
    }

    // MARK: Change

    @discardableResult
    func save(_ m: Film) -> Bool {
        guard Store.save(m, to: root.appending(path: "\(m.conversation.uuidString)/\(m.id.uuidString).json")) else { return false }
        if let i = all.firstIndex(where: { $0.id == m.id }) { all[i] = m } else { all.append(m) }
        return true
    }

    /// `body` gets the film as it is NOW: while a film was rendered or listened to, the other one may have changed it.
    @discardableResult
    func change<T>(_ id: UUID, by author: Author = .model, _ body: (inout Film) throws -> T) throws -> T {
        guard var m = film(id) else { throw FilmEngine.Failure(message: "This film is gone.") }
        m.editAuthor = author
        let before = m.history.undoEntries.count, end = m.pictureEnd, had = m.speakers
        let out = try body(&m)
        // Music that ended with the pictures still does. Refused by the engine: the edit stays, the music does not move.
        if m.history.undoEntries.count > before { do { try m.fitMusic(pictureEndBefore: end) } catch { Log.info("The music could not follow the picture: \(error.localizedDescription)") } }
        if author == .user {
            var labels = Array(m.steps.prefix(max(0, m.history.undoEntries.count - before)).map(\.label).filter { $0 != Film.musicFollowed }.reversed())
            if labels.isEmpty, m.speakers != had { labels = ["changed who speaks"] }
            m.handNotes = Array((m.handNotes + labels).suffix(30))
        }
        m.editAuthor = .model
        guard save(m) else { throw FilmEngine.Failure(message: "The change could not be saved.") }
        return out
    }

    func undo(_ id: UUID, by author: Author, redo: Bool = false, steps: Int = 1) throws -> [String] {
        guard var m = film(id) else { throw FilmEngine.Failure(message: "This film is gone.") }
        var labels: [String] = []
        // The music that followed a change goes back and forth with it: one gesture, one step.
        for _ in 0..<max(1, steps) {
            if redo {
                guard let l = try m.redo() else { break }
                labels.append(l)
                if m.history.redoEntries.last?.label == Film.musicFollowed { _ = try m.redo() }
            } else {
                if m.history.lastUndo?.label == Film.musicFollowed { _ = try m.undo() }
                guard let l = try m.undo() else { break }
                labels.append(l)
            }
        }
        if author == .user, !labels.isEmpty { m.handNotes.append((redo ? "redid " : "undid ") + labels.joined(separator: ", ")) }
        guard save(m) else { throw FilmEngine.Failure(message: "The change could not be saved.") }
        return labels
    }

    /// What the person did by hand since Nemeka last worked here, once.
    func handNotes(_ id: UUID) -> String {
        guard var m = film(id), !m.handNotes.isEmpty else { return "" }
        let list = m.handNotes.joined(separator: "; ")
        m.handNotes = []
        save(m)
        return "\n(The user changed this film by hand since your last call: \(list). Keep those changes.)"
    }

    func create(_ name: String, in home: UUID, width: Int, height: Int) throws -> Film {
        let project = try MediaProject.Project(name: name).applying(.setFormat(width: width, height: height)).project
        let m = Film(conversation: home, name: free(name, in: home), project: project)
        guard save(m) else { throw FilmEngine.Failure(message: "The film could not be saved.") }
        show(m.id, in: home)
        return m
    }

    private func free(_ name: String, in home: UUID) -> String {
        let used = Set(films(in: home).map { $0.name.lowercased() })
        return used.contains(name.lowercased()) ? (2...).lazy.map { "\(name) \($0)" }.first { !used.contains($0.lowercased()) }! : name
    }

    func remove(_ id: UUID) throws {
        guard let m = film(id) else { return }
        // Set aside, not erased: a click on the wrong film is not the end of it.
        let from = root.appending(path: "\(m.conversation.uuidString)/\(id.uuidString).json"), to = root.appending(path: "removed/\(id.uuidString).json")
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: from, to: to)
        all.removeAll { $0.id == id }
        shown = shown.filter { $0.value != id }
        Store.save(shown, to: root.appending(path: "shown.json"))
    }

    // MARK: Versions

    func versions(of m: Film) -> [Film] {
        guard let family = m.family else { return [m] }
        return all.filter { $0.family == family }.sorted { ($0.letter ?? "") < ($1.letter ?? "") }
    }

    /// A copy of the film as it is, with the next letter. The one it comes from does not move.
    func makeVersion(of m: Film, note: String?, in home: UUID) throws -> Film {
        let family = m.family ?? m.id
        if m.family == nil {
            var a = m
            a.family = family; a.letter = "A"
            guard save(a) else { throw FilmEngine.Failure(message: "The film could not be saved.") }
        }
        let used = Set(all.filter { $0.family == family }.compactMap(\.letter))
        guard let letter = "BCDEFGH".map(String.init).first(where: { !used.contains($0) }) else { throw FilmEngine.Failure(message: "Eight versions is the most. Remove one first.") }
        var b = Film(conversation: m.conversation, name: "\(Self.baseName(m.name, letter: m.letter)) \(letter)", project: m.project)
        b.family = family; b.letter = letter; b.versionNote = note
        b.speakers = m.speakers; b.speakerOptions = m.speakerOptions; b.sound = m.sound
        guard save(b) else { throw FilmEngine.Failure(message: "The film could not be saved.") }
        show(b.id, in: home)
        return b
    }

    nonisolated static func baseName(_ name: String, letter: String?) -> String {
        guard let letter, name.hasSuffix(" " + letter) else { return name }
        return String(name.dropLast(letter.count + 1))
    }

    func keep(_ m: Film, in home: UUID) {
        for var v in versions(of: m) where v.kept != (v.id == m.id) { v.kept = v.id == m.id; save(v) }
        show(m.id, in: home)
    }
}
