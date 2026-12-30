import Foundation
import MediaProject
import NemekaKit

typealias JSONValue = NemekaKit.JSONValue
typealias Failure = FilmEngine.Failure

/// WHAT NEMEKA DOES WITH A FILM. It works by actions, checks its own cut (exact frames, loudness, silences, the exported file measured),
/// and the person sees the same film in the page.
public enum Editor {
    static let films = Films.shared

    public static func run() -> Never {
        Task.detached(priority: .background) { Preview.sweep() }
        Plugin.shared.start("video-editor", version: "1.0.0", tools: model + page)
    }

    // MARK: Around a call

    static func num(_ a: JSONValue, _ k: String) -> Double? { a[k]?.doubleValue.flatMap { $0.isFinite ? $0 : nil } }
    static func str(_ a: JSONValue, _ k: String) -> String? { a[k]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
    static var home: UUID { films.home(Call.current?.folder) }

    static func tool(_ name: String, _ text: String, _ fields: [String: JSONValue] = [:], needs: [String] = [], mark: Tool.Mark = .change,
                     run: @escaping @MainActor (JSONValue) async throws -> ToolResult) -> Tool {
        Tool(name, text, fields: fields, needs: needs, mark: mark) { a in
            do {
                var r = try await run(a)
                if let m = films.current(in: home) { r.text += films.handNotes(m.id) }
                return r
            } catch is CancellationError { return .failure("Stopped.") } catch {
                Log.info("\(name) refused: \(error.localizedDescription)")
                return .failure("The film did not change: \(error.localizedDescription)")
            }
        }
    }

    static func now() throws -> Film {
        guard let m = films.current(in: home) else { throw Failure(message: "There is no film in this conversation yet. Place a file with add_to_film: the film starts by itself.") }
        return m
    }

    static func card(_ m: Film, _ step: String, _ detail: String = "") -> Card {
        Card(key: m.id.uuidString, title: m.name, detail: "\(m.isAudioOnly ? "Sound" : shape(m)), \(Film.clock(m.length))", step: step, stepDetail: detail)
    }

    static func shape(_ m: Film) -> String {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let (w, h) = m.size, g = max(1, gcd(w, h))
        return w / g > 32 || h / g > 32 ? "\(w) × \(h)" : "\(w / g):\(h / g)"
    }

    static func done(_ id: UUID, _ text: String, pictures: [Picture] = []) -> ToolResult {
        guard let m = films.film(id) else { return .failure("This film is gone.") }
        return ToolResult(text: text, pictures: pictures, card: card(m, m.steps.first { $0.label != Film.musicFollowed }?.label ?? "Started"))
    }

    static func shot(_ a: JSONValue, in m: Film) throws -> FilmEngine.Shot {
        let track = str(a, "track")
        guard let ref = str(a, "shot") ?? a["shot"]?.intValue.map(String.init) ?? track else { throw Failure(message: "Say which shot (`shot`: \"3\" for the third picture, \"music 1\", \"caption 2\").") }
        if let s = m.shot(ref, track: track) { return s }
        let n = m.shots.compactMap(\.number).max() ?? 0, others = m.shots.filter { $0.number == nil }.map { m.reference(of: $0) }
        throw Failure(message: "There is no shot \(ref). The film has \(n) shot\(n == 1 ? "" : "s")" + (others.isEmpty ? "." : "; the other references are \(others.joined(separator: ", "))."))
    }

    // MARK: The files

    /// The file meant, copied into the folder of the plugin (at once, and no space taken, on the same disk): the film never loses it.
    static func bring(_ said: String) throws -> URL {
        let from = try find(said), fm = FileManager.default, files = Folder.data.appending(path: "files")
        if from.standardizedFileURL.path.hasPrefix(Folder.data.standardizedFileURL.path + "/") { return from.standardizedFileURL }
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        func same(_ a: URL, _ b: URL) -> Bool {
            guard let x = try? fm.attributesOfItem(atPath: a.path), let y = try? fm.attributesOfItem(atPath: b.path) else { return false }
            return x[.size] as? Int == y[.size] as? Int && x[.modificationDate] as? Date == y[.modificationDate] as? Date
        }
        let stem = from.deletingPathExtension().lastPathComponent, ext = from.pathExtension
        for n in 1... {
            let to = files.appending(path: n == 1 ? from.lastPathComponent : "\(stem) \(n).\(ext)")
            if same(from, to) { return to }
            if !fm.fileExists(atPath: to.path) { try fm.copyItem(at: from, to: to); return to }
        }
        return from
    }

    /// As the model or the person said it: a full path, a name in the folder of the conversation, or a file already in a film.
    static func find(_ said: String) throws -> URL {
        let fm = FileManager.default, folder = Call.current?.folder.map { URL(fileURLWithPath: $0) }, files = Folder.data.appending(path: "files")
        let exact = said.hasPrefix("/") ? [URL(fileURLWithPath: said)] : [folder, Folder.data, files].compactMap { $0?.appending(path: said) }
        if let f = exact.first(where: { fm.isReadableFile(atPath: $0.path) }) { return f }
        // Typed or dictated from memory: accents, capitals, dashes and spaces do not count, when only one file looks like it.
        let name = (said as NSString).lastPathComponent
        for place in [folder, files].compactMap({ $0 }) {
            if let near = closest(to: name, among: (try? fm.contentsOfDirectory(atPath: place.path)) ?? []) { return place.appending(path: near) }
        }
        let there = folder.map { ((try? fm.contentsOfDirectory(atPath: $0.path)) ?? []).filter { media.contains(($0 as NSString).pathExtension.lowercased()) }.sorted().prefix(12) } ?? []
        throw Failure(message: "There is no “\(name)” this plugin can open. It reads the folder of the conversation and the files the user gives. " + (there.isEmpty ? "There is no video or sound in the folder." : "There: \(there.joined(separator: ", "))."))
    }

    nonisolated static let media: Set<String> = FilmEngine.imageTypes.union(["mov", "mp4", "m4v", "mp3", "m4a", "wav", "aif", "aiff", "caf", "aac", "flac"])

    nonisolated static func closest(to wanted: String, among names: [String]) -> String? {
        func key(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).precomposedStringWithCanonicalMapping.filter { $0.isLetter || $0.isNumber } }
        let visible = names.filter { !$0.hasPrefix(".") }, w = key(wanted)
        guard !w.isEmpty else { return nil }
        let same = visible.filter { key($0) == w }
        if !same.isEmpty { return same.count == 1 ? same[0] : nil }
        let stem = key((wanted as NSString).deletingPathExtension)
        let near = visible.filter { media.contains(($0 as NSString).pathExtension.lowercased()) && key(($0 as NSString).deletingPathExtension) == stem }
        return near.count == 1 ? near[0] : nil
    }

