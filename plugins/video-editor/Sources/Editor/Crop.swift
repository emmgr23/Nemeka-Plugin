import CoreGraphics
import Foundation
import MediaProject

extension Film {
    nonisolated struct CropBox: Equatable, Sendable {
        var x: Double, y: Double, w: Double, h: Double

        var clamped: CropBox? {
            guard [x, y, w, h].allSatisfy(\.isFinite) else { return nil }
            let x0 = min(max(0, x), 1), y0 = min(max(0, y), 1)
            let x1 = min(max(0, x + w), 1), y1 = min(max(0, y + h), 1)
            guard x1 - x0 >= 0.02, y1 - y0 >= 0.02 else { return nil }
            return CropBox(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
        }

        var isWhole: Bool { x < 0.001 && y < 0.001 && w > 0.999 && h > 0.999 }
    }

    nonisolated struct Framing: Equatable, Sendable {
        var left: Double, right: Double, top: Double, bottom: Double
        var zoom: Double, pan: Double, tilt: Double
    }

    func currentCrop(of id: String) -> CropBox? {
        guard let c = item(id)?.item.fields["crop"]?.object else { return nil }
        let l = c["left"]?.double ?? 0, r = c["right"]?.double ?? 0, t = c["top"]?.double ?? 0, b = c["bottom"]?.double ?? 0
        let box = CropBox(x: l, y: t, w: 1 - l - r, h: 1 - t - b)
        return box.isWhole ? nil : box
    }

    nonisolated static func compose(_ box: CropBox, inside current: CropBox?) -> CropBox {
        guard let c = current else { return box }
        return CropBox(x: c.x + box.x * c.w, y: c.y + box.y * c.h, w: box.w * c.w, h: box.h * c.h)
    }

    var isCropped: Bool {
        project.tracks.flatMap(\.items).contains { it in
            guard let c = it.fields["crop"]?.object else { return false }
            return ["left", "right", "top", "bottom"].contains { (c[$0]?.double ?? 0) > 0.001 }
        }
    }

    nonisolated static func framing(source: CGSize, canvas: CGSize, box: CropBox, fills: Bool) -> Framing {
        let w = Double(source.width), h = Double(source.height)
        let cw = Double(canvas.width), ch = Double(canvas.height)
        let base = fills ? max(cw / w, ch / h) : min(cw / w, ch / h)
        let scale = min(cw / (box.w * w), ch / (box.h * h))
        let zoom = scale / base
        let pan = w * scale * (0.5 - box.x - box.w / 2)
        let tilt = h * scale * (box.y + box.h / 2 - 0.5)
        return Framing(left: box.x, right: max(0, 1 - box.x - box.w), top: box.y, bottom: max(0, 1 - box.y - box.h),
                       zoom: zoom, pan: pan, tilt: tilt)
    }

    nonisolated static func canvasSize(source: CGSize, box: CropBox, maxSide: Double = 3840) -> (width: Int, height: Int) {
        var w = Double(source.width) * box.w, h = Double(source.height) * box.h
        let k = min(1, maxSide / max(w, h))
        w *= k; h *= k
        let even = { (v: Double) in max(16, Int((v / 2).rounded()) * 2) }
        return (even(w), even(h))
    }

    @discardableResult
    mutating func crop(_ ids: [String], box: CropBox?, resize: Bool) throws -> String {
        let shotsToCrop = ids.compactMap { id -> (Item, Media)? in
            guard let (t, it) = item(id), t.kind == "video", let mid = it.mediaID,
                  let media = project.media.first(where: { $0.id == mid }),
                  let mw = media.width, let mh = media.height, mw > 0, mh > 0 else { return nil }
            return (it, media)
        }
        guard !shotsToCrop.isEmpty else { throw FilmEngine.Failure(message: "Only shots with a picture can be cropped.") }
        var ops: [EditOperation] = []
        var canvas = CGSize(width: size.width, height: size.height)
        let keep = box.flatMap(\.clamped).flatMap { $0.isWhole ? nil : $0 }
        let mainVideo = project.tracks.first { $0.id == "v1" }?.items.map(\.id) ?? []
        let coversAll = Set(mainVideo).isSubset(of: Set(shotsToCrop.map { $0.0.id }))
        if resize, coversAll, let keep, let first = shotsToCrop.first {
            let c = Self.canvasSize(source: CGSize(width: first.1.width!, height: first.1.height!), box: keep)
            if c.width != size.width || c.height != size.height {
                ops.append(.setFormat(width: c.width, height: c.height))
                canvas = CGSize(width: c.width, height: c.height)
            }
        }
        for (it, media) in shotsToCrop {
            var transform = it.fields["transform"]?.object ?? [:]
            var patch: [String: MediaProject.JSONValue] = [:]
            if let keep {
                let f = Self.framing(source: CGSize(width: media.width!, height: media.height!), canvas: canvas,
                                     box: keep, fills: project.fills(it))
                var crop = it.fields["crop"]?.object ?? [:]
                crop["left"] = .number(f.left); crop["right"] = .number(f.right)
                crop["top"] = .number(f.top); crop["bottom"] = .number(f.bottom)
                patch["crop"] = .object(crop)
                transform["zoom"] = .number(f.zoom); transform["pan"] = .number(f.pan); transform["tilt"] = .number(f.tilt)
            } else {
                var crop = it.fields["crop"]?.object ?? [:]
                for side in ["left", "right", "top", "bottom"] { crop[side] = .number(0) }
                patch["crop"] = .object(crop)
                transform.removeValue(forKey: "zoom"); transform.removeValue(forKey: "pan"); transform.removeValue(forKey: "tilt")
            }
            patch["transform"] = .object(transform)
            ops.append(.setProperties(item: it.id, patch: patch))
        }
        if canvas.width != CGFloat(size.width) || canvas.height != CGFloat(size.height) {
            let done = Set(shotsToCrop.map { $0.0.id })
            for t in project.tracks where t.kind == "video" {
                for it in t.items where !done.contains(it.id) {
                    guard let box = currentCrop(of: it.id), let mid = it.mediaID,
                          let media = project.media.first(where: { $0.id == mid }),
                          let mw = media.width, let mh = media.height, mw > 0, mh > 0 else { continue }
                    let f = Self.framing(source: CGSize(width: mw, height: mh), canvas: canvas, box: box, fills: project.fills(it))
                    var transform = it.fields["transform"]?.object ?? [:]
                    transform["zoom"] = .number(f.zoom); transform["pan"] = .number(f.pan); transform["tilt"] = .number(f.tilt)
                    ops.append(.setProperties(item: it.id, patch: ["transform": .object(transform)]))
                }
            }
        }
        let who = shotsToCrop.count == 1 ? label(shotsToCrop[0].0.id) : "\(shotsToCrop.count) shots"
        let what = keep == nil ? "Whole picture on \(who)" : "Cropped \(who)"
        try edit(.group(label: keep == nil ? "Uncrop" : "Crop", author: editAuthor, ops: ops), what)
        let format = ops.contains { if case .setFormat = $0 { true } else { false } } ? ", video now \(size.width)x\(size.height)" : ""
        return what + format
    }
}
