import Foundation
import MediaProject

extension Film {
    var captionShots: [FilmEngine.Shot] { shots.filter { $0.track == "t1" }.sorted { $0.start < $1.start } }

    private func captionItem(_ id: String) -> Item? {
        project.tracks.first { $0.id == "t1" }?.items.first { $0.id == id }
    }

    func speakerID(of captionID: String) -> String? { captionItem(captionID)?.fields["speaker"]?.string }

    func speaker(_ id: String?) -> FilmSpeaker? { id.flatMap { i in speakers.first { $0.id == i } } }

    var speakerStats: [(speaker: FilmSpeaker, lines: Int, seconds: Double)] {
        let caps = captionShots
        return speakers.compactMap { s in
            let mine = caps.filter { speakerID(of: $0.id) == s.id }
            return mine.isEmpty ? nil : (s, mine.count, mine.reduce(0) { $0 + $1.length })
        }
    }

    var speakerSpans: [(start: Double, end: Double, color: String)] {
        captionShots.compactMap { c in speaker(speakerID(of: c.id)).map { (c.start, c.end, $0.color) } }
    }

    private func bareText(_ text: String, speaker: FilmSpeaker?) -> String {
        guard let s = speaker, text.hasPrefix(s.name + ": ") else { return text }
        return String(text.dropFirst(s.name.count + 2))
    }

    private func voicePatch(_ item: Item, to speaker: FilmSpeaker?) -> [String: MediaProject.JSONValue] {
        var patch: [String: MediaProject.JSONValue] = [:]
        if let speaker { patch["speaker"] = .string(speaker.id) }
        var look = item.fields["textStyle"]?.object ?? [:]
        if speakerOptions.colorCaptions, let speaker { look["fill"] = .string(speaker.color) } else { look.removeValue(forKey: "fill") }
        patch["textStyle"] = .object(look)
        let old = self.speaker(item.fields["speaker"]?.string)
        let bare = bareText(item.fields["text"]?.string ?? "", speaker: old)
        let shown = speakerOptions.nameOnScreen && speaker != nil ? "\(speaker!.name): \(bare)" : bare
        if shown != item.fields["text"]?.string { patch["text"] = .string(shown) }
        return patch
    }

    @discardableResult
    mutating func applySpeakers(_ labels: [String: Int], names: [String] = []) throws -> Int {
        let count = (labels.values.max() ?? -1) + 1
        guard count > 0 else { throw FilmEngine.Failure(message: "No voice was found in the captions.") }
        speakers = (0..<count).map { i in
            FilmSpeaker(id: "s\(i + 1)", name: i < names.count && !names[i].isEmpty ? names[i] : "Speaker \(i + 1)",
                           color: FilmSpeakers.palette[i % FilmSpeakers.palette.count])
        }
        let ops: [EditOperation] = captionShots.compactMap { c in
            guard let l = labels[c.id], let item = captionItem(c.id) else { return nil }
            return .setProperties(item: c.id, patch: voicePatch(item, to: speakers[l]))
        }
        guard !ops.isEmpty else { throw FilmEngine.Failure(message: "No caption to color.") }
        try history.apply(.group(label: "Speakers", author: editAuthor, ops: ops),
                          label: count == 1 ? "One voice in the captions" : "\(count) voices in the captions", author: editAuthor)
        return count
    }

    mutating func setSpeaker(_ captionID: String, to speakerID: String, following: Bool = false) throws {
        guard let target = speaker(speakerID), let first = captionShots.first(where: { $0.id == captionID }) else { return }
        let from = self.speakerID(of: captionID)
        let lines = following ? captionShots.filter { $0.start >= first.start && self.speakerID(of: $0.id) == from } : [first]
        let ops: [EditOperation] = lines.compactMap { c in captionItem(c.id).map { .setProperties(item: c.id, patch: voicePatch($0, to: target)) } }
        guard !ops.isEmpty else { return }
        let what = following && lines.count > 1 ? "\(lines.count) lines" : reference(of: first).capitalizedFirst
        try history.apply(ops.count == 1 ? ops[0] : .group(label: "Speaker", author: editAuthor, ops: ops),
                          label: "\(what) to \(target.name)", author: editAuthor)
    }

    mutating func addSpeaker() -> FilmSpeaker {
        var n = speakers.count + 1
        while speakers.contains(where: { $0.id == "s\(n)" }) { n += 1 }
        let s = FilmSpeaker(id: "s\(n)", name: "Speaker \(n)", color: FilmSpeakers.palette[(n - 1) % FilmSpeakers.palette.count])
        speakers.append(s)
        return s
    }

