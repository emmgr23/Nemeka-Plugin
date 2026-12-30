import Foundation
import MediaProject

extension Film {
    nonisolated static func track(named name: String?, kind: String) -> String {
        switch (name ?? "").lowercased() {
        case "main", "v1", "video": "v1"
        case "overlay", "v2": "v2"
        case "sound", "dialogue", "a1": "a1"
        case "voice", "voiceover", "voice-over", "narration", "a2": "a2"
        case "music", "a3": "a3"
        case "captions", "subtitles", "text", "t1": "t1"
        default: kind == "audio" ? "a2" : "v1"
        }
    }

    nonisolated static func clock(_ s: Double) -> String {
        let t = (max(0, s) * 10).rounded() / 10
        let m = Int(t) / 60, sec = t - Double(m * 60)
        return sec.truncatingRemainder(dividingBy: 1) < 0.05 || sec.truncatingRemainder(dividingBy: 1) > 0.95
            ? String(format: "%d:%02d", m, Int(sec.rounded()))
            : String(format: "%d:%04.1f", m, sec)
    }

    private var fps: FrameRate { project.fps }

    nonisolated static func knownTrack(_ name: String) -> String? {
        switch name.lowercased() {
        case "main", "v1", "video", "shot", "shots": "v1"
        case "overlay", "v2": "v2"
        case "sound", "dialogue", "a1": "a1"
        case "voice", "voiceover", "voice-over", "narration", "a2": "a2"
        case "music", "a3": "a3"
        case "captions", "caption", "subtitles", "subtitle", "text", "t1": "t1"
        default: nil
        }
    }

    nonisolated static func spokenTrack(_ id: String) -> String {
        switch id {
        case "v1": "shot"
        case "v2": "overlay"
        case "a1": "sound"
        case "a2": "voice"
        case "a3": "music"
        case "t1": "caption"
        default: id
        }
    }

    func reference(of shot: FilmEngine.Shot) -> String {
        if let n = shot.number { return "\(n)" }
        let same = shots.filter { $0.track == shot.track }.sorted { $0.start < $1.start }
        let n = (same.firstIndex { $0.id == shot.id } ?? 0) + 1
        return "\(Self.spokenTrack(shot.track)) \(n)"
    }

