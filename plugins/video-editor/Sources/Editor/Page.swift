import Foundation
import MediaProject
import NemekaKit

/// WHAT THE PAGE ASKS: the film as it is drawn, the edits of the hand, and the pieces it plays.
extension Editor {
    static var page: [Tool] { [
        own("state", mark: .look) { _ in state() },
        own("choose_film") { a in
            guard let m = films.film(str(a, "id").flatMap(UUID.init)) else { throw Failure(message: "This film is gone.") }
            films.show(m.id, in: home)
            return state()
        },
        own("remove_film", mark: .delete) { a in
            if let id = str(a, "id").flatMap(UUID.init) { try films.remove(id) }
            return state()
        },
        own("hand") { a in try await hand(a); return state() },
        own("bring") { a in
            for p in a["paths"]?.arrayValue?.compactMap(\.stringValue) ?? [] { _ = try await add(p, track: str(a, "track"), at: num(a, "at"), by: .user) }
            return state()
        },
        own("piece", mark: .look) { a in ["path": .string(".cache/" + (try await Preview.picture(try seen(a).project, a["n"]?.intValue ?? 0)))] },
        own("sound", mark: .look) { a in ["path": .string(".cache/" + (try await Preview.sound(try seen(a).project)))] },
        own("frame", mark: .look) { a in ["path": .string(".cache/" + (try await Preview.frame(try seen(a).project, at: num(a, "at") ?? 0)))] },
        own("strip", mark: .look) { a in
            let m = try seen(a)
            guard let media = m.project.media.first(where: { $0.id == str(a, "media") }) else { throw Failure(message: "This file is gone.") }
            let s = try await Preview.strip(file(media), kind: media.kind, seconds: media.durationSeconds)
            return ["pictures": JSONValue(s.pictures.map { ".cache/" + $0 }), "every": .number(s.every), "count": JSONValue(s.count), "ratio": .number(s.ratio), "shape": .string(s.shape)]
        },
        own("make") { a in
            let m = try now(), folder = Call.current?.folder.map { URL(fileURLWithPath: $0) }
            let r = try await export(m.id, name: nil, to: folder ?? Folder.data.appending(path: "exports"))
            // In a conversation it lands in its folder; otherwise the page asks where to put it.
            return ["name": .string(r.url.lastPathComponent), "here": .bool(folder != nil), "path": .string("exports/" + r.url.lastPathComponent)]
        },
    ] }

    private static func own(_ name: String, mark: Tool.Mark = .change, run: @escaping @MainActor (JSONValue) async throws -> JSONValue) -> Tool {
        Tool(name, "For the page.", mark: mark, page: true) { a in
            do { return .ok("", data: try await run(a)) } catch is CancellationError { return .failure("Stopped.") } catch { return .failure(error.localizedDescription) }
        }
    }

    static func file(_ m: Media) -> URL { FilmEngine.root.appendingPathComponent(m.path).standardizedFileURL }

    /// The film the page shows, or the version it plays beside it.
    private static func seen(_ a: JSONValue) throws -> Film {
        if let id = str(a, "film").flatMap(UUID.init), let m = films.film(id) { return m }
        return try now()
    }

    // MARK: The film, as the page draws it

    static func state() -> JSONValue {
        let here = home, m = films.current(in: here)
        let list = films.all.filter { $0.letter == nil || $0.id == m?.id || ($0.kept == true) || ($0.letter == "A" && !films.versions(of: $0).contains { $0.kept == true || $0.id == m?.id }) }
            .sorted { $0.lastTouched > $1.lastTouched }.prefix(60)
        return ["film": m.map(drawn) ?? .null,
                "films": .array(list.map { ["id": .string($0.id.uuidString), "name": .string(Films.baseName($0.name, letter: $0.letter)), "length": .number($0.length), "here": .bool($0.conversation == here)] })]
    }

