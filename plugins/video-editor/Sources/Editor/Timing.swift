import Foundation

nonisolated enum FilmTiming {
    static let maxChars = 40

    static func phrases(_ text: String, maxChars: Int = maxChars) -> [String] {
        var sentences: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ".?!…".contains(ch) {
                let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { sentences.append(t) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences.flatMap { split($0, maxChars: maxChars) }
    }

    private static func split(_ s: String, maxChars: Int) -> [String] {
        guard s.count > maxChars else { return [s] }
        let chars = Array(s)
        let middle = chars.count / 2
        let commas = chars.indices.filter { ",;:".contains(chars[$0]) && $0 > 3 && $0 < chars.count - 4 }
        let spaces = chars.indices.filter { chars[$0] == " " }
        let cut: Int
        if let c = commas.min(by: { abs($0 - middle) < abs($1 - middle) }), abs(c - middle) < chars.count / 3 { cut = c + 1 }
        else if let sp = spaces.min(by: { abs($0 - middle) < abs($1 - middle) }) { cut = sp }
        else { return [s] }
        let left = String(chars[..<cut]).trimmingCharacters(in: .whitespaces)
        let right = String(chars[cut...]).trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return [s] }
        return split(left, maxChars: maxChars) + split(right, maxChars: maxChars)
    }

    static func speech(silences: [(start: Double, length: Double)], length: Double) -> [(start: Double, end: Double)] {
        var out: [(Double, Double)] = []
        var t = 0.0
        for s in silences.sorted(by: { $0.start < $1.start }) {
            if s.start - t > 0.15 { out.append((t, s.start)) }
            t = max(t, s.start + s.length)
        }
        if length - t > 0.15 { out.append((t, length)) }
        return out
    }

    static func timed(_ text: String, speech: [(start: Double, end: Double)], maxGroup: Int = 8) -> [VoiceSegment] {
        let parts = phrases(text)
        let turns = speech.filter { $0.end > $0.start }
        guard !parts.isEmpty, !turns.isEmpty else { return [] }
        let w = parts.map { Double(max(1, $0.filter { !$0.isWhitespace }.count)) }
        let d = turns.map { $0.end - $0.start }
        let rate = w.reduce(0, +) / max(0.001, d.reduce(0, +))
        let n = parts.count, m = turns.count
        enum Step { case phrasesInTurn(Int), phraseOverTurns(Int), emptyTurn }
        var cost = Array(repeating: Array(repeating: Double.infinity, count: m + 1), count: n + 1)
        var back = Array(repeating: Array(repeating: (i: 0, j: 0, step: Step.emptyTurn), count: m + 1), count: n + 1)
        cost[0][0] = 0
        func sq(_ x: Double) -> Double { x * x }
        for i in 0...n {
            for j in 0...m where cost[i][j] < .infinity {
                let here = cost[i][j]
                if j < m {
                    var letters = 0.0
                    for a in 1...max(1, min(maxGroup, n - i)) where i + a <= n {
                        letters += w[i + a - 1]
                        let c = here + sq(letters / rate - d[j])
                        if c < cost[i + a][j + 1] { cost[i + a][j + 1] = c; back[i + a][j + 1] = (i, j, .phrasesInTurn(a)) }
                    }
                    let e = here + sq(d[j]) + 0.5
                    if e < cost[i][j + 1] { cost[i][j + 1] = e; back[i][j + 1] = (i, j, .emptyTurn) }
                }
                if i < n, m - j >= 2 {
                    var spoken = d[j]
                    for b in 2...min(maxGroup, m - j) {
                        spoken += d[j + b - 1]
                        let c = here + sq(w[i] / rate - spoken)
                        if c < cost[i + 1][j + b] { cost[i + 1][j + b] = c; back[i + 1][j + b] = (i, j, .phraseOverTurns(b)) }
                    }
                }
            }
        }
        guard cost[n][m] < .infinity else { return [] }
        var steps: [(i: Int, j: Int, step: Step)] = []
        var (i, j) = (n, m)
        while i > 0 || j > 0 {
            let b = back[i][j]
            steps.append(b)
            (i, j) = (b.i, b.j)
        }
        var out: [VoiceSegment] = []
        for st in steps.reversed() {
            switch st.step {
            case .emptyTurn: continue
            case .phraseOverTurns(let b):
                out.append(VoiceSegment(start: turns[st.j].start, end: turns[st.j + b - 1].end, text: parts[st.i]))
            case .phrasesInTurn(let a):
                let t = turns[st.j]
                let total = w[st.i..<(st.i + a)].reduce(0, +)
                var at = t.start
                for k in 0..<a {
                    let len = (t.end - t.start) * w[st.i + k] / total
                    out.append(VoiceSegment(start: at, end: k == a - 1 ? t.end : at + len, text: parts[st.i + k]))
                    at += len
                }
            }
        }
        for k in out.indices {
            if k > 0 { out[k].start = max(out[k].start, out[k - 1].end) }
            if out[k].end - out[k].start < 0.5 { out[k].end = out[k].start + 0.5 }
        }
        return out
    }
}