    // MARK: Actions the model and the page share

    /// A film in the shape of its first picture, when none was started.
    static func started(for probe: FilmEngine.Probe, name: String) throws -> Film {
        if let m = films.current(in: home) { return m }
        var w = probe.width ?? 1080, h = probe.height ?? 1920
        let k = min(1, 3840 / Double(max(w, h)))
        w = max(16, Int(Double(w) * k / 2) * 2); h = max(16, Int(Double(h) * k / 2) * 2)
        return try films.create(name, in: home, width: w, height: h)
    }

    static func add(_ said: String, track: String?, at: Double?, from: Double = 0, length: Double? = nil, db: Double? = nil, by author: Author) async throws -> (film: Film, text: String) {
        let url = try bring(said), probe = try await FilmEngine.probe(url)
        let on = Film.track(named: track, kind: probe.kind)
        if probe.kind == "audio", on.hasPrefix("v") { throw Failure(message: "\(url.lastPathComponent) is sound only: put it on voice, music or sound.") }
        if let db, !(-60...12).contains(db) { throw Failure(message: "Say `db` between -60 and 12.") }
        let m = try started(for: probe, name: url.deletingPathExtension().lastPathComponent)
        let shot = try films.change(m.id, by: author) { try $0.addAndPlace(url, probe: probe, asSound: on.hasPrefix("a"), track: on, at: at, from: from, length: length, db: db) }
        let after = films.film(m.id) ?? m
        let which = shot.number.map { "Shot \($0)" } ?? "\(Film.spokenTrack(on).capitalizedFirst) (refer to it as \"\(after.reference(of: shot))\")"
        return (after, "\(which): \(url.lastPathComponent)\(probe.kind == "image" ? "" : " (file \(Film.clock(probe.seconds)))") from \(Film.clock(shot.start)) to \(Film.clock(shot.end)). The film is \(Film.clock(after.length)) long, \(after.size.width)x\(after.size.height).")
    }

    static func silences(_ id: UUID, minimum: Double, threshold: Double, keep: Double, by author: Author) async throws -> String {
        guard let m = films.film(id), m.length > 0 else { throw Failure(message: "The film is empty.") }
        let found = try await FilmEngine.silences(of: m.project, threshold: threshold, minimum: minimum)
        guard films.film(id)?.revision == m.revision else { throw Failure(message: "The film changed while it was listened to. Try again.") }
        guard !found.isEmpty else { return "No silence longer than \(String(format: "%.1f", minimum)) s: nothing removed." }
        let cut = try films.change(id, by: author) { try $0.cutSilences(found, keep: keep) }
        guard cut.count > 0 else { return "No silence long enough: nothing removed." }
        return "Removed \(cut.count) silence\(cut.count == 1 ? "" : "s"), \(String(format: "%.1f", cut.seconds)) s in all. \(Film.clock(m.length)) became \(Film.clock(films.film(id)?.length ?? 0)). One step to undo."
    }

