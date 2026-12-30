import Foundation
import MediaProject

nonisolated struct ShotDetails: Equatable, Sendable {
    var id: String
    var track: String
    var trackKind: String
    var name: String
    var start: Double
    var length: Double
    var sourceIn: Double
    var sourceOut: Double
    var fileLength: Double
    var speed: Double
    var volumeDb: Double
    var fadeIn: Double
    var fadeOut: Double
    var frozen: Bool
    var hasLinkedSound: Bool
    var text: String?
    var captionPosition: String?
    var captionSize: String?
    var captionStyle: String?
}

nonisolated struct TrackDetails: Equatable, Sendable {
    var id: String
    var muted: Bool
    var ducking: Bool
    var volumeDb: Double?
}

extension Film {
    private var fpsValue: FrameRate { project.fps }

    func item(_ id: String) -> (track: Track, item: Item)? {
        for t in project.tracks { if let i = t.items.first(where: { $0.id == id }) { return (t, i) } }
        return nil
    }

    func label(_ id: String) -> String {
        shots.first { $0.id == id }.map { reference(of: $0) }.map { Int($0) != nil ? "shot \($0)" : $0 } ?? "the clip"
    }

    mutating func edit(_ op: EditOperation, _ label: String) throws {
        try history.apply(op, label: label, author: editAuthor)
    }

    func details(of id: String) -> ShotDetails? {
        guard let (track, it) = item(id) else { return nil }
        let fps = fpsValue
        let media = it.mediaID.flatMap { mid in project.media.first { $0.id == mid } }
        let sfps = media?.fps ?? fps
        let style = it.fields["textStyle"]?.object ?? [:]
        let y = style["positionY"]?.double
        let size = style["size"]?.double
        return ShotDetails(
            id: id, track: track.id, trackKind: track.kind,
            name: it.fields["reversed"]?.object["media"]?.string
                .flatMap { orig in project.media.first { $0.id == orig } }
                .map { "\($0.fileName) · reversed" } ?? media?.fileName ?? it.text,
            start: FilmEngine.seconds(it.at, fps: fps), length: FilmEngine.seconds(it.duration, fps: fps),
            sourceIn: FilmEngine.seconds(it.sourceIn, fps: sfps),
            sourceOut: FilmEngine.seconds(it.sourceIn, fps: sfps) + FilmEngine.seconds(it.duration, fps: fps) * it.speed,
            fileLength: media?.durationSeconds ?? 0,
            speed: it.speed, volumeDb: it.fields["volumeDb"]?.double ?? 0,
            fadeIn: FilmEngine.seconds(it.fields["fadeIn"]?.int ?? 0, fps: fps),
            fadeOut: FilmEngine.seconds(it.fields["fadeOut"]?.int ?? 0, fps: fps),
            frozen: it.fields["freezeFrame"] != nil, hasLinkedSound: it.linkedItemID != nil,
            text: track.kind == "text" ? it.text : nil,
            captionPosition: y.map { $0 >= 0.65 ? "top" : $0 >= 0.38 ? "middle" : "bottom" },
            captionSize: size.map { $0 >= 0.09 ? "L" : $0 >= 0.065 ? "M" : "S" },
            captionStyle: it.textPreset)
    }

    func trackDetails(_ id: String) -> TrackDetails? {
        guard let t = project.tracks.first(where: { $0.id == id }) else { return nil }
        let muted = t.kind == "video" ? (!t.items.isEmpty && t.items.allSatisfy { $0.fields["muted"] == .bool(true) }) : t.isMuted
        return TrackDetails(id: id, muted: muted, ducking: t["duckingEnabled"] == .bool(true),
                            volumeDb: t.items.first.map { $0.fields["volumeDb"]?.double ?? 0 })
    }

    var hasClipSound: Bool { project.media.contains { $0.kind == "video" && $0.hasAudio == true } }

    var markerTimes: [(seconds: Double, label: String)] {
        project.markers.map { (FilmEngine.seconds($0.at, fps: fpsValue), $0.label) }
    }