    func shot(_ ref: String, track: String? = nil) -> FilmEngine.Shot? {
        let r = ref.trimmingCharacters(in: .whitespaces).lowercased()
        let words = r.split(whereSeparator: { $0 == " " || $0 == "#" }).map(String.init)
        func nth(_ n: Int, on track: String) -> FilmEngine.Shot? {
            let same = shots.filter { $0.track == track }.sorted { $0.start < $1.start }
            return n >= 1 && n <= same.count ? same[n - 1] : nil
        }
        if let name = track {
            guard let t = Self.knownTrack(name) else { return nil }
            if let n = Int(words.last ?? "") { return nth(n, on: t) }
            if words.isEmpty || words.allSatisfy({ Self.knownTrack($0) == t }) { return nth(1, on: t) }
        }
        if let n = Int(words.last ?? ""), words.count == 1 || ["shot", "section", "plan"].contains(words.first ?? "") { return shots.first { $0.number == n } }
        if let first = words.first, let t = Self.knownTrack(first) {
            return nth(words.count > 1 ? Int(words[1]) ?? 1 : 1, on: t)
        }
        if let byID = shots.first(where: { $0.id.lowercased() == r }) { return byID }
        return shots.sorted { $0.start < $1.start }.first { $0.name.lowercased() == r || ($0.file.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() } == r) }
    }

    private mutating func apply(_ op: EditOperation, _ label: String) throws {
        try history.apply(op, label: label, author: editAuthor)
    }

    var isAudioOnly: Bool {
        let used = project.tracks.filter { !$0.items.isEmpty }
        return !used.isEmpty && used.allSatisfy { $0.kind == "audio" || $0.kind == "text" }
            && used.contains { $0.kind == "audio" }
    }

    mutating func addMedia(_ url: URL, probe: FilmEngine.Probe, asSound: Bool = false) throws -> String {
        let path = FilmEngine.storedPath(url)
        var probe = probe
        if asSound, probe.kind == "video" {
            guard probe.hasAudio else { throw FilmEngine.Failure(message: "\(url.lastPathComponent) has no sound to use.") }
            probe.kind = "audio"
            probe.width = nil
            probe.height = nil
        }
        if let known = project.media.first(where: { $0.path == path && $0.kind == probe.kind }) { return known.id }
        let id = "m\(project.media.count + 1)"
        try apply(.addMedia(FilmEngine.media(id: id, url: url, probe: probe)), "Added \(url.lastPathComponent)")
        return id
    }

    mutating func place(media id: String, track: String, at: Double?, from: Double, length: Double?) throws -> FilmEngine.Shot {
        guard let media = project.media.first(where: { $0.id == id }) else { throw FilmEngine.Failure(message: "Unknown media \(id).") }
        let (item, label) = try makeItem(media, track: track, at: at, from: from, length: length)
        try apply(.insert(track: track, item: item), label)
        guard let placed = shots.first(where: { $0.id == item.id }) else { throw FilmEngine.Failure(message: "The shot was not kept.") }
        return placed
    }

    mutating func addAndPlace(_ url: URL, probe: FilmEngine.Probe, asSound: Bool, track: String, at: Double?,
                              from: Double, length: Double?, db: Double?) throws -> FilmEngine.Shot {
        var probe = probe
        if asSound, probe.kind == "video" {
            guard probe.hasAudio else { throw FilmEngine.Failure(message: "\(url.lastPathComponent) has no sound to use.") }
            probe.kind = "audio"; probe.width = nil; probe.height = nil
        }
        let path = FilmEngine.storedPath(url)
        var ops: [EditOperation] = []
        let media: Media
        if let known = project.media.first(where: { $0.path == path && $0.kind == probe.kind }) {
            media = known
        } else {
            var n = project.media.count + 1
            while project.media.contains(where: { $0.id == "m\(n)" }) { n += 1 }
            media = FilmEngine.media(id: "m\(n)", url: url, probe: probe)
            ops.append(.addMedia(media))
        }
        let (item, firstLabel) = try makeItem(media, track: track, at: at, from: from, length: length)
        var label = firstLabel
        ops.append(.insert(track: track, item: item))
        if let db {
            ops.append(.setProperties(item: item.id, patch: ["volumeDb": .number(db)]))
            label += String(format: ", volume %+.0f dB", db)
        }
        try apply(ops.count == 1 ? ops[0] : .group(label: "Place", author: editAuthor, ops: ops), label)
        guard let placed = shots.first(where: { $0.id == item.id }) else { throw FilmEngine.Failure(message: "The shot was not kept.") }
        return placed
    }

    private func makeItem(_ media: Media, track: String, at: Double?, from: Double, length: Double?) throws -> (Item, String) {
        let trackEnd = project.tracks.first { $0.id == track }?.items.map(\.end).max() ?? 0
        let start = at.map { FilmEngine.frames($0, fps: fps) } ?? trackEnd
        let available = media.isImage ? Media.imageDefaultSeconds : max(0, media.durationSeconds - from)
        let seconds = min(length ?? available, media.isImage ? Media.imageMaximumSeconds : available)
        guard seconds > 0 else {
            throw FilmEngine.Failure(message: "\(media.fileName) is \(Self.clock(media.durationSeconds)) long: nothing left after \(Self.clock(from)).")
        }
        let sourceIn = media.isImage ? 0 : FilmEngine.frames(from, fps: media.fps)
        var duration = max(1, FilmEngine.frames(seconds, fps: fps))
        if !media.isImage {
            let room = Self.framesLeft(mediaFrames: media.frames, sourceIn: sourceIn, mediaFPS: media.fps.value, projectFPS: fps.value)
            guard room >= 1 else {
                throw FilmEngine.Failure(message: "\(media.fileName) is \(Self.clock(media.durationSeconds)) long: nothing left after \(Self.clock(from)).")
            }
            duration = min(duration, room)
        }
        let item = Item(id: "s\(UUID().uuidString.prefix(6).lowercased())", media: media.id, at: start,
                        duration: duration, sourceIn: sourceIn)
        return (item, "Placed \(media.fileName) at \(Self.clock(FilmEngine.seconds(start, fps: fps))), \(Self.clock(seconds))")
    }

    @discardableResult
    mutating func placeScenes(_ url: URL, probe: FilmEngine.Probe, spans: [(from: Double, length: Double)],
                              replacing: Bool) throws -> Int {
        let path = FilmEngine.storedPath(url)
        var ops: [EditOperation] = []
        let media: Media
        if let known = project.media.first(where: { $0.path == path && $0.kind == probe.kind }) {
            media = known
        } else {
            var n = project.media.count + 1
            while project.media.contains(where: { $0.id == "m\(n)" }) { n += 1 }
            media = FilmEngine.media(id: "m\(n)", url: url, probe: probe)
            ops.append(.addMedia(media))
        }
        let main = project.tracks.first { $0.id == "v1" }?.items ?? []
        if replacing { for it in main { ops.append(.delete(item: it.id, ripple: false)) } }
        var start = replacing ? 0 : (main.map(\.end).max() ?? 0)
        var placed = 0
        for span in spans {
            let sourceIn = FilmEngine.frames(span.from, fps: media.fps)
            let room = Self.framesLeft(mediaFrames: media.frames, sourceIn: sourceIn, mediaFPS: media.fps.value, projectFPS: fps.value)
            let duration = min(max(1, FilmEngine.frames(span.length, fps: fps)), room)
            guard duration >= 1 else { continue }
            let item = Item(id: "s\(UUID().uuidString.prefix(6).lowercased())", media: media.id, at: start, duration: duration, sourceIn: sourceIn)
            ops.append(.insert(track: "v1", item: item))
            start += duration
            placed += 1
        }
        guard placed > 0 else { throw FilmEngine.Failure(message: "No scene was long enough to place.") }
        try apply(.group(label: "Scenes", author: editAuthor, ops: ops),
                  "\(replacing && !main.isEmpty ? "Replaced the main track with" : "Placed") \(placed) scene\(placed == 1 ? "" : "s") of \(media.fileName)")
        return placed
    }

    nonisolated static func framesLeft(mediaFrames: Int, sourceIn: Int, mediaFPS: Double, projectFPS: Double) -> Int {
        guard mediaFPS > 0, projectFPS > 0 else { return 0 }
        let left = Double(mediaFrames - sourceIn) / mediaFPS * projectFPS
        return max(0, Int((left + 1e-6).rounded(.down)))
    }

    nonisolated static let captionStyles = ["bold-outline", "cinematic-serif", "keyword-sticker", "place-card", "hook-title", "chapter-card"]

    nonisolated static func captionHeight(_ position: String?, vertical: Bool) -> Double? {
        switch (position ?? "").lowercased() {
        case "top": 0.80
        case "middle", "center", "centre": 0.50
        case "bottom": vertical ? 0.26 : 0.12
        default: nil
        }
    }

    private func captionPatch(style: String?, position: String?, outline: Double?) throws -> [String: MediaProject.JSONValue] {
        var patch: [String: MediaProject.JSONValue] = [:]
        if let style {
            guard Self.captionStyles.contains(style) else {
                throw FilmEngine.Failure(message: "Caption styles: \(Self.captionStyles.joined(separator: ", ")).")
            }
            patch["textPreset"] = .string(style)
        }
        var look: [String: MediaProject.JSONValue] = [:]
        if let y = Self.captionHeight(position, vertical: size.height > size.width) { look["positionY"] = .number(y) }
        else if let position, !position.isEmpty { throw FilmEngine.Failure(message: "Position: top, middle or bottom.") }
        if let outline { look["strokeWidth"] = .number(max(0, min(12, outline))) }
        if !look.isEmpty { patch["textStyle"] = .object(look) }
        return patch
    }

    mutating func caption(_ text: String, at: Double, length: Double, style: String? = nil, position: String? = nil,
                          outline: Double? = nil) throws {
        let item = try captionItem(text, at: at, length: length, style: style, position: position, outline: outline)
        try apply(.insert(track: "t1", item: item), "Caption at \(Self.clock(at)): \(text.prefix(40))")
    }

    private func captionItem(_ text: String, at: Double, length: Double, style: String?, position: String?,
                             outline: Double?) throws -> Item {
        guard !text.isEmpty, length > 0 else { throw FilmEngine.Failure(message: "A caption needs text and a length.") }
        var item = Item(id: "c\(UUID().uuidString.prefix(6).lowercased())", at: FilmEngine.frames(at, fps: fps),
                        duration: max(1, FilmEngine.frames(length, fps: fps)))
        item.fields["text"] = .string(text)
        let vertical = size.height > size.width
        for (k, v) in try captionPatch(style: style, position: position ?? (vertical ? "bottom" : nil), outline: outline) {
            item.fields[k] = v
        }
        if vertical, !["hook-title", "chapter-card"].contains(style ?? ""), case .object(var look)? = item.fields["textStyle"] {
            look["size"] = .number(0.075)
            item.fields["textStyle"] = .object(look)
        }
        return item
    }

    mutating func restyle(_ shot: FilmEngine.Shot, style: String?, position: String?, outline: Double?) throws {
        guard shot.track == "t1" else { throw FilmEngine.Failure(message: "Only captions have a style: say \"caption 1\", \"caption 2\"…") }
        var patch = try captionPatch(style: style, position: position, outline: outline)
        guard !patch.isEmpty else { throw FilmEngine.Failure(message: "Say a `style`, a `position` or an `outline`.") }
        if case .object(let new)? = patch["textStyle"],
           let old = project.tracks.first(where: { $0.id == "t1" })?.items.first(where: { $0.id == shot.id })?.fields["textStyle"]?.object {
            patch["textStyle"] = .object(old.merging(new) { _, n in n })
        }
        try apply(.setProperties(item: shot.id, patch: patch), "Restyled \(reference(of: shot))")
    }

    mutating func trim(_ shot: FilmEngine.Shot, from: Double?, length: Double?) throws {
        let label = shot.number.map { "shot \($0)" } ?? shot.name
        var ops: [EditOperation] = []
        if let from, let mid = shot.media, let media = project.media.first(where: { $0.id == mid }) {
            ops.append(.slip(item: shot.id, sourceIn: FilmEngine.frames(from, fps: media.fps)))
        }
        if let length {
            guard length > 0 else { throw FilmEngine.Failure(message: "A length must be above zero.") }
            let end = FilmEngine.frames(shot.start + length, fps: fps)
            ops.append(.trim(item: shot.id, edge: .end, toFrame: end, ripple: shot.track == "v1"))
            if shot.track == "v1" {
                let oldEnd = FilmEngine.frames(shot.end, fps: fps)
                ops += captionFollowOps(from: oldEnd, delta: end - oldEnd)
            }
        }
        guard !ops.isEmpty else { throw FilmEngine.Failure(message: "Say a new start (from) or a new length.") }
        let change = length.map { $0 < shot.length ? "shortened by \(String(format: "%.1f", shot.length - $0)) s" : "lengthened to \(Self.clock($0))" } ?? "new start in its file"
        try apply(ops.count == 1 ? ops[0] : .group(label: "Trim", author: editAuthor, ops: ops), "Trimmed \(label), \(change)")
    }

    mutating func remove(_ shot: FilmEngine.Shot) throws {
        let op = EditOperation.delete(item: shot.id, ripple: shot.track == "v1")
        let a = FilmEngine.frames(shot.start, fps: fps), b = FilmEngine.frames(shot.end, fps: fps)
        let follow = shot.track == "v1" ? captionFollowOps(from: b, delta: a - b) : []
        try apply(follow.isEmpty ? op : .group(label: "Remove", author: editAuthor, ops: [op] + follow), "Removed \(shot.number.map { "shot \($0)" } ?? shot.name)")
    }

    mutating func move(_ shot: FilmEngine.Shot, to at: Double, track: String?) throws {
        let target = track ?? shot.track
        try apply(.move(item: shot.id, toTrack: target, atFrame: FilmEngine.frames(at, fps: fps)),
                  "Moved \(shot.number.map { "shot \($0)" } ?? shot.name) to \(Self.clock(at))")
    }

    mutating func volume(_ shot: FilmEngine.Shot, db: Double) throws {
        guard shot.trackKind != "text" else { throw FilmEngine.Failure(message: "A caption has no sound.") }
        try apply(.setProperties(item: shot.id, patch: ["volumeDb": .number(db)]),
                  "Volume of \(shot.number.map { "shot \($0)" } ?? "\(reference(of: shot)) (\(shot.name))") at \(String(format: "%+.0f", db)) dB")
    }

    mutating func cutSilences(_ silences: [FilmEngine.Silence], keep: Double) throws -> (count: Int, seconds: Double) {
        let ranges = Self.cutRanges(silences, keep: keep, length: length)
        guard !ranges.isEmpty else { return (0, 0) }
        let ops: [EditOperation] = ranges.reversed().map {
            .rippleDeleteRange(from: FilmEngine.frames($0.start, fps: fps), to: FilmEngine.frames($0.end, fps: fps),
                               tracks: nil, continuous: nil)
        }
        let removed = ranges.reduce(0) { $0 + $1.end - $1.start }
        try apply(.group(label: "Silences", author: editAuthor, ops: ops),
                  "Removed \(ranges.count) silence\(ranges.count == 1 ? "" : "s") (\(String(format: "%.1f", removed)) s)")
        return (ranges.count, removed)
    }

    /// A moment taken out of everything at once: picture, voice, subtitles. What comes after moves up.
    mutating func cut(from: Double, length: Double) throws {
        let a = max(0, FilmEngine.frames(from, fps: fps)), b = min(FilmEngine.frames(self.length, fps: fps), FilmEngine.frames(from + length, fps: fps))
        guard b > a else { throw FilmEngine.Failure(message: "There is nothing of the film at that moment.") }
        try apply(.rippleDeleteRange(from: a, to: b, tracks: nil, continuous: nil), "Cut \(Self.clock(from)) to \(Self.clock(FilmEngine.seconds(b, fps: fps)))")
    }

    nonisolated static func cutRanges(_ silences: [FilmEngine.Silence], keep: Double, length: Double) -> [(start: Double, end: Double)] {
        silences.compactMap { s in
            let a = max(0, s.start + keep), b = min(length, s.start + s.length - keep)
            return b - a >= 0.1 ? (a, b) : nil
        }
    }

    mutating func subtitles(_ segments: [VoiceSegment], style: String?, position: String?) throws -> Int {
        var ops: [EditOperation] = []
        let fps = project.fps
        let last = FilmEngine.frames(length, fps: fps)
        var previousEnd = 0
        for seg in segments.sorted(by: { $0.start < $1.start }) where seg.end > seg.start {
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let at = max(previousEnd, FilmEngine.frames(seg.start, fps: fps))
            let end = min(last, FilmEngine.frames(seg.end, fps: fps))
            guard !text.isEmpty, end > at else { continue }
            ops.append(.insert(track: "t1", item: try captionItem(text, at: FilmEngine.seconds(at, fps: fps),
                                                                   length: FilmEngine.seconds(end - at, fps: fps),
                                                                   style: style, position: position, outline: nil)))
            previousEnd = end
        }
        guard !ops.isEmpty else { return 0 }
        try apply(.group(label: "Subtitles", author: editAuthor, ops: ops), "Subtitles from the voice (\(ops.count) lines)")
        return ops.count
    }

    mutating func level(by gain: Double, track: String?, label: String) throws {
        let targets = shots.filter { s in
            s.trackKind != "text" && s.media != nil && (track == nil || s.track == track)
        }
        guard !targets.isEmpty else { throw FilmEngine.Failure(message: "No sound to level\(track.map { " on \($0)" } ?? "").") }
        let current = Dictionary(project.tracks.flatMap(\.items).map { ($0.id, $0.fields["volumeDb"]?.double ?? 0) }, uniquingKeysWith: { a, _ in a })
        let ops: [EditOperation] = targets.map { s in
            .setProperties(item: s.id, patch: ["volumeDb": .number(max(-60, min(24, (current[s.id] ?? 0) + gain)))])
        }
        try apply(.group(label: "Level", author: editAuthor, ops: ops), label)
    }

    mutating func undo() throws -> String? {
        guard let label = history.lastUndo?.label else { return nil }
        try history.undo()
        return label
    }

    mutating func redo() throws -> String? {
        guard let label = history.redoEntries.last?.label else { return nil }
        try history.redo()
        return label
    }

    var steps: [(label: String, date: Date?)] {
        history.undoEntries.reversed().map { ($0.label, $0.date) }
    }

    var authoredSteps: [(label: String, date: Date?, byUser: Bool)] {
        history.undoEntries.reversed().map { ($0.label, $0.date, $0.author == .user) }
    }

    mutating func undo(through index: Int) throws -> Int {
        var n = 0
        while n <= index, history.canUndo { try history.undo(); n += 1 }
        return n
    }
}
