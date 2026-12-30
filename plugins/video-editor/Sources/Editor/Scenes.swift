import AVFoundation
import CoreVideo
import Foundation

nonisolated enum FilmScenes {
    struct Grid: Sendable, Equatable {
        var time: Double
        var w: Int
        var h: Int
        var rgb: [UInt8]
    }

    struct Scene: Sendable, Equatable {
        var start: Double
        var end: Double
        var color: String
    }

    struct Report: Sendable, Equatable {
        var scenes: [Scene]
        var area: Film.CropBox?
        var seconds: Double
        var rawChanges: Int = 0
    }

    static func difference(_ a: Grid, _ b: Grid, pixelThreshold: Int = 40) -> Double {
        guard a.w == b.w, a.h == b.h, !a.rgb.isEmpty else { return 0 }
        var changed = 0
        let n = a.w * a.h
        for i in 0..<n {
            let k = i * 3
            let d = abs(Int(a.rgb[k]) - Int(b.rgb[k])) + abs(Int(a.rgb[k + 1]) - Int(b.rgb[k + 1])) + abs(Int(a.rgb[k + 2]) - Int(b.rgb[k + 2]))
            if d > pixelThreshold { changed += 1 }
        }
        return Double(changed) / Double(n)
    }

    static func changes(_ grids: [Grid], minArea: Double = 0.015, minGap: Double = 0.75) -> [Double] {
        guard grids.count > 2 else { return [] }
        var out: [Double] = []
        for i in 1..<grids.count {
            guard difference(grids[i - 1], grids[i]) > minArea else { continue }
            if i >= 2, difference(grids[i - 2], grids[i - 1]) > minArea { continue }
            let later = grids[min(grids.count - 1, i + 2)]
            guard difference(grids[i - 1], later) > minArea else { continue }
            if let last = out.last, grids[i].time - last < minGap { continue }
            out.append(grids[i].time)
        }
        return out
    }

    static func spans(_ grids: [Grid], changes: [Double], duration: Double) -> [(start: Double, end: Double, middle: Grid)] {
        let bounds = [0] + changes + [duration]
        return zip(bounds, bounds.dropFirst()).compactMap { start, end in
            guard end - start > 0.05 else { return nil }
            let mid = (start + end) / 2
            guard let g = grids.min(by: { abs($0.time - mid) < abs($1.time - mid) }) else { return nil }
            return (start, end, g)
        }
    }

    static func area(_ middles: [Grid], pixelThreshold: Int = 40) -> Film.CropBox? {
        guard middles.count >= 2, let first = middles.first else { return nil }
        let w = first.w, h = first.h
        var counts = [Int](repeating: 0, count: w * h)
        for (a, b) in zip(middles, middles.dropFirst()) where a.w == w && b.w == w && a.h == h && b.h == h {
            for i in 0..<(w * h) {
                let k = i * 3
                let d = abs(Int(a.rgb[k]) - Int(b.rgb[k])) + abs(Int(a.rgb[k + 1]) - Int(b.rgb[k + 1])) + abs(Int(a.rgb[k + 2]) - Int(b.rgb[k + 2]))
                if d > pixelThreshold { counts[i] += 1 }
            }
        }
        let need = max(1, (middles.count - 1) / 3)
        var xs: [Int] = [], ys: [Int] = []
        for i in 0..<(w * h) where counts[i] >= need { xs.append(i % w); ys.append(i / w) }
        guard xs.count >= max(4, w * h / 200) else { return nil }
        xs.sort(); ys.sort()
        let lo = { (v: [Int]) in v[Int(Double(v.count - 1) * 0.02)] }
        let hi = { (v: [Int]) in v[Int(Double(v.count - 1) * 0.98)] }
        let x0 = max(0, lo(xs) - 1), x1 = min(w - 1, hi(xs) + 1)
        let y0 = max(0, lo(ys) - 1), y1 = min(h - 1, hi(ys) + 1)
        return Film.CropBox(x: Double(x0) / Double(w), y: Double(y0) / Double(h),
                               w: Double(x1 - x0 + 1) / Double(w), h: Double(y1 - y0 + 1) / Double(h)).clamped
    }

    static func color(_ g: Grid, in box: Film.CropBox?) -> String {
        let b = box ?? Film.CropBox(x: 0, y: 0, w: 1, h: 1)
        let x0 = Int(b.x * Double(g.w)), x1 = max(x0 + 1, Int(((b.x + b.w) * Double(g.w)).rounded()))
        let y0 = Int(b.y * Double(g.h)), y1 = max(y0 + 1, Int(((b.y + b.h) * Double(g.h)).rounded()))
        var r = 0, gr = 0, bl = 0, n = 0
        for y in y0..<min(y1, g.h) { for x in x0..<min(x1, g.w) {
            let k = (y * g.w + x) * 3
            r += Int(g.rgb[k]); gr += Int(g.rgb[k + 1]); bl += Int(g.rgb[k + 2]); n += 1
        } }
        guard n > 0 else { return "#000000" }
        return String(format: "#%02X%02X%02X", r / n, gr / n, bl / n)
    }

    static func rotated(_ g: Grid, quarterTurns: Int) -> Grid {
        let q = ((quarterTurns % 4) + 4) % 4
        guard q != 0 else { return g }
        let nw = q % 2 == 1 ? g.h : g.w, nh = q % 2 == 1 ? g.w : g.h
        var out = [UInt8](repeating: 0, count: g.rgb.count)
        for y in 0..<nh { for x in 0..<nw {
            let (sx, sy): (Int, Int)
            switch q {
            case 1: (sx, sy) = (y, g.h - 1 - x)
            case 2: (sx, sy) = (g.w - 1 - x, g.h - 1 - y)
            default: (sx, sy) = (g.w - 1 - y, x)
            }
            let s = (sy * g.w + sx) * 3, d = (y * nw + x) * 3
            out[d] = g.rgb[s]; out[d + 1] = g.rgb[s + 1]; out[d + 2] = g.rgb[s + 2]
        } }
        return Grid(time: g.time, w: nw, h: nh, rgb: out)
    }

    static func busiestArea(_ grids: [Grid]) -> Film.CropBox? {
        guard grids.count >= 3, let first = grids.first else { return nil }
        let w = first.w, h = first.h, n = w * h
        guard grids.allSatisfy({ $0.w == w && $0.h == h }) else { return nil }
        var spread = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var sum = SIMD3<Double>(0, 0, 0), sq = SIMD3<Double>(0, 0, 0)
            for g in grids {
                let v = SIMD3<Double>(Double(g.rgb[i * 3]), Double(g.rgb[i * 3 + 1]), Double(g.rgb[i * 3 + 2]))
                sum += v; sq += v * v
            }
            let c = Double(grids.count)
            let variance = sq / c - (sum / c) * (sum / c)
            spread[i] = (max(0, variance.x) + max(0, variance.y) + max(0, variance.z)).squareRoot()
        }
        guard let top = spread.max(), top > 20 else { return nil }
        var xs: [Int] = [], ys: [Int] = []
        for i in 0..<n where spread[i] >= top * 0.5 { xs.append(i % w); ys.append(i / w) }
        guard xs.count >= max(4, n / 200) else { return nil }
        xs.sort(); ys.sort()
        let lo = { (v: [Int]) in v[Int(Double(v.count - 1) * 0.02)] }
        let hi = { (v: [Int]) in v[Int(Double(v.count - 1) * 0.98)] }
        let x0 = max(0, lo(xs) - 1), x1 = min(w - 1, hi(xs) + 1)
        let y0 = max(0, lo(ys) - 1), y1 = min(h - 1, hi(ys) + 1)
        return Film.CropBox(x: Double(x0) / Double(w), y: Double(y0) / Double(h),
                               w: Double(x1 - x0 + 1) / Double(w), h: Double(y1 - y0 + 1) / Double(h)).clamped
    }

    static func steppingArea(_ grids: [Grid], pixelThreshold: Int = 24) -> Film.CropBox? {
        guard grids.count >= 3, let first = grids.first else { return nil }
        let w = first.w, h = first.h, n = w * h
        guard grids.allSatisfy({ $0.w == w && $0.h == h }) else { return nil }
        var moved = [Bool](repeating: false, count: grids.count)
        var jumpsPerCell = [Int](repeating: 0, count: n)
        var changesPerCell = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var changes = 0
            for t in 1..<grids.count {
                let a = grids[t - 1].rgb, b = grids[t].rgb, k = i * 3
                moved[t] = abs(Int(a[k]) - Int(b[k])) + abs(Int(a[k + 1]) - Int(b[k + 1])) + abs(Int(a[k + 2]) - Int(b[k + 2])) > pixelThreshold
                if moved[t] { changes += 1 }
            }
            changesPerCell[i] = changes
            guard changes >= 2 else { continue }
            var jumps = 0
            for t in 1..<grids.count where moved[t] {
                let before = t < 2 || !moved[t - 1]
                let after = (t + 1 >= grids.count || !moved[t + 1]) && (t + 2 >= grids.count || !moved[t + 2])
                if before && after { jumps += 1 }
            }
            jumpsPerCell[i] = jumps
        }
        let top = jumpsPerCell.sorted()[Int(Double(n - 1) * 0.97)]
        guard top >= 2 else { return nil }
        let picked = jumpsPerCell.map { $0 >= max(2, top / 2) }
        guard let block = Self.densestBlock(picked, w: w, h: h) else { return nil }
        return Self.trimmed(block, jumps: jumpsPerCell, changes: changesPerCell, w: w, h: h)
    }

    static func trimmed(_ box: Film.CropBox, jumps: [Int], changes: [Int], w: Int, h: Int) -> Film.CropBox {
        let x0 = Int((box.x * Double(w)).rounded()), x1 = min(w - 1, Int(((box.x + box.w) * Double(w)).rounded()) - 1)
        var y0 = Int((box.y * Double(h)).rounded()), y1 = min(h - 1, Int(((box.y + box.h) * Double(h)).rounded()) - 1)
        guard x1 > x0, y1 - y0 > 4 else { return box }
        func ratio(_ y: Int) -> Double {
            let j = (x0...x1).reduce(0) { $0 + jumps[y * w + $1] }, c = (x0...x1).reduce(0) { $0 + changes[y * w + $1] }
            return c > 0 ? Double(j) / Double(c) : 0
        }
        let median = (y0...y1).map(ratio).sorted()[(y1 - y0) / 2]
        while y1 - y0 > 4, ratio(y0) < median * 0.8 { y0 += 1 }
        while y1 - y0 > 4, ratio(y1) < median * 0.8 { y1 -= 1 }
        return Film.CropBox(x: box.x, y: Double(y0) / Double(h), w: box.w, h: Double(y1 - y0 + 1) / Double(h)).clamped ?? box
    }

    static func densestBlock(_ picked: [Bool], w: Int, h: Int) -> Film.CropBox? {
        guard picked.count == w * h, w > 0, h > 0 else { return nil }
        let rowShare = (0..<h).map { y in Double((0..<w).filter { picked[y * w + $0] }.count) / Double(w) }
        guard let best = rowShare.max(), best > 0.05 else { return nil }
        let dense = rowShare.map { $0 >= best * 0.5 }
        var runs: [(Int, Int)] = []
        var start: Int? = nil, gap = 0
        for y in 0..<h {
            if dense[y] { if start == nil { start = y }; gap = 0 }
            else if let s = start {
                gap += 1
                if gap > max(2, h / 50) { runs.append((s, y - gap)); start = nil; gap = 0 }
            }
        }
        if let s = start { runs.append((s, h - 1 - gap)) }
        guard var (y0, y1) = runs.max(by: { ($0.1 - $0.0) < ($1.1 - $1.0) }) else { return nil }
        let median = (y0...y1).map { rowShare[$0] }.sorted()[(y1 - y0) / 2]
        while y1 - y0 > 2, rowShare[y0] < median * 0.75 { y0 += 1 }
        while y1 - y0 > 2, rowShare[y1] < median * 0.75 { y1 -= 1 }
        let colShare = (0..<w).map { x in Double((y0...y1).filter { picked[$0 * w + x] }.count) / Double(y1 - y0 + 1) }
        guard let bestCol = colShare.max(), bestCol > 0 else { return nil }
        let cols = (0..<w).filter { colShare[$0] >= bestCol * 0.3 }
        guard let x0 = cols.first, let x1 = cols.last else { return nil }
        return Film.CropBox(x: Double(x0) / Double(w), y: Double(y0) / Double(h),
                               w: Double(x1 - x0 + 1) / Double(w), h: Double(y1 - y0 + 1) / Double(h)).clamped
    }

    static func refined(_ box: Film.CropBox, grids: [Grid], changes: [Double], pixelThreshold: Int = 24) -> Film.CropBox {
        guard changes.count >= 3, let g0 = grids.first else { return box }
        let w = g0.w, h = g0.h
        var x0 = Int((box.x * Double(w)).rounded()), x1 = min(w - 1, Int(((box.x + box.w) * Double(w)).rounded()) - 1)
        var y0 = Int((box.y * Double(h)).rounded()), y1 = min(h - 1, Int(((box.y + box.h) * Double(h)).rounded()) - 1)
        guard x1 - x0 > 4, y1 - y0 > 4 else { return box }
        let pairs: [(Grid, Grid)] = changes.compactMap { t in
            guard let before = grids.last(where: { $0.time < t - 0.01 }),
                  let after = grids.first(where: { $0.time >= t + 0.5 }) else { return nil }
            return (before, after)
        }
        guard pairs.count >= 3 else { return box }
        func moved(_ a: Grid, _ b: Grid, _ i: Int) -> Bool {
            let k = i * 3
            return abs(Int(a.rgb[k]) - Int(b.rgb[k])) + abs(Int(a.rgb[k + 1]) - Int(b.rgb[k + 1])) + abs(Int(a.rgb[k + 2]) - Int(b.rgb[k + 2])) > pixelThreshold
        }
        func rowRecall(_ y: Int) -> Double {
            let cells = (x0...x1).map { y * w + $0 }
            let hits = pairs.reduce(0) { n, p in n + cells.filter { moved(p.0, p.1, $0) }.count }
            return Double(hits) / Double(pairs.count * cells.count)
        }
        func colRecall(_ x: Int) -> Double {
            let cells = (y0...y1).map { $0 * w + x }
            let hits = pairs.reduce(0) { n, p in n + cells.filter { moved(p.0, p.1, $0) }.count }
            return Double(hits) / Double(pairs.count * cells.count)
        }
        let bounds = [grids.first!.time] + changes + [grids.last!.time + 1]
        var inScene: [(sample: Grid, middle: Grid)] = []
        for (start, end) in zip(bounds, bounds.dropFirst()) where end - start > 1.2 {
            let inner = grids.filter { $0.time > start + 0.5 && $0.time < end - 0.25 }
            guard inner.count >= 3 else { continue }
            let middle = inner[inner.count / 2]
            for g in inner where g.time != middle.time { inScene.append((g, middle)) }
        }
        func rowMotion(_ y: Int) -> Double {
            guard !inScene.isEmpty else { return 0 }
            let cells = (x0...x1).map { y * w + $0 }
            let hits = inScene.reduce(0) { n, p in n + cells.filter { moved(p.sample, p.middle, $0) }.count }
            return Double(hits) / Double(inScene.count * cells.count)
        }
        let rowMedian = (y0...y1).map(rowRecall).sorted()[(y1 - y0) / 2]
        let motionMedian = (y0...y1).map(rowMotion).sorted()[(y1 - y0) / 2]
        let restless = { (y: Int) in rowMotion(y) > max(0.08, motionMedian * 3) }
        while y1 - y0 > 4, rowRecall(y0) < rowMedian * 0.5 || restless(y0) { y0 += 1 }
        while y1 - y0 > 4, rowRecall(y1) < rowMedian * 0.5 || restless(y1) { y1 -= 1 }
        let still = { (y: Int) in rowRecall(y) < rowMedian * 0.1 }
        let reach = max(2, (y1 - y0) / 4)
        let outsideTop = (max(0, y0 - 3)..<y0).map(rowRecall)
        if !outsideTop.isEmpty, outsideTop.reduce(0, +) / Double(outsideTop.count) > rowMedian * 0.1,
           let s = (y0...min(y1 - 4, y0 + reach)).last(where: still) {
            y0 = s + 1
        }
        let outsideBottom = (y1 + 1..<min(h, y1 + 4)).map(rowRecall)
        if !outsideBottom.isEmpty, outsideBottom.reduce(0, +) / Double(outsideBottom.count) > rowMedian * 0.1,
           let s = (max(y0 + 4, y1 - reach)...y1).first(where: still) {
            y1 = s - 1
        }
        if y0 > 0, still(y0 - 1) { y0 -= 1 }
        if y1 < h - 1, still(y1 + 1) { y1 += 1 }
        let colMedian = (x0...x1).map(colRecall).sorted()[(x1 - x0) / 2]
        while x1 - x0 > 4, colRecall(x0) < colMedian * 0.5 { x0 += 1 }
        while x1 - x0 > 4, colRecall(x1) < colMedian * 0.5 { x1 -= 1 }
        return Film.CropBox(x: Double(x0) / Double(w), y: Double(y0) / Double(h),
                               w: Double(x1 - x0 + 1) / Double(w), h: Double(y1 - y0 + 1) / Double(h)).clamped ?? box
    }

    static func changed(_ a: Grid, _ b: Grid, in box: Film.CropBox?, pixelThreshold: Int = 24) -> Double {
        guard a.w == b.w, a.h == b.h, !a.rgb.isEmpty else { return 0 }
        let bx = box ?? Film.CropBox(x: 0, y: 0, w: 1, h: 1)
        let x0 = Int(bx.x * Double(a.w)), x1 = min(a.w, max(x0 + 1, Int(((bx.x + bx.w) * Double(a.w)).rounded())))
        let y0 = Int(bx.y * Double(a.h)), y1 = min(a.h, max(y0 + 1, Int(((bx.y + bx.h) * Double(a.h)).rounded())))
        var moved = 0, total = 0
        for y in y0..<y1 { for x in x0..<x1 {
            let k = (y * a.w + x) * 3
            let d = abs(Int(a.rgb[k]) - Int(b.rgb[k])) + abs(Int(a.rgb[k + 1]) - Int(b.rgb[k + 1])) + abs(Int(a.rgb[k + 2]) - Int(b.rgb[k + 2]))
            if d > pixelThreshold { moved += 1 }
            total += 1
        } }
        return total > 0 ? Double(moved) / Double(total) : 0
    }

    static func themeChanges(_ grids: [Grid], area: Film.CropBox?, share: Double = 0.15, hold: Double = 0.75) -> [Double] {
        guard grids.count > 2 else { return [] }
        let far = { (a: Grid, b: Grid) in changed(a, b, in: area) > share }
        var ref = grids[0]
        var out: [Double] = []
        var i = 1
        while i < grids.count {
            guard far(grids[i], ref) else { i += 1; continue }
            var j = i + 1, stable = true
            while j < grids.count, grids[j].time - grids[i].time < hold {
                if !far(grids[j], ref) || far(grids[j], grids[i]) { stable = false; break }
                j += 1
            }
            if stable, j > i + 1 {
                out.append(grids[i].time)
                ref = grids[j - 1]
                i = j
            } else {
                i += 1
            }
        }
        return out
    }

    @concurrent static func analyze(_ url: URL, perSecond: Double = 4, width: Int = 64) async throws -> Report {
        let (grids, duration) = try await sample(url, perSecond: perSecond, width: width)
        return report(grids, duration: duration)
    }

    @concurrent static func sample(_ url: URL, perSecond: Double = 4, width: Int = 64) async throws -> (grids: [Grid], duration: Double) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FilmEngine.Failure(message: "\(url.lastPathComponent) has no picture.")
        }
        let duration = try await asset.load(.duration).seconds
        let t = try await track.load(.preferredTransform)
        let angle = atan2(Double(t.b), Double(t.a)) * 180 / .pi
        let turns = Int((angle / 90).rounded())
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw FilmEngine.Failure(message: "\(url.lastPathComponent) could not be read: \(reader.error?.localizedDescription ?? "unknown error").")
        }
        var grids: [Grid] = []
        var next = 0.0
        while let sample = output.copyNextSampleBuffer() {
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time + 1e-6 >= next, let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            next = time + 1 / perSecond
            if let g = grid(pixels, time: time, width: width) { grids.append(rotated(g, quarterTurns: turns)) }
        }
        if reader.status == .failed {
            throw FilmEngine.Failure(message: "\(url.lastPathComponent) stopped reading: \(reader.error?.localizedDescription ?? "unknown error").")
        }
        return (grids, duration)
    }

    static func report(_ grids: [Grid], duration: Double) -> Report {
        let raw = changes(grids)
        let rough = steppingArea(grids) ?? busiestArea(grids)
        let roughChanges = themeChanges(grids, area: rough)
        let zone = rough.map { refined($0, grids: grids, changes: roughChanges) }
        let parts = spans(grids, changes: themeChanges(grids, area: zone), duration: duration)
        let scenes = parts.map { Scene(start: $0.start, end: $0.end, color: color($0.middle, in: zone)) }
        return Report(scenes: scenes, area: zone, seconds: duration, rawChanges: raw.count)
    }

    private static func grid(_ pixels: CVPixelBuffer, time: Double, width: Int) -> Grid? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels), row = CVPixelBufferGetBytesPerRow(pixels)
        guard w > 0, h > 0 else { return nil }
        let gw = width, gh = max(4, min(256, Int((Double(width) * Double(h) / Double(w)).rounded())))
        let p = base.assumingMemoryBound(to: UInt8.self)
        var rgb = [UInt8](repeating: 0, count: gw * gh * 3)
        let stepX = max(1, w / gw / 3), stepY = max(1, h / gh / 3)
        for gy in 0..<gh {
            let py = min(h - 1 - stepY, max(stepY, Int((Double(gy) + 0.5) * Double(h) / Double(gh))))
            for gx in 0..<gw {
                let px = min(w - 1 - stepX, max(stepX, Int((Double(gx) + 0.5) * Double(w) / Double(gw))))
                var r = 0, g = 0, b = 0
                for dy in -1...1 { for dx in -1...1 {
                    let s = (py + dy * stepY) * row + (px + dx * stepX) * 4
                    b += Int(p[s]); g += Int(p[s + 1]); r += Int(p[s + 2])
                } }
                let d = (gy * gw + gx) * 3
                rgb[d] = UInt8(r / 9); rgb[d + 1] = UInt8(g / 9); rgb[d + 2] = UInt8(b / 9)
            }
        }
        return Grid(time: time, w: gw, h: gh, rgb: rgb)
    }
}