    mutating func trimEdge(_ id: String, start: Bool, to seconds: Double, ripple: Bool) throws {
        guard let (track, it) = item(id) else { throw FilmEngine.Failure(message: "This clip is gone.") }
        let frame = max(0, FilmEngine.frames(seconds, fps: fpsValue))
        let newDuration = start ? it.end - frame : frame - it.at
        guard newDuration > 0 else { throw FilmEngine.Failure(message: "A clip keeps at least one frame.") }
        let delta = FilmEngine.seconds(newDuration - it.duration, fps: fpsValue)
        var op = EditOperation.trim(item: id, edge: start ? .start : .end, toFrame: frame, ripple: ripple && track.magnetic)
        var extra: [EditOperation] = []
        if track.kind == "video", let keys = refreshedFade(it, duration: newDuration) { extra.append(keys) }
        if ripple, track.magnetic { extra += captionFollowOps(from: it.end, delta: newDuration - it.duration) }
        if !extra.isEmpty { op = .group(label: "Trim", author: editAuthor, ops: [op] + extra) }
        try edit(op,
                 String(format: "%@ %@ by %.1f s", label(id).capitalizedFirst, delta < 0 ? "shortened" : "lengthened", abs(delta)))
    }

    func captionFollowOps(from: Int, delta: Int) -> [EditOperation] {
        guard delta != 0, let t1 = project.tracks.first(where: { $0.id == "t1" }) else { return [] }
        let items = t1.items.sorted { $0.at < $1.at }
        var ops: [EditOperation] = []
        if delta < 0 {
            let cut = from + delta
            for it in items {
                if it.at >= from {
                    ops.append(.move(item: it.id, toTrack: "t1", atFrame: it.at + delta))
                } else if it.at >= cut {
                    if it.end <= from {
                        ops.append(.delete(item: it.id, ripple: false))
                    } else {
                        ops.append(.trim(item: it.id, edge: .start, toFrame: from, ripple: false))
                        ops.append(.move(item: it.id, toTrack: "t1", atFrame: cut))
                    }
                } else if it.end > cut {
                    ops.append(.trim(item: it.id, edge: .end, toFrame: max(it.at + 1, cut), ripple: false))
                }
            }
        } else {
            for it in items.reversed() where it.at >= from {
                ops.append(.move(item: it.id, toTrack: "t1", atFrame: it.at + delta))
            }
        }
        return ops
    }

    mutating func reorder(_ id: String, before other: String?) throws {
        try edit(.reorder(item: id, before: other), "Moved \(label(id))")
    }

    /// A shot of the pictures, put where `seconds` falls among the others.
    mutating func place(_ id: String, at seconds: Double) throws {
        let others = shots.filter { $0.track == "v1" && $0.id != id }.sorted { $0.start < $1.start }
        var end = 0.0, before: String?
        for o in others { if end + o.length / 2 > seconds { before = o.id; break }; end += o.length }
        try reorder(id, before: before)
    }

    mutating func moveClip(_ id: String, to seconds: Double, track: String? = nil) throws {
        guard let (t, _) = item(id) else { return }
        try edit(.move(item: id, toTrack: track ?? t.id, atFrame: max(0, FilmEngine.frames(seconds, fps: fpsValue))),
                 "Moved \(label(id)) to \(Self.clock(seconds))")
    }

    mutating func split(_ id: String, at seconds: Double) throws {
        guard let (_, it) = item(id) else { return }
        let frame = FilmEngine.frames(seconds, fps: fpsValue)
        guard frame > it.at, frame < it.end else { throw FilmEngine.Failure(message: "Put the playhead inside the clip to split it.") }
        try edit(.split(item: id, atFrame: frame, newID: "s\(UUID().uuidString.prefix(6).lowercased())"),
                 "Split \(label(id)) at \(Self.clock(seconds))")
    }

    mutating func deleteClip(_ id: String, ripple: Bool) throws {
        guard let (t, it) = item(id) else { return }
        let name = label(id)
        let follow = ripple && t.magnetic ? captionFollowOps(from: it.end, delta: -it.duration) : []
        let op = EditOperation.delete(item: id, ripple: ripple && t.magnetic)
        try edit(follow.isEmpty ? op : .group(label: "Delete", author: editAuthor, ops: [op] + follow), "Deleted \(name)")
    }

    mutating func duplicate(_ id: String) throws {
        guard let (t, it) = item(id) else { return }
        var ops: [EditOperation] = []
        for later in t.items.filter({ $0.at >= it.end }).sorted(by: { $0.at > $1.at }) {
            ops.append(.move(item: later.id, toTrack: t.id, atFrame: later.at + it.duration))
        }
        var copy = it
        copy.fields["id"] = .string("s\(UUID().uuidString.prefix(6).lowercased())")
        copy.fields.removeValue(forKey: "linkedAudio")
        copy.fields.removeValue(forKey: "linkedVideo")
        copy.at = it.end
        ops.append(.insert(track: t.id, item: copy))
        try edit(.group(label: "Duplicate", author: editAuthor, ops: ops), "Duplicated \(label(id))")
    }

