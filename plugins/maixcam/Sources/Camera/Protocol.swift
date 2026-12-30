import Foundation
import NemekaKit

/// THE SERVICE OF THE CAMERA, the one MaixVision talks to: a WebSocket on port 7899. A frame is a mark, a length, a version, a command, its content and a checksum.
nonisolated struct MaixFrame: Equatable, Sendable {
    enum Command: UInt8, Sendable {
        case auth = 1, authAnswer, run, runAnswer, output, picture, stop, stopAnswer, finished, message
        case heartbeat
        case askInfo, info
        case pictures, picturesAnswer
        case install, installProgress
        case runProject
    }

    var raw: UInt8
    var payload: Data
    var command: Command? { Command(rawValue: raw) }

    init(_ command: Command, _ payload: Data = Data()) { raw = command.rawValue; self.payload = payload }
    init(raw: UInt8, payload: Data) { self.raw = raw; self.payload = payload }

    static let head = Data([0xAC, 0xBE, 0xCB, 0xCA])

    var encoded: Data {
        var d = Self.head
        withUnsafeBytes(of: UInt32(payload.count + 3).littleEndian) { d.append(contentsOf: $0) }
        d.append(0)
        d.append(raw)
        d.append(payload)
        d.append(Self.sum(d))
        return d
    }

    static func sum(_ d: Data) -> UInt8 { d.withUnsafeBytes { $0.reduce(0, &+) } }

    var accepted: Bool { payload.first == 1 }
    var reason: String { String(decoding: payload.dropFirst(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Frames out of a stream: cut, glued or damaged. A picture is taken even when its checksum is wrong, as the camera counts it.
nonisolated struct MaixReader: Sendable {
    private var waiting = Data()

    mutating func take(_ data: Data) -> [MaixFrame] {
        waiting.append(data)
        var out: [MaixFrame] = []
        while let head = waiting.range(of: MaixFrame.head) {
            let i = head.lowerBound
            guard waiting.endIndex - i >= 8 else { break }
            let length = (0..<4).reduce(0) { $0 | Int(waiting[i + 4 + $1]) << (8 * $1) }
            guard (3...64_000_000).contains(length) else { waiting.removeSubrange(..<head.upperBound); continue }
            let end = i + 8 + length
            guard waiting.endIndex >= end else { break }
            let frame = waiting[i..<end]
            let raw = frame[i + 9]
            if raw == MaixFrame.Command.picture.rawValue || MaixFrame.sum(frame.dropLast()) == frame.last {
                out.append(MaixFrame(raw: raw, payload: Data(frame[(i + 10)..<(end - 1)])))
                waiting.removeSubrange(..<end)
            } else {
                waiting.removeSubrange(..<head.upperBound)
            }
        }
        if waiting.range(of: MaixFrame.head) == nil, waiting.count > 3 { waiting = Data(waiting.suffix(3)) }
        return out
    }
}

/// What the camera says of itself. Its answer also holds a key of its maker: it is not read.
nonisolated struct MaixInfo: Codable, Equatable, Sendable {
    var maixpy: String
    var system: String
    var device: String

    static func read(_ payload: Data) -> MaixInfo? {
        struct Wire: Decodable { var maixpyVer: String?, sysVer: String?, device: String? }
        guard let w = try? JSONDecoder().decode(Wire.self, from: payload), let v = w.maixpyVer, !v.isEmpty else { return nil }
        return MaixInfo(maixpy: v, system: w.sysVer ?? "", device: w.device ?? "")
    }

    var model: String {
        let rest = device.dropFirst(7).trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
        return device.lowercased().hasPrefix("maixcam") ? (rest.isEmpty ? "MaixCAM" : "MaixCAM " + rest) : device
    }
}

/// WHAT A PROGRAM PRINTS, without the drivers of the camera: hundreds of lines before the first useful one.
nonisolated struct MaixOutput: Sendable {
    private var bytes = Data()
    private var partial = ""
    private var hushed = false

    mutating func take(_ data: Data) -> [String] {
        bytes.append(data)
        var keep = 0
        for back in 1...3 where bytes.count >= back {
            let b = bytes[bytes.endIndex - back]
            if b & 0xC0 == 0x80 { continue }
            let need = b & 0xE0 == 0xC0 ? 2 : b & 0xF0 == 0xE0 ? 3 : b & 0xF8 == 0xF0 ? 4 : 1
            if need > back { keep = back }
            break
        }
        let text = String(decoding: bytes.dropLast(keep), as: UTF8.self)
        bytes = Data(bytes.suffix(keep))
        var new: [String] = []
        TerminalText.apply(text, lines: &new, partial: &partial)
        return sift(new)
    }

    mutating func end() -> [String] {
        let last = partial.isEmpty ? [] : sift([partial])
        self = MaixOutput()
        return last
    }

    private mutating func sift(_ new: [String]) -> [String] {
        var out: [String] = []
        for line in new {
            if line.hasPrefix("-- [I]") || line.hasPrefix("-- [D]") || line.hasPrefix("[SAMPLE") || Self.lensDriver(line) { hushed = true; continue }
            if hushed, line.isEmpty || line.hasPrefix("\t") { continue }
            if line.contains("onnxruntime"), line.contains("device_discovery") { continue }
            hushed = false
            out.append(line)
        }
        return out
    }

    static func lensDriver(_ line: String) -> Bool {
        guard line.hasPrefix("[COMM_ISP]") || line.hasPrefix("AX_VIN_") || line.hasPrefix("i2c_init: ") else { return false }
        return line.range(of: "fail|error|0x[0-9a-f]", options: [.regularExpression, .caseInsensitive]) == nil
    }
}

/// WHAT A PROGRAM TOUCHES, in the words of the person who will be asked.
nonisolated enum MaixGuard {
    static func touches(_ code: String) -> [String] {
        let rules: [(String, String)] = [
            (#"os\.(system|popen|exec\w*|spawn\w*)\s*\(|\bsubprocess\b|\bpty\."#, "It runs system commands on the camera."),
            (#"os\.(remove|unlink|rmdir|removedirs|rename|truncate)\s*\(|shutil\.(rmtree|move)|\.unlink\(|fs\.(remove|rename)\w*\("#, "It deletes or moves files on the camera."),
            (#"["'](/boot|/etc|/usr|/lib|/opt|/maixapp/(apps|auto_start|sys_conf))"#, "It touches the camera's own system files or apps."),
            (#"\bwifi\b[\s\S]*\.(connect|disconnect|start_ap)\s*\("#, "It changes the camera's Wi-Fi."),
            (#"\b(sys\.)?(reboot|poweroff)\s*\("#, "It restarts the camera or switches it off."),
        ]
        return rules.filter { code.range(of: $0.0, options: .regularExpression) != nil }.map(\.1)
    }

    static func readsWifiPassword(_ code: String) -> Bool {
        code.range(of: #"/boot/(configs|wifi|wpa)|wpa_supplicant|/etc/(NetworkManager|hostapd)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
