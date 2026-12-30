@preconcurrency import AVFoundation
import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import MediaAudioAnalysis
import MediaEngine
import MediaProject
import NemekaKit

nonisolated enum FilmEngine {

    struct Probe: Sendable, Equatable {
        var kind: String          // "video", "audio" ou "image"
        var seconds: Double
        var fpsNumerator: Int
        var fpsDenominator: Int
        var frames: Int
        var width: Int?
        var height: Int?
        var hasAudio: Bool
    }

    struct Failure: Error, LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "webp"]

    @concurrent static func probe(_ url: URL) async throws -> Probe {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw Failure(message: "No file at \(url.path).")
        }
        if imageTypes.contains(url.pathExtension.lowercased()) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
                throw Failure(message: "\(url.lastPathComponent) is not an image Nemeka can read.")
            }
            let fps = FrameRate(30, 1)
            return Probe(kind: "image", seconds: Media.imageMaximumSeconds, fpsNumerator: fps.numerator,
                         fpsDenominator: fps.denominator, frames: Int(Media.imageMaximumSeconds * 30),
                         width: w, height: h, hasAudio: false)
        }
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else { throw Failure(message: "\(url.lastPathComponent) has no length.") }
        let audio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        if let video = try await asset.loadTracks(withMediaType: .video).first {
            let size = try await video.load(.naturalSize).applying(try await video.load(.preferredTransform))
            let rate = Double(try await video.load(.nominalFrameRate))
            let fps = FrameRate(Int(((rate > 0 ? rate : 30) * 1_000).rounded()), 1_000)
            let frames = try await MediaFrames.sourceFrames(of: asset, fps: fps)
            return Probe(kind: "video", seconds: seconds, fpsNumerator: fps.numerator, fpsDenominator: fps.denominator,
                         frames: max(1, frames), width: Int(abs(size.width).rounded()), height: Int(abs(size.height).rounded()),
                         hasAudio: audio)
        }
        guard audio else { throw Failure(message: "\(url.lastPathComponent) has neither picture nor sound.") }
        let fps = FrameRate(30_000, 1_001)
        return Probe(kind: "audio", seconds: seconds, fpsNumerator: fps.numerator, fpsDenominator: fps.denominator,
                     frames: max(1, Int((seconds * fps.value).rounded(.down))), width: nil, height: nil, hasAudio: true)
    }

    /// Where the engine keeps what it can make again.
    static let root: URL = {
        let url = Folder.data.appending(path: ".engine", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: url.path).standardizedFileURL
    }()

    /// The path kept in the project: relative, so that the folder of the plugin can move.
    static func storedPath(_ url: URL, root: URL = root) -> String {
        let data = root.deletingLastPathComponent().standardizedFileURL.path + "/", path = url.standardizedFileURL.path
        if path.hasPrefix(data) { return "../" + path.dropFirst(data.count) }
        let depth = root.standardizedFileURL.pathComponents.filter { $0 != "/" }.count
        return String(repeating: "../", count: depth) + String(path.drop(while: { $0 == "/" }))
    }

    static func media(id: String, url: URL, probe: Probe) -> Media {
        var fields: [String: MediaProject.JSONValue] = [
            "id": .string(id), "path": .string(storedPath(url)), "kind": .string(probe.kind),
            "fps": FrameRate(probe.fpsNumerator, probe.fpsDenominator).json, "frames": .integer(probe.frames),
            "hasAudio": .bool(probe.hasAudio),
        ]
        if let w = probe.width { fields["width"] = .integer(w) }
        if let h = probe.height { fields["height"] = .integer(h) }
        return Media(fields: fields)
    }

    @concurrent nonisolated static func reversed(source: URL, range: ClosedRange<Double>, fps: Double) async throws -> (url: URL, probe: Probe) {
        let folder = root.deletingLastPathComponent().appendingPathComponent("files", isDirectory: true)
        let name = source.deletingPathExtension().lastPathComponent + "-reversed-" + UUID().uuidString.prefix(6) + ".mov"
        let out = try await MediaReverser.reverse(source: source, range: range, to: folder.appendingPathComponent(name), fps: fps)
        return (out.url, try await probe(out.url))
    }

    static func frames(_ seconds: Double, fps: FrameRate) -> Int { Int((seconds * fps.value).rounded()) }
    static func seconds(_ frames: Int, fps: FrameRate) -> Double { Double(frames) / fps.value }

    struct Shot: Sendable, Equatable, Identifiable {
        var number: Int?
        var id: String
        var track: String
        var trackKind: String
        var role: String
        var media: String?
        var file: String?
        var name: String
        var start: Double
        var length: Double
        var sourceStart: Double
        var text: String?
        var end: Double { start + length }
    }

    static func numberedTrack(_ project: MediaProject.Project) -> String {
        let used = Set(project.tracks.filter { !$0.items.isEmpty }.map(\.id))
        if used.contains("v1") || used.contains("v2") { return "v1" }
        return ["a2", "a1", "a3"].first { used.contains($0) } ?? "v1"
    }

    static func shots(_ project: MediaProject.Project) -> [Shot] {
        let fps = project.fps
        let names = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let numbered = numberedTrack(project)
        var out: [Shot] = []
        for track in project.tracks {
            let sorted = track.items.sorted { $0.at < $1.at }
            for (index, item) in sorted.enumerated() {
                let media = item.mediaID.flatMap { names[$0] }
                let sourceFPS = media?.fps ?? fps
                out.append(Shot(number: track.id == numbered ? index + 1 : nil, id: item.id, track: track.id,
                                trackKind: track.kind, role: track.role, media: item.mediaID,
                                file: media.map { root.appendingPathComponent($0.path).standardizedFileURL.path },
                                name: media?.fileName ?? (item.text.isEmpty ? item.id : item.text),
                                start: seconds(item.at, fps: fps), length: seconds(item.duration, fps: fps),
                                sourceStart: seconds(item.sourceIn, fps: sourceFPS),
                                text: track.kind == "text" ? item.text : nil))
            }
        }
        return out
    }

    static func length(_ project: MediaProject.Project) -> Double { seconds(project.duration, fps: project.fps) }

    static func preset(width: Int, height: Int) -> ExportPreset {
        switch (width, height) {
        case (1080, 1920): .tiktok
        case (1920, 1080): .youtube1080
        case (1080, 1080): .square
        case (1080, 1350): .feed4x5
        case (1080, 1440): .portrait3x4
        case (3840, 2160): .youtube4K
        default: .quickDraft
        }
    }

    @concurrent static func export(_ project: MediaProject.Project, to url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> (seconds: Double, bytes: Int64) {
        let snapshot = try await CompositionBuilder().build(project, root: root)
        let width = project["format"]?.object["width"]?.int ?? 1080
        let height = project["format"]?.object["height"]?.int ?? 1920
        let receipt = try await Exporter().export(snapshot, to: url,
                                                  settings: ExportSettings(preset: preset(width: width, height: height)), progress: progress)
        return (receipt.duration, receipt.bytes)
    }

    @concurrent static func stills(_ project: MediaProject.Project, at times: [Double], maxSide: Int = 640, asVideo: Bool = false) async throws -> [Double: Data] {
        let snapshot = try await CompositionBuilder().build(project, root: root, purpose: .preview)
        let generator = AVAssetImageGenerator(asset: snapshot.composition)
        generator.videoComposition = snapshot.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        var out: [Double: Data] = [:]
        for t in times {
            try Task.checkCancellation()
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image,
                  // As the page paints a video: beside it, the same picture must have the same tones.
                  let jpeg = jpeg(asVideo ? videoTones(image) ?? image : image) else { continue }
            out[t] = jpeg
        }
        return out
    }

    private static func videoTones(_ image: CGImage) -> CGImage? {
        guard let video = CGColorSpace(name: CGColorSpace.itur_709), let screen = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: video, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return c.makeImage()?.copy(colorSpace: screen)
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func sheet(_ frames: [(seconds: Double, jpeg: Data)], columns: Int = 4) -> Data? {
        let cells = frames.map { f -> MediaStills.Cell in
            let image = CGImageSourceCreateWithData(f.jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            return MediaStills.Cell(image: image, label: Film.clock(f.seconds), group: 0)
        }
        guard !cells.isEmpty, let image = MediaStills.sheet(cells, columns: min(columns, cells.count), longEdge: 480) else { return nil }
        return jpeg(image)
    }

    static func isBlack(_ jpeg: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return false }
        var sum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            sum += 0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])
        }
        return sum / Double(w * h) / 255 < 0.04
    }

    struct Hearing: Sendable, Equatable {
        var lufs: Double?
        var peakDb: Double?
        var longestSilence: Double
        var silences: [Silence]
        var levels: [Double] = []
        var window: Double = 0.1
    }

    struct Silence: Sendable, Equatable { var start: Double; var length: Double }

    static func silences(levels: [Double], window: Double, threshold: Double = -45, minimum: Double = 0.3) -> [Silence] {
        var out: [Silence] = []
        var start: Int?
        for (i, level) in (levels + [0]).enumerated() {
            if level < threshold, i < levels.count {
                if start == nil { start = i }
            } else if let s = start {
                let length = Double(i - s) * window
                if length >= minimum { out.append(Silence(start: Double(s) * window, length: length)) }
                start = nil
            }
        }
        return out
    }

    @concurrent static func listen(_ project: MediaProject.Project) async throws -> Hearing {
        let snapshot = try await CompositionBuilder().build(project, root: root)
        let caf = Preview.scratch.appendingPathComponent("nemeka-film-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: caf) }
        _ = try await Exporter().exportAudio(snapshot, to: caf)
        let sound = try await MediaStills.levels(url: caf)
        let quiet = sound.map { silences(levels: $0.levels, window: $0.window) } ?? []
        let channels = try readPCM(caf, limitSeconds: 1_800)
        let loud = try? LoudnessMeter.measure(channels)
        return Hearing(lufs: loud?.integratedLUFS, peakDb: sound?.peakDb,
                       longestSilence: quiet.map(\.length).max() ?? 0, silences: quiet,
                       levels: sound?.levels ?? [], window: sound?.window ?? 0.1)
    }

    @concurrent static func hearing(ofFile url: URL) async throws -> Hearing {
        let asset = AVURLAsset(url: url)
        let snapshotLess = try await asset.load(.duration).seconds
        guard snapshotLess > 0 else { throw Failure(message: "The exported file has no length.") }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure(message: "The exported file has no sound.") }
        let composition = AVMutableComposition()
        guard let lane = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure(message: "The sound could not be read.")
        }
        try lane.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [lane], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure(message: "The sound could not be read.") }
        var left: [Float] = [], right: [Float] = []
        while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetDataBuffer(sample) {
            let length = CMBlockBufferGetDataLength(buffer)
            var data = Data(count: length)
            _ = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            data.withUnsafeBytes { raw in
                let f = raw.bindMemory(to: Float.self)
                var i = 0
                while i + 1 < f.count { left.append(f[i]); right.append(f[i + 1]); i += 2 }
            }
            if left.count > 48_000 * 1_800 { break }
        }
        let loud = try? LoudnessMeter.measure([left, right])
        let sound = try await MediaStills.levels(url: url)
        let quiet = sound.map { silences(levels: $0.levels, window: $0.window) } ?? []
        return Hearing(lufs: loud?.integratedLUFS, peakDb: sound?.peakDb, longestSilence: quiet.map(\.length).max() ?? 0,
                       silences: quiet, levels: sound?.levels ?? [], window: sound?.window ?? 0.1)
    }

    @concurrent static func silences(of project: MediaProject.Project, threshold: Double, minimum: Double) async throws -> [Silence] {
        let h = try await listen(project)
        return silences(levels: h.levels, window: h.window, threshold: threshold, minimum: minimum)
    }

    @concurrent static func soloLUFS(_ project: MediaProject.Project, track: String) async throws -> Double? {
        var solo = project
        solo.tracks = project.tracks.map { t in var t = t; if t.id != track { t.items = [] }; return t }
        guard solo.tracks.contains(where: { $0.id == track && !$0.items.isEmpty }) else { return nil }
        let h = try await listen(solo)
        return h.lufs
    }

    static func bars(levels: [Double], count: Int) -> [Float] {
        guard !levels.isEmpty, count > 0 else { return [] }
        return (0..<count).map { i in
            let a = i * levels.count / count, b = max(a + 1, (i + 1) * levels.count / count)
            let peak = levels[a..<min(b, levels.count)].max() ?? -120
            return Float(max(0, min(1, (peak + 60) / 60)))
        }
    }

    @concurrent static func exportAudioOnly(_ project: MediaProject.Project, to url: URL) async throws -> (seconds: Double, bytes: Int64) {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw Failure(message: "\(url.lastPathComponent) already exists.") }
        var soundOnly = project
        for track in project.tracks where track.kind != "audio" {
            for item in track.items { soundOnly = try soundOnly.applying(.delete(item: item.id, ripple: false)).project }
        }
        let snapshot = try await CompositionBuilder().build(soundOnly, root: root)
        guard let session = AVAssetExportSession(asset: snapshot.composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure(message: "This Mac cannot export this sound as M4A.")
        }
        session.audioMix = snapshot.audioMix
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial.m4a")
        try? FileManager.default.removeItem(at: partial)
        try await session.export(to: partial, as: .m4a)
        do { try FileManager.default.moveItem(at: partial, to: url) } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return (seconds, bytes)
    }

    @concurrent static func voiceFeatures(_ project: MediaProject.Project, ranges: [(start: Double, end: Double)]) async throws -> [[Double]?] {
        let caf = Preview.scratch.appendingPathComponent("nemeka-voices-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: caf) }
        _ = try await exportAudioFile(project, to: caf)
        let channels = try readPCM(caf, limitSeconds: 3 * 3600)
        guard let first = channels.first, !first.isEmpty else { throw Failure(message: "The film has no sound to listen to.") }
        var mono = first
        if channels.count > 1 {
            for c in channels.dropFirst() where c.count == mono.count { vDSP_vadd(mono, 1, c, 1, &mono, 1, vDSP_Length(mono.count)) }
            var scale = 1 / Float(channels.count)
            vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(mono.count))
        }
        let rate = (try? AVAudioFile(forReading: caf).processingFormat.sampleRate) ?? 48_000
        return ranges.map { FilmSpeakers.features(mono, rate: rate, from: $0.start, to: $0.end) }
    }

    @concurrent static func exportAudioFile(_ project: MediaProject.Project, to url: URL) async throws -> URL {
        let snapshot = try await CompositionBuilder().build(project, root: root)
        return try await Exporter().exportAudio(snapshot, to: url).url
    }

    /// The voice for the dictation: 16 kHz, one channel, a file any engine reads.
    @concurrent static func voiceFile(_ project: MediaProject.Project, through caf: URL, to wav: URL) async throws {
        _ = try await exportAudioFile(project, to: caf)
        let from = try AVAudioFile(forReading: caf)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: from.processingFormat, to: format) else { throw Failure(message: "The sound could not be read.") }
        let to = try AVAudioFile(forWriting: wav, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000) else { throw Failure(message: "The sound could not be read.") }
            var wrong: NSError?
            let status = converter.convert(to: out, error: &wrong) { n, state in
                guard let b = AVAudioPCMBuffer(pcmFormat: from.processingFormat, frameCapacity: n), (try? from.read(into: b, frameCount: n)) != nil, b.frameLength > 0 else { state.pointee = .endOfStream; return nil }
                state.pointee = .haveData
                return b
            }
            if status == .error { throw wrong ?? Failure(message: "The sound could not be read.") }
            if out.frameLength > 0 { try to.write(from: out) }
            if status == .endOfStream { return }
        }
    }

    static func readPCM(_ url: URL, limitSeconds: Double) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let total = AVAudioFrameCount(min(Double(file.length), limitSeconds * format.sampleRate))
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total) else { return [] }
        try file.read(into: buffer, frameCount: total)
        guard let data = buffer.floatChannelData else { throw Failure(message: "The sound could not be read as numbers.") }
        return (0..<Int(format.channelCount)).map { c in Array(UnsafeBufferPointer(start: data[c], count: Int(buffer.frameLength))) }
    }
}