    mutating func setSpeed(_ id: String, _ speed: Double) throws {
        try edit(.setSpeed(item: id, speed: speed, keepDuration: false), String(format: "%@ at %g×", label(id).capitalizedFirst, speed))
    }

    mutating func setFades(_ id: String, fadeIn: Double?, fadeOut: Double?) throws {
        guard let (track, it) = item(id) else { return }
        let fps = fpsValue
        let fi = fadeIn.map { max(0, FilmEngine.frames($0, fps: fps)) } ?? (it.fields["fadeIn"]?.int ?? 0)
        let fo = fadeOut.map { max(0, FilmEngine.frames($0, fps: fps)) } ?? (it.fields["fadeOut"]?.int ?? 0)
        var patch: [String: MediaProject.JSONValue] = ["fadeIn": .integer(min(fi, it.duration / 2)), "fadeOut": .integer(min(fo, it.duration / 2))]
        if track.kind == "video" {
            var keys = it.fields["keyframes"]?.object ?? [:]
            if let curve = Self.opacityCurve(duration: it.duration, fadeIn: min(fi, it.duration / 2), fadeOut: min(fo, it.duration / 2)) {
                keys["opacity"] = .array(curve.map { .object(["frame": .integer($0.frame), "value": .number($0.value)]) })
            } else {
                keys.removeValue(forKey: "opacity")
            }
            patch["keyframes"] = keys.isEmpty ? .null : .object(keys)
        }
        let what = fi == 0 && fo == 0 ? "No fades on \(label(id))" : "Fades on \(label(id))"
        try edit(.setProperties(item: id, patch: patch), what)
    }

    private func refreshedFade(_ it: Item, duration: Int) -> EditOperation? {
        let keys = it.fields["keyframes"]?.object ?? [:]
        guard keys["opacity"] != nil, keys.count == 1 else { return nil }
        let fi = min(it.fields["fadeIn"]?.int ?? 0, duration / 2), fo = min(it.fields["fadeOut"]?.int ?? 0, duration / 2)
        guard let curve = Self.opacityCurve(duration: duration, fadeIn: fi, fadeOut: fo) else {
            return .setProperties(item: it.id, patch: ["keyframes": .null])
        }
        return .setProperties(item: it.id, patch: [
            "fadeIn": .integer(fi), "fadeOut": .integer(fo),
            "keyframes": .object(["opacity": .array(curve.map { .object(["frame": .integer($0.frame), "value": .number($0.value)]) })]),
        ])
    }

    func hasPictureFade(_ id: String) -> Bool {
        item(id)?.item.fields["keyframes"]?.object["opacity"] != nil
    }

    nonisolated static func opacityCurve(duration: Int, fadeIn: Int, fadeOut: Int) -> [(frame: Int, value: Double)]? {
        guard fadeIn > 0 || fadeOut > 0, duration > 1 else { return nil }
        var keys: [(Int, Double)] = []
        if fadeIn > 0 { keys += [(0, 0), (fadeIn, 1)] } else { keys.append((0, 1)) }
        if fadeOut > 0 { keys += [(max(fadeIn, duration - fadeOut), 1), (duration, 0)] }
        var seen = Set<Int>()
        return keys.filter { seen.insert($0.0).inserted }
    }

    mutating func freeze(_ id: String, at seconds: Double?) throws {
        guard let (t, it) = item(id), t.kind == "video", let mid = it.mediaID,
              let media = project.media.first(where: { $0.id == mid }) else {
            throw FilmEngine.Failure(message: "Only a video clip can freeze.")
        }
        if it.fields["freezeFrame"] != nil {
            try edit(.setProperties(item: id, patch: ["freezeFrame": .null]), "Unfroze \(label(id))")
            return
        }
        let into = max(0, (seconds ?? FilmEngine.seconds(it.at, fps: fpsValue)) - FilmEngine.seconds(it.at, fps: fpsValue))
        let frame = min(media.frames - 1, it.sourceIn + FilmEngine.frames(into * it.speed, fps: media.fps))
        try edit(.setProperties(item: id, patch: ["freezeFrame": .integer(max(0, frame))]), "Froze \(label(id))")
    }

