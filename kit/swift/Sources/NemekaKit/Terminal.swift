import Foundation

/// WHAT A PROGRAM WRITES, MADE READABLE: no colour codes, a line written over keeps its last state, whole lines, whole characters.
public nonisolated enum TerminalText {
    public static func apply(_ chunk: String, lines: inout [String], partial: inout String) {
        var i = chunk.unicodeScalars.startIndex
        let s = chunk.unicodeScalars
        while i < s.endIndex {
            let c = s[i]
            switch c {
            case "\u{1B}":
                let next = s.index(after: i)
                guard next < s.endIndex else { i = next; continue }
                if s[next] == "[" {
                    var j = s.index(after: next)
                    while j < s.endIndex, !(0x40...0x7E).contains(s[j].value) { j = s.index(after: j) }
                    i = j < s.endIndex ? s.index(after: j) : j
                } else if s[next] == "]" {
                    var j = s.index(after: next)
                    while j < s.endIndex, s[j] != "\u{07}" {
                        if s[j] == "\u{1B}", s.index(after: j) < s.endIndex, s[s.index(after: j)] == "\\" { j = s.index(after: j); break }
                        j = s.index(after: j)
                    }
                    i = j < s.endIndex ? s.index(after: j) : j
                } else {
                    i = s.index(after: next)
                }
                continue
            case "\n":
                lines.append(partial); partial = ""
            case "\r":
                var next = s.index(after: i)
                while next < s.endIndex, s[next] == "\r" { next = s.index(after: next) }
                if next >= s.endIndex || s[next] == "\n" { break }
                partial = ""
            case "\u{08}":
                if !partial.isEmpty { partial.removeLast() }
            case "\u{07}", "\u{00}":
                break
            default:
                if c.value < 0x20 && c != "\t" { break }
                partial.unicodeScalars.append(c)
            }
            i = s.index(after: i)
        }
    }

    public static func decode(_ data: Data) -> (text: String, rest: Data) {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return ("", Data()) }
        var cut = bytes.count
        for back in 1...min(3, bytes.count) {
            let b = bytes[bytes.count - back]
            if b & 0xC0 == 0xC0 {
                let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : 2
                if back < need { cut = bytes.count - back }
                break
            }
            if b & 0x80 == 0 { break }
        }
        return (String(decoding: bytes[..<cut], as: UTF8.self), Data(bytes[cut...]))
    }
}