    static func drawn(_ m: Film) -> JSONValue {
        let p = m.project, now = Date()
        let shots = m.shots.compactMap { s -> JSONValue? in
            guard let d = m.details(of: s.id) else { return nil }
            var o: [String: JSONValue] = [
                "id": .string(s.id), "ref": .string(m.reference(of: s)), "track": .string(s.track), "kind": .string(s.trackKind), "name": .string(d.name), "media": JSONValue(s.media),
                "start": .number(s.start), "length": .number(s.length), "from": .number(d.sourceIn), "speed": .number(d.speed), "db": .number(d.volumeDb), "fadeIn": .number(d.fadeIn), "fadeOut": .number(d.fadeOut),
            ]
            o["n"] = s.number.map { .number(Double($0)) }
            if d.frozen { o["frozen"] = true }
            if m.isReversed(s.id) { o["reversed"] = true }
            if d.hasLinkedSound { o["linked"] = true }
            if let t = s.text {
                o["text"] = .string(t); o["place"] = JSONValue(d.captionPosition); o["size"] = JSONValue(d.captionSize); o["style"] = JSONValue(d.captionStyle)
                o["speaker"] = JSONValue(m.speakerID(of: s.id))
            }
            return .object(o)
        }
        let names = ["v1": m.hasClipSound ? "Pictures" : "Picture", "v2": "Overlay", "t1": "Subtitles", "a1": "Sound", "a2": "Voice", "a3": "Music"]
        let tracks = p.tracks.filter { !$0.items.isEmpty }.map { t -> JSONValue in
            let d = m.trackDetails(t.id)
            return ["id": .string(t.id), "kind": .string(t.kind), "name": .string(names[t.id] ?? t.id), "muted": .bool(d?.muted ?? false), "duck": .bool(d?.ducking ?? false),
                    "db": .number(d?.volumeDb ?? 0), "sound": .bool(t.kind == "audio" || (t.id == "v1" && m.hasClipSound))]
        }
        let media = p.media.map { f -> JSONValue in
            ["id": .string(f.id), "name": .string(f.fileName), "kind": .string(f.kind), "seconds": .number(f.durationSeconds), "sound": .bool(f.hasAudio == true), "gone": .bool(!FileManager.default.fileExists(atPath: file(f).path))]
        }
        let versions = films.versions(of: m)
        return [
            "id": .string(m.id.uuidString), "name": .string(Films.baseName(m.name, letter: m.letter)), "width": JSONValue(m.size.width), "height": JSONValue(m.size.height), "fps": .number(p.fps.value),
            "length": .number(m.length), "revision": JSONValue(m.revision), "soundOnly": .bool(m.isAudioOnly), "letter": JSONValue(m.letter),
            "versions": .array(versions.count < 2 ? [] : versions.map { ["id": .string($0.id.uuidString), "letter": JSONValue($0.letter), "kept": .bool($0.kept == true), "note": JSONValue($0.versionNote), "length": .number($0.length),
                                                                       "width": JSONValue($0.size.width), "height": JSONValue($0.size.height), "pieces": .array(Preview.pieces($0.project).map(JSONValue.string)), "mix": .string(Preview.mix($0.project))] }),
            "shots": .array(shots), "tracks": .array(tracks), "media": .array(media),
            "markers": .array(m.markerTimes.map { ["at": .number($0.seconds), "text": .string($0.label)] }),
            "steps": .array(m.authoredSteps.filter { $0.label != Film.musicFollowed }.prefix(30).map { ["text": .string($0.label), "ago": .number(now.timeIntervalSince($0.date ?? m.created)), "you": .bool($0.byUser)] }),
            "redo": JSONValue(m.history.redoEntries.count),
            "checks": .array(m.checks.map { ["text": .string($0.text), "state": .string($0.state.rawValue), "at": $0.at.map(JSONValue.number) ?? .null] }),
            "sound": m.sound.map { ["lufs": $0.lufs.map(JSONValue.number) ?? .null, "under": $0.musicUnderVoice.map(JSONValue.number) ?? .null, "old": .bool($0.measured < m.lastTouched)] } ?? .null,
            "speakers": .array(m.speakerStats.map { ["id": .string($0.speaker.id), "name": .string($0.speaker.name), "color": .string($0.speaker.color), "lines": JSONValue($0.lines), "seconds": .number($0.seconds)] }),
            "voices": .array(m.speakers.map { ["id": .string($0.id), "name": .string($0.name), "color": .string($0.color)] }), "palette": .array(FilmSpeakers.palette.map(JSONValue.string)),
            "options": ["color": .bool(m.speakerOptions.colorCaptions), "names": .bool(m.speakerOptions.nameOnScreen), "srt": .bool(m.speakerOptions.namesInSRT)],
            "styles": .array(Film.captionStyles.map(JSONValue.string)),
            "pieces": .array(Preview.pieces(p).map(JSONValue.string)), "every": .number(FilmEngine.seconds(FilmEngine.frames(Preview.piece, fps: p.fps), fps: p.fps)), "mix": .string(Preview.mix(p)),
            "notes": .array(m.handNotes.map(JSONValue.string)),
        ]
    }

    // MARK: The hand