    mutating func detachSound(_ id: String) throws {
        guard let (t, it) = item(id), t.kind == "video", let mid = it.mediaID,
              let media = project.media.first(where: { $0.id == mid }) else {
            throw FilmEngine.Failure(message: "Only a video clip has a sound to detach.")
        }
        guard it.linkedItemID == nil else { throw FilmEngine.Failure(message: "Its sound is already apart.") }
        guard media.hasAudio != false else { throw FilmEngine.Failure(message: "This clip has no sound.") }
        var ops: [EditOperation] = []
        var audio = Item(id: "a\(UUID().uuidString.prefix(6).lowercased())", media: mid, at: it.at, duration: it.duration, sourceIn: it.sourceIn)
        if it.speed != 1 { audio.fields["speed"] = .number(it.speed) }
        ops.append(.insert(track: "a1", item: audio))
        ops.append(.setLinkedAudio(video: id, audio: audio.id))
        try edit(.group(label: "Detach", author: editAuthor, ops: ops), "Detached the sound of \(label(id))")
    }

    mutating func replaceSource(_ id: String, with url: URL, probe: FilmEngine.Probe) throws {
        guard let (t, it) = item(id) else { return }
        guard (t.kind == "audio") == (probe.kind == "audio") else { throw FilmEngine.Failure(message: "Replace a picture with a picture, a sound with a sound.") }
        let path = FilmEngine.storedPath(url)
        var ops: [EditOperation] = []
        var mid = project.media.first { $0.path == path && $0.kind == probe.kind }?.id
        if mid == nil {
            var n = project.media.count + 1
            while project.media.contains(where: { $0.id == "m\(n)" }) { n += 1 }
            ops.append(.addMedia(FilmEngine.media(id: "m\(n)", url: url, probe: probe)))
            mid = "m\(n)"
        }
        guard probe.kind == "image" || probe.seconds >= FilmEngine.seconds(it.duration, fps: fpsValue) * it.speed - 0.01 else {
            throw FilmEngine.Failure(message: "\(url.lastPathComponent) is shorter than the clip it replaces.")
        }
        ops.append(.setSource(item: id, media: mid!, sourceIn: 0, reversed: nil))
        try edit(.group(label: "Replace", author: editAuthor, ops: ops), "Replaced \(label(id)) with \(url.lastPathComponent)")
    }

    func reverseSource(of id: String) -> (url: URL, range: ClosedRange<Double>, fps: Double)? {
        guard let (t, it) = item(id), t.kind == "video", it.fields["reversed"] == nil, let mid = it.mediaID,
              let media = project.media.first(where: { $0.id == mid }) else { return nil }
        let start = FilmEngine.seconds(it.sourceIn, fps: media.fps)
        let end = start + FilmEngine.seconds(it.duration, fps: fpsValue) * it.speed
        return (FilmEngine.root.appendingPathComponent(media.path).standardizedFileURL, start...min(end, media.durationSeconds), media.fps.value)
    }

    func isReversed(_ id: String) -> Bool { item(id)?.item.fields["reversed"] != nil }

    mutating func reverse(_ id: String, rendered: URL?, probe: FilmEngine.Probe?) throws {
        guard let (_, it) = item(id), let mid = it.mediaID else { return }
        if case .object(let back)? = it.fields["reversed"], let orig = back["media"]?.string {
            try edit(.setSource(item: id, media: orig, sourceIn: back["in"]?.int ?? 0, reversed: nil), "\(label(id).capitalizedFirst) plays forward")
            return
        }
        guard let rendered, let probe else { throw FilmEngine.Failure(message: "The reversed clip is not ready.") }
        var n = project.media.count + 1
        while project.media.contains(where: { $0.id == "m\(n)" }) { n += 1 }
        let media = FilmEngine.media(id: "m\(n)", url: rendered, probe: probe)
        try edit(.group(label: "Reverse", author: editAuthor, ops: [
            .addMedia(media),
            .setSource(item: id, media: media.id, sourceIn: 0, reversed: .object(["media": .string(mid), "in": .integer(it.sourceIn)])),
        ]), "\(label(id).capitalizedFirst) plays backwards")
    }