    /// What is said in the film, written by the dictation the person chose in Nemeka.
    static func heard(_ m: Film) async throws -> (lines: [VoiceSegment], text: String, timed: Bool) {
        let name = "heard-\(UUID().uuidString).wav", caf = Preview.folder.appending(path: name + ".caf"), wav = Preview.folder.appending(path: name)
        try FileManager.default.createDirectory(at: Preview.folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caf); try? FileManager.default.removeItem(at: wav) }
        Call.say("Listening to the film…")
        try await FilmEngine.voiceFile(m.project, through: caf, to: wav)
        Call.say("Writing what is said…")
        let r = try await Plugin.shared.written(".cache/" + name)
        let lines = r.lines.map { VoiceSegment(start: $0.start, end: $0.end, text: $0.text) }
        if !lines.isEmpty || r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (lines, r.text, true) }
        // This dictation gives no times: the sentences are laid on the voice, as measured.
        let h = try await FilmEngine.listen(m.project)
        return (FilmTiming.timed(r.text, speech: FilmTiming.speech(silences: h.silences.map { ($0.start, $0.length) }, length: m.length)), r.text, false)
    }

    static func subtitles(_ id: UUID, style: String?, position: String?, replace: Bool, by author: Author) async throws -> String {
        guard let m = films.film(id), m.length > 0 else { throw Failure(message: "The film is empty.") }
        let old = m.captionShots
        if !old.isEmpty, !replace { throw Failure(message: "There are already \(old.count) subtitles. Ask with `replace: true` to write them again.") }
        let h = try await heard(m)
        guard !h.lines.isEmpty else { throw Failure(message: "No words were heard in the film.") }
        guard films.film(id)?.revision == m.revision else { throw Failure(message: "The film changed while it was listened to. Try again.") }
        let n = try films.change(id, by: author) { f in
            if !old.isEmpty { try f.edit(.group(label: "Old subtitles", author: f.editAuthor, ops: old.map { .delete(item: $0.id, ripple: false) }), "Old subtitles out") }
            f.heard = h.lines
            return try f.subtitles(h.lines, style: style, position: position)
        }
        return "\(n) subtitle\(n == 1 ? "" : "s") added\(h.timed ? "" : ", timed on the voice itself: this dictation gives no times, so look at them").\n" + h.lines.prefix(30).map { "\(Film.clock($0.start)) \($0.text)" }.joined(separator: "\n")
    }

    static func speakers(_ id: UUID, count: Int?, by author: Author) async throws -> String {
        guard let m = films.film(id) else { throw Failure(message: "This film is gone.") }
        Call.say("Listening to who speaks…")
        let labels = try await m.detectSpeakers(count: count.map { min(FilmSpeakers.maxSpeakers, max(1, $0)) })
        let n = try films.change(id, by: author) { f in try f.applySpeakers(labels.filter { l in f.captionShots.contains { $0.id == l.key } }) }
        guard n > 1, let after = films.film(id) else { return "One voice says every line: the subtitles stay in one colour." }
        var text = "\(n) voices found, the subtitles are coloured by who speaks (one step to undo):"
        for st in after.speakerStats {
            let lines = after.captionShots.filter { after.speakerID(of: $0.id) == st.speaker.id }
            text += "\nSpeaker \(st.speaker.id.dropFirst()) (\(st.speaker.name)): \(st.lines) line(s), \(Film.clock(st.seconds)) of speech. First lines: " + lines.prefix(3).map { "\(Film.clock($0.start)) \"\($0.text ?? "")\"" }.joined(separator: " / ")
        }
        return text + "\nName them only with a name actually said in these lines, or a role the lines make plain (who asks: Interviewer; who answers: Guest). Never a word of the topic."
    }

    static func reverse(_ id: UUID, _ clip: String, by author: Author) async throws {
        guard let m = films.film(id) else { throw Failure(message: "This film is gone.") }
        if m.isReversed(clip) { return try films.change(id, by: author) { try $0.reverse(clip, rendered: nil, probe: nil) } }
        guard let s = m.reverseSource(of: clip) else { throw Failure(message: "Only a video shot that is not frozen can be reversed.") }
        Call.say("Turning the shot around…")
        let out = try await FilmEngine.reversed(source: s.url, range: s.range, fps: s.fps)
        try films.change(id, by: author) { try $0.reverse(clip, rendered: out.url, probe: out.probe) }
    }

    /// Rendered, then measured on the file itself.
    static func export(_ id: UUID, name: String?, to folder: URL) async throws -> (url: URL, text: String) {
        guard let m = films.film(id), m.length > 0 else { throw Failure(message: "The film is empty.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = freeName(name ?? m.name, ext: m.isAudioOnly ? "m4a" : "mp4", in: folder)
        let r = m.isAudioOnly ? try await FilmEngine.exportAudioOnly(m.project, to: out) : try await FilmEngine.export(m.project, to: out) { p in
            Task { await Call.say("Exporting, \(Int(p * 100)) %") }
        }
        Call.say("Checking the file…")
        let h = try? await FilmEngine.hearing(ofFile: out)
        let planned = abs(r.seconds - m.length) < 0.1
        try films.change(id) { f in
            f.lastExport = out.path
            f.measures = FilmMeasures(file: out.path, length: r.seconds, planned: m.length, bytes: r.bytes, lufs: h?.lufs, longestSilence: h?.longestSilence, measured: .now)
            if let h { f.sound = FilmSound(lufs: h.lufs, peakDb: h.peakDb, voiceLUFS: f.sound?.voiceLUFS, musicLUFS: f.sound?.musicLUFS, longestSilence: h.longestSilence, measured: .now) }
            f.checks.removeAll { $0.text == "Exported length equals the plan" }
            f.checks.append(FilmCheck(text: "Exported length equals the plan", state: planned ? .passed : .open))
        }
        var text = "Exported \(out.path): \(String(format: "%.1f", r.seconds)) s\(planned ? ", as planned" : String(format: ", NOT the planned %.1f s", m.length)), \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file))"
        if let l = h?.lufs { text += String(format: ", %.0f LUFS", l) }
        if let s = h?.longestSilence, s > 0 { text += String(format: ", longest silence %.1f s", s) }
        // A sound shows no subtitles: they go beside it.
        let lines = m.srtSegments.filter { !$0.text.isEmpty }
        if m.isAudioOnly, !lines.isEmpty {
            let srt = freeName(out.deletingPathExtension().lastPathComponent, ext: "srt", in: folder)
            try Data(Subtitles.srt(lines).utf8).write(to: srt, options: .withoutOverwriting)
            text += ". Subtitles beside it: \(srt.path)"
        }
        return (out, text + ".")
    }

    nonisolated static func freeName(_ base: String, ext: String, in folder: URL) -> URL {
        var clean = base.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        for known in ["mp4", "mov", "m4a", "m4v", "wav", "mp3", "aac", ext] where clean.lowercased().hasSuffix("." + known) { clean = String(clean.dropLast(known.count + 1)) }
        return (1...).lazy.map { folder.appending(path: $0 == 1 ? "\(clean).\(ext)" : "\(clean) \($0).\(ext)") }.first { !FileManager.default.fileExists(atPath: $0.path) }!
    }

    nonisolated static func evenTimes(length: Double, count: Int = 8) -> [Double] {
        guard length > 0, count > 0 else { return [] }
        return (0..<count).map { (Double($0) + 0.5) * length / Double(count) }
    }

    static func describe(_ m: Film) -> String {
        var lines = ["“\(m.name)”, \(m.size.width)x\(m.size.height), \(Film.clock(m.length)) long."]
        for s in m.shots where s.number != nil {
            lines.append("Shot \(s.number!): \(s.name), \(Film.clock(s.start)) to \(Film.clock(s.end)) (\(String(format: "%.1f", s.length)) s, from \(Film.clock(s.sourceStart)) in the file).")
        }
        if m.shots.isEmpty { lines.append("Nothing in it yet.") }
        for s in m.shots.sorted(by: { ($0.track, $0.start) < ($1.track, $1.start) }) where s.number == nil {
            let who = m.speaker(m.speakerID(of: s.id)).map { ", said by \($0.name)" } ?? ""
            lines.append("\(m.reference(of: s).capitalizedFirst): \(s.text.map { "\"\($0.prefix(60))\"" } ?? s.name), \(Film.clock(s.start)) to \(Film.clock(s.end))\(who).")
        }
        let versions = films.versions(of: m)
        if versions.count > 1 {
            lines.append("Versions: " + versions.map { "\($0.letter ?? "?")\($0.id == m.id ? " (the one you edit)" : "")\($0.kept == true ? " (kept)" : "")\($0.versionNote.map { ", \($0)" } ?? "")" }.joined(separator: "; ") + ".")
        }
        let steps = m.steps.prefix(6).map(\.label)
        if !steps.isEmpty { lines.append("Changes, newest first: " + steps.joined(separator: "; ") + ".") }
        if !m.checks.isEmpty { lines.append("Checks: " + m.checks.map { "\($0.text) (\($0.state.rawValue))" }.joined(separator: "; ") + ".") }
        if let e = m.lastExport { lines.append("Last export: \(e).") }
        let others = films.films(in: home).filter { $0.id != m.id && ($0.family == nil || $0.family != m.family) }.map(\.name)
        if !others.isEmpty { lines.append("Other films here: \(others.joined(separator: ", ")).") }
        return lines.joined(separator: "\n")
    }

    // MARK: The tools

    static let number: JSONValue = ["type": "number"], text: JSONValue = ["type": "string"], yes: JSONValue = ["type": "boolean"]
    static func one(_ of: [String], _ about: String = "") -> JSONValue { ["type": "string", "enum": .array(of.map(JSONValue.string)), "description": .string(about)] }
    static func said(_ about: String, _ type: String = "string") -> JSONValue { ["type": .string(type), "description": .string(about)] }
    static let which = said("\"3\" for the third picture; \"music 1\", \"voice 1\", \"caption 2\" for the others")

    static var model: [Tool] { [
        tool("show_film", "The film of this conversation: its shots, music, voice and subtitles with their references, its last changes and checks.", mark: .look) { _ in .ok(describe(try now())) },

        tool("start_film", "Start another film, or one in a given size. Not needed for a first film: add_to_film starts it in the size of the first video.",
             ["name": text, "width": said("1080 for a vertical video", "integer"), "height": said("1920 for a vertical video", "integer")], needs: ["name"]) { a in
            let w = a["width"]?.intValue ?? 1080, h = a["height"]?.intValue ?? 1920
            guard (16...7680).contains(w), (16...7680).contains(h) else { throw Failure(message: "Width and height go from 16 to 7680.") }
            let m = try films.create(str(a, "name") ?? "Film", in: home, width: w, height: h)
            return done(m.id, "“\(m.name)” started, \(w)x\(h). Add files with add_to_film.")
        },

        tool("add_to_film", "Place a video, an image or a sound in the film. Pictures follow each other; a sound goes under them.",
             ["path": said("the file: a name in the folder of the conversation, or a full path"), "track": one(["main", "overlay", "voice", "music", "sound"], "main for pictures and voice for sound when omitted. A video on voice, music or sound brings its sound only"),
              "at": said("where in the film, in seconds; at the end when omitted", "number"), "from": said("start in the file, in seconds", "number"),
              "length": said("in seconds; the rest of the file when omitted", "number"), "db": said("its volume, e.g. -18 for music under a voice", "number")], needs: ["path"]) { a in
            guard let path = str(a, "path") else { throw Failure(message: "Say which file (`path`).") }
            let r = try await add(path, track: str(a, "track"), at: num(a, "at"), from: num(a, "from") ?? 0, length: num(a, "length"), db: num(a, "db"), by: .model)
            return done(r.film.id, r.text)
        },

        tool("edit_film", """
            One change to a shot, a sound or a subtitle. trim: new `length` and/or `from` in its file. remove. cut: take the moment from `at`, `length` seconds long, out of everything (picture, voice, subtitles): the way to remove a sentence. move: `at` (0 puts a shot first), and `track` to change track. split: cut it in two at `at`. duplicate. \
            speed: `speed` (0.5 is half). volume: `db`. fade: `fadeIn`, `fadeOut` in seconds, picture and sound. reverse: play it backwards. freeze: hold the picture at `at`. \
            detach: its sound becomes its own piece. replace: with the file `path`. crop: keep the area `x`, `y`, `w`, `h` (fractions of what is seen now, top left origin) of `shot`, or of every shot without `shot`; `clear: true` gives the whole picture back. \
            silences: take out every silence longer than `length` (1 s). level: bring the loudness to `lufs` (-16 for a voice), of everything or of `track`. duck: the music goes down under the voice (`on`). check: write down a check (`text`, `state`, `at`). undo, redo.
            """,
             ["action": one(["trim", "remove", "cut", "move", "split", "duplicate", "speed", "volume", "fade", "reverse", "freeze", "detach", "replace", "crop", "silences", "level", "duck", "check", "undo", "redo"]),
              "shot": which, "track": text, "at": number, "from": number, "length": number, "speed": number, "db": number, "fadeIn": number, "fadeOut": number, "path": text,
              "x": number, "y": number, "w": number, "h": number, "whole": said("the crop is given on the original picture", "boolean"), "resize": said("the film takes the size of the crop", "boolean"), "clear": yes,
              "keep": said("silence kept on each side, 0.25 s", "number"), "lufs": number, "on": yes, "text": text, "state": one(["passed", "fixed", "open"])], needs: ["action"], run: edit),

        tool("subtitle_film", """
            Subtitles. from_voice: write what is said in the film, one line per phrase, timed (`replace: true` to do it again). add: one line (`text`, `at`, `length`). \
            style: change `shot` (\"caption 2\"), or every line without `shot`: `style`, `position`, `size`, `text`. who: find who says each line, by the sound of the voices, and colour them (`count` to force the number of voices). \
            name: call a voice `name` (`speaker`: \"1\"), or give a line (`shot`) to another voice.
            """,
             ["action": one(["from_voice", "add", "style", "who", "name"]), "shot": which, "text": text, "at": number, "length": number,
              "style": one(Film.captionStyles), "position": one(["top", "middle", "bottom"]), "size": one(["S", "M", "L"]), "outline": number, "count": said("", "integer"), "speaker": text, "name": text, "replace": yes], run: subtitle),

        tool("find_scenes", """
            Find where the picture of a video really changes (a new theme, a new colour, a new screen), and the area that changes, which is usually the subject. \
            With `add: true` each scene becomes a shot and every shot is cropped to that area: measured on the video, keep it. The way to cut one thing out of a screen recording.
            """, ["path": text, "shot": which, "add": yes, "replace": said("start the pictures over", "boolean")], run: scenes),

        tool("film_versions", "Versions of the same film, side by side in the page. new: copy the film as it is into the next letter (`text`: what will differ, in a few words), then edit that one. choose: work on `name` (a letter, or another film of this conversation). keep: the user chose `name`.",
             ["action": one(["new", "choose", "keep"]), "name": text, "text": text], needs: ["action"]) { a in
            let m = try now()
            switch str(a, "action") {
            case "new":
                guard m.length > 0 else { throw Failure(message: "The film is empty: there is nothing to make another version of.") }
                let b = try films.makeVersion(of: m, note: str(a, "text"), in: home)
                return done(b.id, "Version \(b.letter ?? "B") is a copy of version \(m.letter ?? "A") and is now the film you edit; \(m.letter ?? "A") stays as it is. Make it different, then tell the user they can compare them in the page.")
            case "choose", "keep":
                let want = (str(a, "name") ?? "").lowercased(), all = films.versions(of: m)
                guard let pick = all.first(where: { $0.letter?.lowercased() == want }) ?? films.films(in: home).last(where: { $0.name.lowercased() == want }) else {
                    throw Failure(message: "Say which one (`name`): \((all.compactMap(\.letter) + films.films(in: home).map(\.name)).joined(separator: ", ")).")
                }
                if str(a, "action") == "keep" { films.keep(pick, in: home); return done(pick.id, "“\(pick.name)” is the one kept. The others stay in the page.") }
                films.show(pick.id, in: home)
                return .ok(describe(pick))
            default: throw Failure(message: "The action is new, choose or keep.")
            }
        },

        tool("look_at_film", "See the exact frames of the film, on one sheet with their times: eight evenly spaced, or at `times`. Black frames are told. Always look before telling the user it is done.",
             ["times": ["type": "array", "items": number, "description": "in seconds, twelve at most"]], mark: .look, run: look),

        tool("listen_to_film", "Measure the sound: loudness, peak, silences, the music against the voice. `transcribe: true` also writes what is said, with times.", ["transcribe": yes], mark: .look, run: listen),

        tool("export_film", "Make the final file in the folder of the conversation, then measure it. mp4, or m4a when there is no picture.", ["name": said("the name of the file")]) { a in
            let m = try now()
            let folder = Call.current?.folder.map { URL(fileURLWithPath: $0) } ?? Folder.data.appending(path: "exports")
            let r = try await export(m.id, name: str(a, "name"), to: folder)
            var pictures: [Picture] = []
            if !m.isAudioOnly, let d = try? await FilmEngine.stills(m.project, at: [m.length * 0.4], maxSide: 640).values.first { pictures = [Picture(data: d)] }
            return ToolResult(text: r.text, pictures: pictures, card: card(m, "Exported", r.url.lastPathComponent))
        },
    ] }

    // MARK: Their work

    static func edit(_ a: JSONValue) async throws -> ToolResult {
        let m = try now(), id = m.id, action = str(a, "action") ?? ""
        func apply(_ body: (inout Film) throws -> Void) throws -> ToolResult {
            try films.change(id, body)
            let f = films.film(id) ?? m, made = f.steps.prefix(max(1, f.history.undoEntries.count - m.history.undoEntries.count)).map(\.label).reversed()
            return done(id, "\(made.joined(separator: ", then ")). The film is \(Film.clock(f.length)) long.")
        }
        func need(_ k: String, _ why: String) throws -> Double { guard let v = num(a, k) else { throw Failure(message: why) }; return v }
        switch action {
        case "trim": let s = try shot(a, in: m); return try apply { try $0.trim(s, from: num(a, "from"), length: num(a, "length")) }
        case "remove":
            let s = try shot(a, in: m)
            var r = try apply { try $0.remove(s) }
            if s.text != nil { r.text += " Only the words on the screen are gone: the voice still says them. To take them out of the film too, cut from \(String(format: "%.2f", s.start)), \(String(format: "%.2f", s.length)) s long." }
            return r
        case "cut":
            let at = try need("at", "Say from when (`at`), in seconds of the film."), length = try need("length", "Say how many seconds (`length`).")
            return try apply { try $0.cut(from: at, length: length) }
        case "move":
            let s = try shot(["shot": a["shot"] ?? .null], in: m), at = try need("at", "Say where (`at`, in seconds).")
            // The pictures follow each other: to move one is to give it another place in the order.
            if s.track == "v1", str(a, "track").map({ Film.track(named: $0, kind: s.trackKind) == "v1" }) ?? true {
                return try apply { try $0.place(s.id, at: at) }
            }
            return try apply { try $0.move(s, to: at, track: str(a, "track").map { Film.track(named: $0, kind: s.trackKind) }) }
        case "split": let s = try shot(a, in: m), at = try need("at", "Say where to cut (`at`, in seconds of the film)."); return try apply { try $0.split(s.id, at: at) }
        case "duplicate": let s = try shot(a, in: m); return try apply { try $0.duplicate(s.id) }
        case "speed":
            let s = try shot(a, in: m), v = try need("speed", "Say `speed`: 0.5 is half, 2 is twice.")
            guard (0.1...10).contains(v) else { throw Failure(message: "The speed goes from 0.1 to 10.") }
            return try apply { try $0.setSpeed(s.id, v) }
        case "volume":
            let db = try need("db", "Say `db` between -60 and 12.")
            guard (-60...12).contains(db) else { throw Failure(message: "Say `db` between -60 and 12.") }
            let s = try shot(a, in: m)
            return try apply { try $0.volume(s, db: db) }
        case "fade":
            let s = try shot(a, in: m), i = num(a, "fadeIn"), o = num(a, "fadeOut")
            guard i != nil || o != nil else { throw Failure(message: "Say `fadeIn` and/or `fadeOut`, in seconds (0 removes a fade).") }
            return try apply { try $0.setFades(s.id, fadeIn: i.map { min(10, max(0, $0)) }, fadeOut: o.map { min(10, max(0, $0)) }) }
        case "reverse": let s = try shot(a, in: m); try await reverse(id, s.id, by: .model); return done(id, (films.film(id)?.steps.first?.label ?? "Reversed") + ".")
        case "freeze": let s = try shot(a, in: m); return try apply { try $0.freeze(s.id, at: num(a, "at")) }
        case "detach": let s = try shot(a, in: m); return try apply { try $0.detachSound(s.id) }
        case "replace":
            let s = try shot(a, in: m)
            guard let path = str(a, "path") else { throw Failure(message: "Say which file (`path`).") }
            let url = try bring(path), probe = try await FilmEngine.probe(url)
            return try apply { try $0.replaceSource(s.id, with: url, probe: probe) }
        case "crop":
            let alone = a["shot"] != nil && a["shot"] != .null
            let ids = alone ? [try shot(a, in: m).id] : m.shots.filter { $0.number != nil && $0.trackKind == "video" }.map(\.id)
            guard let first = ids.first else { throw Failure(message: "There is no picture to crop yet.") }
            if a["clear"]?.boolValue == true { return try apply { _ = try $0.crop(ids, box: nil, resize: false) } }
            guard let x = num(a, "x"), let y = num(a, "y"), let w = num(a, "w"), let h = num(a, "h") else { throw Failure(message: "Say the area to keep: `x`, `y`, `w`, `h`, as fractions of the picture, top left origin. find_scenes finds the area that changes.") }
            // Read in what is seen now: on a shot already cropped, “5 % off the top” means the top of the crop.
            guard let asked = Film.CropBox(x: x, y: y, w: w, h: h).clamped,
                  let box = Film.compose(asked, inside: a["whole"]?.boolValue == true ? nil : m.currentCrop(of: first)).clamped else { throw Failure(message: "That area is outside the picture or too small: fractions between 0 and 1.") }
            let said = try films.change(id) { try $0.crop(ids, box: box, resize: a["resize"]?.boolValue ?? !alone) }
            return done(id, said + String(format: ". Kept, on the whole original picture: x %.3f, y %.3f, w %.3f, h %.3f. Look at it. A thin band of the surroundings at an edge is fixed by cropping again in what you see (5 %% off the top is x 0, y 0.05, w 1, h 0.95), never by clearing.", box.x, box.y, box.w, box.h))
        case "silences":
            return done(id, try await silences(id, minimum: max(0.3, num(a, "length") ?? 1), threshold: min(-20, max(-80, num(a, "db") ?? -45)), keep: min(1, max(0, num(a, "keep") ?? 0.25)), by: .model))
        case "level":
            let target = min(-8, max(-30, num(a, "lufs") ?? -16)), track = str(a, "track").flatMap(Film.knownTrack), on = track.map(Film.spokenTrack) ?? "the mix"
            guard let now = try await track == nil ? FilmEngine.listen(m.project).lufs : FilmEngine.soloLUFS(m.project, track: track!) else { throw Failure(message: "Nothing loud enough to measure on \(on).") }
            let gain = target - now
            guard abs(gain) >= 0.5 else { return .ok(String(format: "Already at %.0f LUFS: nothing changed.", now)) }
            return try apply { try $0.level(by: gain, track: track, label: String(format: "Levelled %@ to %.0f LUFS (%+.1f dB)", on, target, gain)) }
        case "duck": return try apply { try $0.setDucking(a["on"]?.boolValue ?? true) }
        case "check":
            guard let what = str(a, "text") else { throw Failure(message: "A check needs `text`.") }
            try films.change(id) { f in
                f.checks.removeAll { $0.text.lowercased() == what.lowercased() }
                f.checks.append(FilmCheck(text: what, state: FilmCheck.State(rawValue: str(a, "state") ?? "") ?? .passed, at: num(a, "at")))
            }
            return .ok("Written.")
        case "undo", "redo":
            let labels = try films.undo(id, by: .model, redo: action == "redo")
            guard let l = labels.first, let f = films.film(id) else { return .ok("Nothing to \(action).") }
            return done(id, "\(action == "redo" ? "Redone" : "Undone"): \(l). The film is \(Film.clock(f.length)) long.")
        default: throw Failure(message: "There is no action “\(action)”.")
        }
    }

    static func subtitle(_ a: JSONValue) async throws -> ToolResult {
        let m = try now(), id = m.id
        switch str(a, "action") ?? (str(a, "text") == nil ? "from_voice" : "add") {
        case "from_voice": return done(id, try await subtitles(id, style: str(a, "style"), position: str(a, "position"), replace: a["replace"]?.boolValue ?? false, by: .model))
        case "add":
            guard let words = str(a, "text"), let at = num(a, "at"), let length = num(a, "length") else { throw Failure(message: "A subtitle needs `text`, `at` and `length`.") }
            try films.change(id) { try $0.caption(words, at: at, length: length, style: str(a, "style"), position: str(a, "position"), outline: num(a, "outline")) }
            let f = films.film(id) ?? m, line = f.captionShots.first { abs($0.start - at) < 0.05 }
            return done(id, "Added at \(Film.clock(at))\(line.map { " (refer to it as \"\(f.reference(of: $0))\")" } ?? "").")
        case "style":
            let some = a["shot"] != nil && a["shot"] != .null ? [try shot(a, in: m)] : m.captionShots
            guard !some.isEmpty else { throw Failure(message: "There are no subtitles yet.") }
            if some.count > 1, str(a, "text") != nil { throw Failure(message: "Say which line gets these words (`shot`).") }
            try films.change(id) { f in
                for s in some {
                    if str(a, "style") != nil || str(a, "position") != nil || num(a, "outline") != nil { try f.restyle(s, style: str(a, "style"), position: str(a, "position"), outline: num(a, "outline")) }
                    if let z = str(a, "size") { try f.setCaptionSize(s.id, z.uppercased()) }
                    if let t = str(a, "text") { try f.setCaptionText(s.id, t) }
                }
            }
            return done(id, "\(some.count) subtitle\(some.count == 1 ? "" : "s") changed.")
        case "who": return done(id, try await speakers(id, count: a["count"]?.intValue, by: .model))
        case "name":
            guard let ref = str(a, "speaker") ?? a["speaker"]?.intValue.map(String.init), let who = m.speakerNamed(ref) else { throw Failure(message: "Say which voice (`speaker`): \(m.speakers.map { "\($0.id.dropFirst()) \($0.name)" }.joined(separator: ", ")).") }
            if a["shot"] != nil, a["shot"] != .null {
                let s = try shot(a, in: m)
                guard s.track == "t1" else { throw Failure(message: "Only a subtitle has a voice: say \"caption 4\".") }
                try films.change(id) { try $0.setSpeaker(s.id, to: who.id) }
                return done(id, "\(films.film(id)?.steps.first?.label ?? "Done").")
            }
            guard let name = str(a, "name") else { throw Failure(message: "Give the voice a `name`, or a line (`shot`).") }
            try films.change(id) { try $0.renameSpeaker(who.id, name) }
            return done(id, "Voice \(who.id.dropFirst()) is now \(name).")
        default: throw Failure(message: "The action is from_voice, add, style, who or name.")
        }
    }

    static func scenes(_ a: JSONValue) async throws -> ToolResult {
        let url: URL
        if let path = str(a, "path") { url = try bring(path) } else if let m = films.current(in: home), let s = m.reverseSource(of: try shot(a, in: m).id) { url = s.url } else { throw Failure(message: "Say which video: `path` or `shot`.") }
        Call.say("Reading the video…")
        let r = try await FilmScenes.analyze(url)
        guard !r.scenes.isEmpty else { throw Failure(message: "\(url.lastPathComponent) could not be read as a video.") }
        var lines = ["\(url.lastPathComponent): \(r.scenes.count) scene\(r.scenes.count == 1 ? "" : "s") over \(Film.clock(r.seconds))."]
        if let z = r.area { lines.append(String(format: "The area that changes from scene to scene: x %.3f, y %.3f, w %.3f, h %.3f.", z.x, z.y, z.w, z.h)) } else if r.scenes.count > 1 { lines.append("The whole picture changes from scene to scene.") }
        for (i, s) in r.scenes.enumerated() { lines.append("Scene \(i + 1): \(Film.clock(s.start)) to \(Film.clock(s.end)), colour \(s.color).") }
        guard a["add"]?.boolValue == true else { return .ok(lines.joined(separator: "\n") + "\nTo make one shot per scene, call again with add: true.") }
        let probe = try await FilmEngine.probe(url), m = try started(for: probe, name: url.deletingPathExtension().lastPathComponent)
        let there = m.shots.filter { $0.number != nil }.count, replace = a["replace"]?.boolValue ?? false
        if there > 0, !replace { throw Failure(message: "The film already has \(there) shot\(there == 1 ? "" : "s"). Call again with replace: true to start the pictures over (one step to undo), or start another film.") }
        // A tenth of a second off each side: the picture in between stays out.
        let spans = r.scenes.compactMap { s -> (from: Double, length: Double)? in
            let from = s.start + (s.start > 0 ? 0.1 : 0), length = s.end - 0.1 - from
            return length > 0.2 ? (from, length) : nil
        }
        try films.change(m.id) { f in
            lines.append("Placed \(try f.placeScenes(url, probe: probe, spans: spans, replacing: replace)) shots, one per scene.")
            if let z = r.area { lines.append(try f.crop(f.shots.filter { $0.number != nil }.map(\.id), box: z, resize: true) + ", on the area that changes. Look at it; a thin band at an edge is fixed by moving that edge with crop, never by clearing.") }
        }
        return done(m.id, lines.joined(separator: "\n"))
    }

    static func look(_ a: JSONValue) async throws -> ToolResult {
        let m = try now()
        guard m.length > 0 else { throw Failure(message: "The film is empty: nothing to look at.") }
        if m.isAudioOnly { return .ok("This film has no picture. Check it with listen_to_film; its subtitles are in show_film and go beside the sound as an .srt file.") }
        let asked = a["times"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        let times = (asked.isEmpty ? evenTimes(length: m.length) : asked).filter { $0 >= 0 && $0 < m.length }.prefix(12).map { $0 }
        guard !times.isEmpty else { throw Failure(message: "Those times are outside the film (0 to \(Film.clock(m.length))).") }
        let stills = try await FilmEngine.stills(m.project, at: times), black = times.filter { stills[$0].map(FilmEngine.isBlack) ?? false }, missing = times.filter { stills[$0] == nil }
        try films.change(m.id) { f in
            f.checks.removeAll { $0.text.hasPrefix("No frame is black") || $0.text.hasPrefix("Black frame") }
            f.checks.append(black.isEmpty ? FilmCheck(text: "No frame is black (\(stills.count) looked at)", state: .passed)
                : FilmCheck(text: "Black frame at " + black.map(Film.clock).joined(separator: ", "), state: .open, at: black.first))
        }
        var said = "\(stills.count) exact frame\(stills.count == 1 ? "" : "s") of “\(m.name)”, each with its time."
        if m.isCropped { said += " They are already cropped. A thin band of something else at an edge is a few hundredths to take off that edge, not a failed crop." }
        if !black.isEmpty { said += " BLACK at " + black.map(Film.clock).joined(separator: ", ") + ": check the shot there." }
        if !missing.isEmpty { said += " No picture at " + missing.map(Film.clock).joined(separator: ", ") + "." }
        let sheet = FilmEngine.sheet(times.compactMap { t in stills[t].map { (seconds: t, jpeg: $0) } })
        return ToolResult(text: said, pictures: sheet.map { [Picture(data: $0)] } ?? [], card: card(m, "Looked at", "\(stills.count) frames"))
    }

    static func listen(_ a: JSONValue) async throws -> ToolResult {
        let m = try now()
        guard m.length > 0 else { throw Failure(message: "The film is empty: nothing to listen to.") }
        let h = try await FilmEngine.listen(m.project)
        var said = "“\(m.name)”: " + (h.lufs.map { String(format: "%.0f LUFS", $0) } ?? "no loudness to measure (silent?)")
        if let p = h.peakDb { said += String(format: ", peak %.1f dBFS", p) }
        said += h.silences.isEmpty ? ", no silence over 0.3 s." : ", silences: " + h.silences.prefix(8).map { "\(Film.clock($0.start)) (\(String(format: "%.1f", $0.length)) s)" }.joined(separator: ", ") + "."
        var words: [VoiceSegment]?
        if a["transcribe"]?.boolValue == true {
            do {
                let w = try await heard(m)
                words = w.lines
                said += "\nHeard:\n" + (w.lines.isEmpty ? (w.text.isEmpty ? "nothing" : w.text) : w.lines.prefix(60).map { "\(Film.clock($0.start)) \($0.text)" }.joined(separator: "\n"))
            } catch { said += "\nThe words could not be written: \(error.localizedDescription)" }
        }
        let used = Set(m.shots.map(\.track))
        var voice: Double?, music: Double?
        if used.contains("a3"), used.contains("a2") || used.contains("a1") {
            voice = try? await FilmEngine.soloLUFS(m.project, track: used.contains("a2") ? "a2" : "a1")
            music = try? await FilmEngine.soloLUFS(m.project, track: "a3")
            if let v = voice, let mu = music { said += String(format: "\nVoice alone %.0f LUFS, music alone %.0f LUFS: the music is %.0f dB under the voice.", v, mu, v - mu) }
        }
        let inside = h.silences.filter { $0.start > 0.2 && $0.start + $0.length < m.length - 0.2 && $0.length >= 1 }
        try films.change(m.id) { f in
            if let words { f.heard = words }
            f.sound = FilmSound(lufs: h.lufs, peakDb: h.peakDb, voiceLUFS: voice, musicLUFS: music, longestSilence: h.longestSilence, measured: .now)
            f.checks.removeAll { $0.text.hasPrefix("No long silence") || $0.text.hasPrefix("Silence at") }
            f.checks.append(inside.isEmpty ? FilmCheck(text: "No long silence", state: .passed)
                : FilmCheck(text: "Silence at " + inside.prefix(3).map { Film.clock($0.start) }.joined(separator: ", "), state: .open, at: inside.first?.start))
        }
        return .ok(said)
    }
}