    static func hand(_ a: JSONValue) async throws {
        let m = try now(), id = m.id, clip = str(a, "id") ?? "", at = num(a, "at") ?? 0, v = num(a, "value") ?? 0, word = str(a, "text") ?? ""
        let ripple = a["ripple"]?.boolValue ?? true
        func does(_ body: (inout Film) throws -> Void) throws { try films.change(id, by: .user, body) }
        switch str(a, "do") ?? "" {
        case "undo": _ = try films.undo(id, by: .user, steps: a["steps"]?.intValue ?? 1)
        case "redo": _ = try films.undo(id, by: .user, redo: true)
        case "edge": try does { try $0.trimEdge(clip, start: word == "start", to: at, ripple: ripple) }
        case "reorder": try does { try $0.reorder(clip, before: str(a, "before")) }
        case "move": try does { try $0.moveClip(clip, to: at, track: str(a, "track")) }
        case "split": try does { try $0.split(clip, at: at) }
        case "delete": try does { try $0.deleteClip(clip, ripple: ripple) }
        case "duplicate": try does { try $0.duplicate(clip) }
        case "speed": try does { try $0.setSpeed(clip, v) }
        case "volume": try does { f in if let s = f.shots.first(where: { $0.id == clip }) { try f.volume(s, db: v) } }
        case "fadeIn": try does { try $0.setFades(clip, fadeIn: v, fadeOut: nil) }
        case "fadeOut": try does { try $0.setFades(clip, fadeIn: nil, fadeOut: v) }
        case "freeze": try does { try $0.freeze(clip, at: at) }
        case "detach": try does { try $0.detachSound(clip) }
        case "reverse": try await reverse(id, clip, by: .user)
        case "replace":
            let url = try bring(word), probe = try await FilmEngine.probe(url)
            try does { try $0.replaceSource(clip, with: url, probe: probe) }
        case "marker": try does { try $0.addMarker(at: at) }
        case "caption": try does { try $0.caption(word, at: at, length: v > 0 ? v : 2) }
        case "words": try does { try $0.setCaptionText(clip, word) }
        case "size": try does { try $0.setCaptionSize(clip, word) }
        case "place", "style":
            try does { f in if let s = f.shots.first(where: { $0.id == clip }) { try f.restyle(s, style: str(a, "do") == "style" ? word : nil, position: str(a, "do") == "place" ? word : nil, outline: nil) } }
        case "speaker": try does { f in let to = word == "new" ? f.addSpeaker().id : word; try f.setSpeaker(clip, to: to, following: a["following"]?.boolValue ?? false) }
        case "voiceName": try does { try $0.renameSpeaker(clip, word) }
        case "voiceColor": try does { try $0.recolorSpeaker(clip, word) }
        case "voiceMerge": try does { try $0.mergeSpeaker(clip, into: word) }
        case "options":
            var o = m.speakerOptions
            if let b = a["color"]?.boolValue { o.colorCaptions = b }
            if let b = a["names"]?.boolValue { o.nameOnScreen = b }
            if let b = a["srt"]?.boolValue { o.namesInSRT = b }
            try does { try $0.setSpeakerOptions(o) }
        case "trackVolume": try does { try $0.setTrackVolume(clip, db: v) }
        case "mute": try does { try $0.setTrackMuted(clip, a["on"]?.boolValue ?? true) }
        case "solo": try does { try $0.solo(clip) }
        case "duck": try does { try $0.setDucking(a["on"]?.boolValue ?? true) }
        case "level":
            guard let now = try await FilmEngine.listen(m.project).lufs else { throw Failure(message: "The film is silent.") }
            guard abs(-16 - now) >= 0.5 else { throw Failure(message: "The sound is already at the right level.") }
            try does { try $0.level(by: -16 - now, track: nil, label: "Sound at an even level") }
        case "silences":
            let said = try await silences(id, minimum: 1, threshold: -45, keep: 0.25, by: .user)
            if films.film(id)?.revision == m.revision { throw Failure(message: said) }
        case "subtitles": _ = try await subtitles(id, style: nil, position: nil, replace: !m.captionShots.isEmpty, by: .user)
        case "speakers": _ = try await speakers(id, count: nil, by: .user)
        case "version": _ = try films.makeVersion(of: m, note: nil, in: home)
        case "keep": if let k = films.film(UUID(uuidString: clip)) { films.keep(k, in: home) }
        case "rename":
            guard !word.isEmpty else { return }
            for var f in films.versions(of: m) { f.name = f.letter.map { "\(word) \($0)" } ?? word; films.save(f) }
        default: throw Failure(message: "This edit does not exist.")
        }
    }
}