    @discardableResult
    mutating func fitMusic(pictureEndBefore before: Double) throws -> Bool {
        let after = pictureEnd
        guard abs(after - before) > 0.02, after > 0 else { return false }
        let music = shots.filter { $0.track == "a3" && abs($0.end - before) < 0.3 }
        guard !music.isEmpty else { return false }
        var ops: [EditOperation] = []
        for s in music {
            guard let d = details(of: s.id) else { continue }
            let room = d.fileLength > 0 ? d.start + (d.fileLength - d.sourceIn) / max(0.01, d.speed) : after
            let target = min(after, room)
            guard target > d.start + 0.05, abs(target - s.end) > 0.02 else { continue }
            ops.append(.trim(item: s.id, edge: .end, toFrame: FilmEngine.frames(target, fps: fpsValue), ripple: false))
        }
        guard !ops.isEmpty else { return false }
        try edit(ops.count == 1 ? ops[0] : .group(label: "Fit music", author: editAuthor, ops: ops), Self.musicFollowed)
        return true
    }

    nonisolated static let musicFollowed = "Music ends with the picture"

    var pictureEnd: Double {
        shots.filter { $0.trackKind == "video" }.map(\.end).max() ?? 0
    }

    mutating func addMarker(at seconds: Double) throws {
        let n = project.markers.count + 1
        try edit(.upsertSection(id: "k\(UUID().uuidString.prefix(6).lowercased())", label: "Marker \(n)",
                                atFrame: max(0, FilmEngine.frames(seconds, fps: fpsValue))), "Marker at \(Self.clock(seconds))")
    }

    mutating func setCaptionText(_ id: String, _ text: String) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw FilmEngine.Failure(message: "A caption needs words; delete it instead.") }
        try edit(.setProperties(item: id, patch: ["text": .string(clean)]), "Caption: \(clean.prefix(40))")
    }

    mutating func setCaptionSize(_ id: String, _ size: String) throws {
        guard let (_, it) = item(id) else { return }
        var look = it.fields["textStyle"]?.object ?? [:]
        look["size"] = .number(size == "L" ? 0.095 : size == "M" ? 0.075 : 0.055)
        try edit(.setProperties(item: id, patch: ["textStyle": .object(look)]), "Caption size \(size)")
    }

    mutating func setTrackVolume(_ track: String, db: Double) throws {
        guard let t = project.tracks.first(where: { $0.id == track }), !t.items.isEmpty else { return }
        let v = max(-60, min(12, db))
        try edit(.group(label: "Track volume", author: editAuthor, ops: t.items.map { .setProperties(item: $0.id, patch: ["volumeDb": .number(v)]) }),
                 String(format: "%@ at %+.0f dB", Self.spokenTrack(track).capitalizedFirst, v))
    }

    private func muteOps(_ track: String, _ muted: Bool) -> [EditOperation] {
        guard let t = project.tracks.first(where: { $0.id == track }) else { return [] }
        if t.kind == "video" { return t.items.map { .setProperties(item: $0.id, patch: ["muted": .bool(muted)]) } }
        return [.setTrackProperties(track: track, patch: ["muted": .bool(muted)])]
    }

    mutating func setTrackMuted(_ track: String, _ muted: Bool) throws {
        let ops = muteOps(track, muted)
        guard !ops.isEmpty else { return }
        let name = track == "v1" ? "Clip sound" : Self.spokenTrack(track).capitalizedFirst
        try edit(ops.count == 1 ? ops[0] : .group(label: "Mute", author: editAuthor, ops: ops), "\(name) \(muted ? "muted" : "on")")
    }

    mutating func solo(_ track: String) throws {
        let audible = project.tracks.filter { !$0.items.isEmpty && ($0.kind == "audio" || ($0.kind == "video" && hasClipSound)) }
        let alreadySolo = audible.allSatisfy { ($0.id == track) != (trackDetails($0.id)?.muted ?? false) }
        let ops: [EditOperation] = audible.flatMap { t in muteOps(t.id, !(alreadySolo || t.id == track)) }
        guard !ops.isEmpty else { return }
        try edit(.group(label: "Solo", author: editAuthor, ops: ops),
                 alreadySolo ? "All sound tracks on" : "\(Self.spokenTrack(track).capitalizedFirst) alone")
    }

    mutating func setDucking(_ on: Bool) throws {
        try edit(.setTrackProperties(track: "a3", patch: ["duckingEnabled": .bool(on)]),
                 on ? "Music ducks under the voice" : "Music no longer ducks")
    }
}

extension String {
    nonisolated var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
