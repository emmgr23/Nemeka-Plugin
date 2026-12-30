import Accelerate
import Foundation

nonisolated enum FilmSpeakers {
    static let palette = ["#4DB8FF", "#FF9F5A", "#7EE081", "#C9A0FF"]
    static let maxSpeakers = 4

    static func features(_ samples: [Float], rate: Double, from: Double, to: Double) -> [Double]? {
        let step = max(1, Int((rate / 12_000).rounded()))
        let r = rate / Double(step)
        let a = max(0, Int(from * rate)), b = min(samples.count, Int(to * rate))
        guard b - a > Int(0.2 * rate) else { return nil }
        var x: [Float] = []
        x.reserveCapacity((b - a) / step + 1)
        var i = a
        while i < b { x.append(samples[i]); i += step }

        let frame = Int(0.04 * r), hop = Int(0.02 * r)
        let minLag = Int(r / 400), maxLag = Int(r / 70)
        guard x.count > frame + maxLag else { return nil }
        var rmsAll: [Float] = []
        var starts: [Int] = []
        var s = 0
        while s + frame + maxLag < x.count {
            var rms: Float = 0
            x.withUnsafeBufferPointer { p in vDSP_rmsqv(p.baseAddress! + s, 1, &rms, vDSP_Length(frame)) }
            rmsAll.append(rms); starts.append(s); s += hop
        }
        guard let loudest = rmsAll.max(), loudest > 1e-4 else { return nil }

        var pitches: [Double] = [], zcrs: [Double] = [], lows: [Double] = []
        for (k, s) in starts.enumerated() where rmsAll[k] > loudest * 0.15 {
            var energy: Float = 0
            x.withUnsafeBufferPointer { p in vDSP_svesq(p.baseAddress! + s, 1, &energy, vDSP_Length(frame)) }
            guard energy > 0 else { continue }
            var values = [Float](repeating: 0, count: maxLag + 2)
            x.withUnsafeBufferPointer { p in
                for lag in minLag...(maxLag + 1) {
                    var dot: Float = 0
                    vDSP_dotpr(p.baseAddress! + s, 1, p.baseAddress! + s + lag, 1, &dot, vDSP_Length(frame))
                    values[lag] = dot / energy
                }
            }
            let best = values[minLag...maxLag].max() ?? 0
            var bestLag = 0
            for lag in max(minLag, 1)...maxLag where values[lag] >= best * 0.85 && values[lag] >= values[lag - 1] && values[lag] >= values[lag + 1] {
                bestLag = lag
                break
            }
            guard best > 0.45, bestLag > 0 else { continue }
            pitches.append(r / Double(bestLag))
            var crossings = 0
            for j in (s + 1)..<(s + frame) where (x[j - 1] < 0) != (x[j] < 0) { crossings += 1 }
            zcrs.append(Double(crossings) / Double(frame))
            let alpha = Float(1 - exp(-2 * Double.pi * 300 / r))
            var y: Float = 0, low: Float = 0
            for j in s..<(s + frame) { y += alpha * (x[j] - y); low += y * y }
            lows.append(Double(low / energy))
        }
        guard pitches.count >= max(3, Int(0.3 / 0.02 / 2)) else { return nil }
        return [log2(median(pitches)), median(zcrs), median(lows)]
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? 0 : s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func cluster(_ vectors: [[Double]?], count: Int? = nil) -> [Int?] {
        let known = vectors.enumerated().compactMap { i, v in v.map { (i, $0) } }
        guard !known.isEmpty else { return vectors.map { _ in nil } }
        let dims = known[0].1.count
        var norm = known.map(\.1)
        for d in 0..<dims {
            let col = norm.map { $0[d] }
            let mean = col.reduce(0, +) / Double(col.count)
            let sd = sqrt(col.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(col.count))
            let weight = d == 0 ? 2.0 : 1.0
            for i in norm.indices { norm[i][d] = sd > 1e-9 ? (norm[i][d] - mean) / sd * weight : 0 }
        }
        let pitchSpan = (known.map { $0.1[0] }.max() ?? 0) - (known.map { $0.1[0] }.min() ?? 0)
        var labels: [Int]
        if let count { labels = kmeans(norm, k: max(1, min(count, norm.count))) }
        else if norm.count < 3 || pitchSpan < 1.0 / 6 { labels = Array(repeating: 0, count: norm.count) }
        else {
            labels = Array(repeating: 0, count: norm.count)
            var bestScore = 0.5
            for k in 2...min(maxSpeakers, norm.count - 1) {
                let l = kmeans(norm, k: k)
                let score = silhouette(norm, l)
                if score > bestScore + 0.03 * Double(k - 2) { bestScore = score; labels = l }
            }
        }
        var order: [Int: Int] = [:]
        for l in labels where order[l] == nil { order[l] = order.count }
        var out: [Int?] = vectors.map { _ in nil }
        for (n, (i, _)) in known.enumerated() { out[i] = order[labels[n]] }
        return out
    }

    static func windows(_ turns: [(start: Double, end: Double)], size: Double = 1.5) -> [(start: Double, end: Double)] {
        turns.flatMap { t -> [(start: Double, end: Double)] in
            let n = max(1, Int(((t.end - t.start) / size).rounded()))
            let step = (t.end - t.start) / Double(n)
            return (0..<n).map { (t.start + Double($0) * step, t.start + Double($0 + 1) * step) }
        }
    }

    static func label(start: Double, end: Double, turns: [(start: Double, end: Double)], labels: [Int?]) -> Int? {
        var spoken: [Int: Double] = [:]
        for (i, t) in turns.enumerated() {
            guard let l = labels[i] else { continue }
            let o = min(end, t.end) - max(start, t.start)
            if o > 0 { spoken[l, default: 0] += o }
        }
        if let best = spoken.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) { return best.key }
        let mid = (start + end) / 2
        return turns.indices.filter { labels[$0] != nil }
            .min { abs((turns[$0].start + turns[$0].end) / 2 - mid) < abs((turns[$1].start + turns[$1].end) / 2 - mid) }
            .flatMap { labels[$0] }
    }

    static func kmeans(_ x: [[Double]], k: Int) -> [Int] {
        guard k > 1 else { return Array(repeating: 0, count: x.count) }
        guard x.count > k else { return Array(x.indices) }
        func dist(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +) }
        var centers = [x[0]]
        while centers.count < k {
            let far = x.max { a, b in centers.map { dist(a, $0) }.min()! < centers.map { dist(b, $0) }.min()! }!
            centers.append(far)
        }
        var labels = Array(repeating: 0, count: x.count)
        for _ in 0..<40 {
            let next = x.map { p in centers.indices.min { dist(p, centers[$0]) < dist(p, centers[$1]) }! }
            if next == labels, centers.count == k { break }
            labels = next
            for c in 0..<k {
                let members = x.indices.filter { labels[$0] == c }.map { x[$0] }
                guard !members.isEmpty else { continue }
                centers[c] = (0..<members[0].count).map { d in members.map { $0[d] }.reduce(0, +) / Double(members.count) }
            }
        }
        return labels
    }

    static func silhouette(_ x: [[Double]], _ labels: [Int]) -> Double {
        func dist(_ a: [Double], _ b: [Double]) -> Double { sqrt(zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +)) }
        let groups = Set(labels)
        guard groups.count > 1 else { return 0 }
        var total = 0.0
        for i in x.indices {
            let own = x.indices.filter { $0 != i && labels[$0] == labels[i] }
            guard !own.isEmpty else { continue }
            let a = own.map { dist(x[i], x[$0]) }.reduce(0, +) / Double(own.count)
            let b = groups.filter { $0 != labels[i] }.map { g -> Double in
                let other = x.indices.filter { labels[$0] == g }
                return other.map { dist(x[i], x[$0]) }.reduce(0, +) / Double(other.count)
            }.min() ?? 0
            total += (b - a) / max(a, b, 1e-9)
        }
        return total / Double(x.count)
    }
}

nonisolated struct FilmSpeaker: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var color: String
}

nonisolated struct FilmSpeakerOptions: Codable, Equatable, Sendable {
    var colorCaptions = true
    var namesInSRT = true
    var nameOnScreen = false

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        colorCaptions = try c.decodeIfPresent(Bool.self, forKey: .colorCaptions) ?? true
        namesInSRT = try c.decodeIfPresent(Bool.self, forKey: .namesInSRT) ?? true
        nameOnScreen = try c.decodeIfPresent(Bool.self, forKey: .nameOnScreen) ?? false
    }
}