    mutating func renameSpeaker(_ id: String, _ name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = speakers.firstIndex(where: { $0.id == id }), speakers[i].name != clean else { return }
        let old = speakers[i]
        if speakerOptions.nameOnScreen {
            let ops: [EditOperation] = captionShots.compactMap { c in
                guard speakerID(of: c.id) == id, let item = captionItem(c.id), let t = item.fields["text"]?.string else { return nil }
                return .setProperties(item: c.id, patch: ["text": .string("\(clean): \(bareText(t, speaker: old))")])
            }
            if !ops.isEmpty { try history.apply(.group(label: "Rename", author: editAuthor, ops: ops), label: "\(old.name) renamed \(clean)", author: editAuthor) }
        }
        speakers[i].name = clean
    }

    mutating func recolorSpeaker(_ id: String, _ color: String) throws {
        guard let i = speakers.firstIndex(where: { $0.id == id }), speakers[i].color != color else { return }
        speakers[i].color = color
        guard speakerOptions.colorCaptions else { return }
        let ops: [EditOperation] = captionShots.compactMap { c in
            guard speakerID(of: c.id) == id, let item = captionItem(c.id) else { return nil }
            return .setProperties(item: c.id, patch: voicePatch(item, to: speakers[i]))
        }
        if !ops.isEmpty { try history.apply(.group(label: "Color", author: editAuthor, ops: ops), label: "\(speakers[i].name) in a new color", author: editAuthor) }
    }

    mutating func mergeSpeaker(_ from: String, into: String) throws {
        guard from != into, let target = speaker(into), let gone = speaker(from) else { return }
        let ops: [EditOperation] = captionShots.compactMap { c in
            guard speakerID(of: c.id) == from, let item = captionItem(c.id) else { return nil }
            return .setProperties(item: c.id, patch: voicePatch(item, to: target))
        }
        if !ops.isEmpty { try history.apply(.group(label: "Merge", author: editAuthor, ops: ops), label: "\(gone.name) merged into \(target.name)", author: editAuthor) }
    }

    mutating func setSpeakerOptions(_ options: FilmSpeakerOptions) throws {
        let before = speakerOptions
        guard options != before else { return }
        let ops: [EditOperation] = captionShots.compactMap { c in
            guard let item = captionItem(c.id), let s = speaker(item.fields["speaker"]?.string) else { return nil }
            var copy = self
            copy.speakerOptions = options
            let patch = copy.voicePatch(item, to: s)
            return Set(patch.keys) == ["speaker"] ? nil : .setProperties(item: c.id, patch: patch)
        }
        speakerOptions = options
        if before.colorCaptions != options.colorCaptions || before.nameOnScreen != options.nameOnScreen, !ops.isEmpty {
            let what = before.colorCaptions != options.colorCaptions
                ? (options.colorCaptions ? "Captions colored by speaker" : "Captions in one color")
                : (options.nameOnScreen ? "Names on screen" : "No names on screen")
            try history.apply(.group(label: "Speakers", author: editAuthor, ops: ops), label: what, author: editAuthor)
        }
    }

    var srtSegments: [VoiceSegment] {
        captionShots.map { c in
            let s = speaker(speakerID(of: c.id))
            let text = bareText(c.text ?? "", speaker: s)
            let named = speakerOptions.namesInSRT ? s.map { "\($0.name.uppercased()): \(text)" } ?? text : text
            return VoiceSegment(start: c.start, end: c.end, text: named)
        }
    }
}

extension Film {
    func detectSpeakers(count: Int? = nil) async throws -> [String: Int] {
        let caps = captionShots
        guard !caps.isEmpty else {
            throw FilmEngine.Failure(message: "There are no captions yet: voices are found line by line (add subtitles first).")
        }
        let hearing = try await FilmEngine.listen(project)
        var turns = FilmTiming.speech(silences: hearing.silences.map { ($0.start, $0.length) }, length: length)
        if turns.isEmpty { turns = caps.map { ($0.start, $0.end) } }
        turns = FilmSpeakers.windows(turns)
        let features = try await FilmEngine.voiceFeatures(project, ranges: turns)
        guard features.contains(where: { $0 != nil }) else {
            throw FilmEngine.Failure(message: "No voice loud and long enough to tell who speaks.")
        }
        let raw = FilmSpeakers.cluster(features, count: count)
        var out: [String: Int] = [:]
        for c in caps {
            out[c.id] = FilmSpeakers.label(start: c.start, end: c.end, turns: turns, labels: raw) ?? 0
        }
        return out
    }

    func speakerNamed(_ ref: String) -> FilmSpeaker? {
        let r = ref.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = Int(r.replacingOccurrences(of: "speaker", with: "").trimmingCharacters(in: .whitespaces)) {
            return speakers.first { $0.id == "s\(n)" }
        }
        return speakers.first { $0.name.lowercased() == r || $0.id == r }
    }
}
