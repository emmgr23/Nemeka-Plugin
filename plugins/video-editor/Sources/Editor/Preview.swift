@preconcurrency import AVFoundation
import CryptoKit
import Foundation
import MediaEngine
import MediaProject
import NemekaKit

/// WHAT THE PAGE PLAYS: the film as it will be exported, in pieces of three seconds made when they are needed, and its sound in one file.
/// A piece is named after what it shows: changing one shot makes only the pieces it is in again.
nonisolated enum Preview {
    static let piece = 3.0
    static let folder = Folder.data.appending(path: ".cache", directoryHint: .isDirectory)
    static let side = 960.0
    /// The temporary folder of the Mac is closed to a plugin: it has its own.
    static var scratch: URL { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); return folder }

    static func key(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{1}").utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private static func said(_ v: some Encodable) -> String {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? UUID().uuidString
    }

    /// One name per piece. Pure on the project.
    static func pieces(_ p: MediaProject.Project) -> [String] {
        let length = FilmEngine.length(p), step = FilmEngine.frames(piece, fps: p.fps)
        guard length > 0, step > 0, p.tracks.contains(where: { $0.kind == "video" && !$0.items.isEmpty }) else { return [] }
        let files = Dictionary(p.media.map { ($0.id, $0.path) }) { a, _ in a }
        let frame = said(p["format"])
        let tracks = p.tracks.filter { $0.kind != "audio" }.map { t in t.items.sorted { $0.at < $1.at }.map { (it: $0, text: said($0.fields.filter { !["volumeDb", "fadeIn", "fadeOut", "muted", "id", "at", "speaker", "linkedAudio"].contains($0.key) })) } }
        return (0..<Int((Double(p.duration) / Double(step)).rounded(.up))).map { i in
            let a = i * step, b = min(p.duration, a + step)
            var parts = [frame, "\(b - a)"]
            for (n, items) in tracks.enumerated() {
                for x in items where x.it.end > a && x.it.at < b { parts.append("\(n) \(x.it.at - a) \(files[x.it.mediaID ?? ""] ?? "") \(x.text)") }
            }
            return key(parts + ["2"])
        }
    }

    /// The name of its sound: the subtitles do not change it.
    static func mix(_ p: MediaProject.Project) -> String {
        let files = Dictionary(p.media.map { ($0.id, $0.path) }) { a, _ in a }
        return key(["mix", "\(p.duration)"] + p.tracks.filter { $0.kind != "text" }.flatMap { t in
            [said(t.fields.filter { $0.key != "items" })] + t.items.map { said($0.fields.filter { !["keyframes", "id", "label"].contains($0.key) }) + (files[$0.mediaID ?? ""] ?? "") }
        })
    }

    private static func ready(_ name: String) -> URL? {
        let f = folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return f
    }

    /// Written aside then put in place: a piece cut short is never played.
    static func write(_ data: Data, _ name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: name), options: .atomic)
    }

    /// The cache keeps the last gigabyte.
    static func sweep(limit: Int = 1_000_000_000) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).map { f -> (URL, Date, Int) in
            let v = try? f.resourceValues(forKeys: keys)
            return (f, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var sum = 0
        for f in files { sum += f.2; if sum > limit { try? FileManager.default.removeItem(at: f.0) } }
    }

    private static let builder = CompositionBuilder()

    @concurrent static func picture(_ p: MediaProject.Project, _ i: Int) async throws -> String {
        let names = pieces(p)
        guard names.indices.contains(i) else { throw FilmEngine.Failure(message: "The film is shorter than that.") }
        let name = names[i] + ".mp4"
        if ready(name) != nil { return name }
        let snapshot = try await builder.build(p, root: FilmEngine.root, purpose: .preview)
        let step = FilmEngine.frames(piece, fps: p.fps), scale = CMTimeScale(p.fps.numerator), one = Int64(p.fps.denominator)
        let from = CMTime(value: Int64(i * step) * one, timescale: scale), to = CMTime(value: Int64(min(p.duration, (i + 1) * step)) * one, timescale: scale)
        let reader = try AVAssetReader(asset: snapshot.composition)
        reader.timeRange = CMTimeRange(start: from, end: to)
        let out = AVAssetReaderVideoCompositionOutput(videoTracks: try await snapshot.composition.loadTracks(withMediaType: .video),
                                                      videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        out.videoComposition = snapshot.videoComposition
        reader.add(out)
        let size = snapshot.videoComposition.renderSize, k = min(1, side / max(size.width, size.height))
        func even(_ v: Double) -> Int { max(16, Int((v * k / 2).rounded()) * 2) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: even(size.width), AVVideoHeightKey: even(size.height),
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000, AVVideoMaxKeyFrameIntervalKey: 15, AVVideoAllowFrameReorderingKey: false,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        try write(try await fragment(reader, out, input, start: from), name)
        return name
    }

    /// The whole sound, as long as the film: silence where nothing sounds, so that the player never waits for it.
    @concurrent static func sound(_ p: MediaProject.Project) async throws -> String {
        let name = mix(p) + ".m4s"
        if ready(name) != nil { return name }
        var only = p
        for t in p.tracks where t.kind == "text" { for it in t.items { only = try only.applying(.delete(item: it.id, ripple: false)).project } }
        let snapshot = try await builder.build(only, root: FilmEngine.root, purpose: .preview)
        let tracks = try await snapshot.composition.loadTracks(withMediaType: .audio)
        let reader = tracks.isEmpty ? nil : try AVAssetReader(asset: snapshot.composition)
        let out = tracks.isEmpty ? nil : AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        if let out { out.audioMix = snapshot.audioMix; reader?.add(out) }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
        try write(try await fragment(reader, out, input, start: .zero, silentUntil: CMTime(seconds: FilmEngine.length(p), preferredTimescale: 48_000)), name)
        return name
    }

    /// A piece of film the page can add to its player: how to read it, then the pictures or the sound.
    private static func fragment(_ reader: AVAssetReader?, _ out: AVAssetReaderOutput?, _ input: AVAssetWriterInput, start: CMTime, silentUntil end: CMTime? = nil) async throws -> Data {
        final class Parts: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
            var data = Data()
            func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData d: Data, segmentType: AVAssetSegmentType) { data.append(d) }
        }
        let parts = Parts()
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        // A piece shorter than this comes in one part, a long sound in several, one after the other.
        writer.preferredOutputSegmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        writer.initialSegmentStartTime = start
        writer.delegate = parts
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard writer.startWriting(), reader?.startReading() != false else { throw writer.error ?? reader?.error ?? FilmEngine.Failure(message: "The preview could not start.") }
        writer.startSession(atSourceTime: start)
        let hold = Hold(out: out, input: input, end: end)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                hold.input.requestMediaDataWhenReady(on: DispatchQueue(label: "preview")) {
                    while hold.input.isReadyForMoreMediaData {
                        guard !hold.stopped, let b = hold.next() else { hold.input.markAsFinished(); hold.end(c); return }
                        if !hold.input.append(b) { hold.input.markAsFinished(); hold.end(c); return }
                    }
                }
            }
        } onCancel: { hold.stopped = true }
        if hold.stopped { reader?.cancelReading(); writer.cancelWriting(); throw CancellationError() }
        if reader?.status == .failed { writer.cancelWriting(); throw reader?.error ?? FilmEngine.Failure(message: "The preview could not be made.") }
        await writer.finishWriting()
        guard writer.status == .completed, !parts.data.isEmpty else { throw writer.error ?? FilmEngine.Failure(message: "The preview could not be made.") }
        return parts.data
    }

    private final class Hold: @unchecked Sendable {
        let input: AVAssetWriterInput
        var stopped = false
        private let out: AVAssetReaderOutput?, limit: CMTime?
        private var ended = false, at = CMTime.zero
        init(out: AVAssetReaderOutput?, input: AVAssetWriterInput, end: CMTime?) { self.out = out; self.input = input; limit = end }

        func next() -> CMSampleBuffer? {
            if let b = out?.copyNextSampleBuffer() { at = CMTimeRange(start: b.presentationTimeStamp, duration: b.duration).end; return b }
            guard let limit, limit > at else { return nil }
            let frames = min(48_000, Int(((limit - at).seconds * 48_000).rounded(.up)))
            var d = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            var format: CMAudioFormatDescription?, block: CMBlockBuffer?, b: CMSampleBuffer?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: frames * 8, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: frames * 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard frames > 0, let block, let format else { return nil }
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: frames * 8)
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames, presentationTimeStamp: at, packetDescriptions: nil, sampleBufferOut: &b)
            at = at + CMTime(value: Int64(frames), timescale: 48_000)
            return b
        }
        func end(_ c: CheckedContinuation<Void, Never>) { if !ended { ended = true; c.resume() } }
    }

    /// One exact frame.
    @concurrent static func frame(_ p: MediaProject.Project, at seconds: Double, side: Int = 960) async throws -> String {
        let names = pieces(p), i = Int(seconds / piece)
        guard names.indices.contains(i) else { throw FilmEngine.Failure(message: "There is no picture there.") }
        let name = "\(names[i])-\(Int(((seconds - Double(i) * piece) * 1000).rounded()))-\(side)w.jpg"
        if ready(name) != nil { return name }
        guard let d = try await FilmEngine.stills(p, at: [seconds], maxSide: side, asVideo: true)[seconds] else { throw FilmEngine.Failure(message: "There is no picture there.") }
        try write(d, name)
        return name
    }

    /// THE STRIP OF A FILE: one small picture every `every` seconds, side by side, and the shape of its sound, twenty values a second.
    nonisolated struct Strip: Codable, Sendable { var pictures: String?; var every: Double; var count: Int; var ratio: Double; var shape: String }

    @concurrent static func strip(_ url: URL, kind: String, seconds: Double) async throws -> Strip {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        let name = key(["strip", url.path, "\(a?[.size] ?? 0)", "\(a?[.modificationDate] ?? 0)"])
        if ready(name + ".json") != nil, let s = Store.load(Strip.self, from: folder.appending(path: name + ".json")) { return s }
        var s = Strip(pictures: nil, every: 1, count: 0, ratio: 1, shape: "")
        if kind != "image", let sound = try? await MediaStills.levels(url: url) {
            // A letter per value: “0” is silence, “l” is as loud as it goes.
            let top = max(-24, sound.levels.max() ?? 0)
            s.shape = String(decoding: FilmEngine.bars(levels: sound.levels.map { $0 - top }, count: min(20_000, max(1, Int(seconds * 20)))).map { UInt8(48 + Int($0 * 60)) }, as: UTF8.self)
        }
        if kind != "audio" {
            let count = kind == "image" ? 1 : max(1, min(120, Int((seconds / 2).rounded(.up)))), every = kind == "image" ? 1e9 : seconds / Double(count)
            var pictures: [CGImage?] = []
            if kind == "image" {
                pictures = [CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 240, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) }]
            } else {
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: 200, height: 112)
                g.requestedTimeToleranceBefore = CMTime(seconds: every / 2, preferredTimescale: 600); g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
                for i in 0..<count { try Task.checkCancellation(); pictures.append(try? await g.image(at: CMTime(seconds: (Double(i) + 0.5) * every, preferredTimescale: 600)).image) }
            }
            if let first = pictures.compactMap({ $0 }).first {
                let h = 96, w = max(1, Int((Double(first.width) / Double(first.height) * Double(h)).rounded()))
                if let ctx = CGContext(data: nil, width: w * count, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                    ctx.interpolationQuality = .medium
                    for (i, c) in pictures.enumerated() { do { let c = c ?? pictures[..<i].compactMap { $0 }.last ?? first; ctx.draw(c, in: CGRect(x: i * w, y: 0, width: w, height: h)) } }
                    if let all = ctx.makeImage(), let d = FilmEngine.jpeg(all, quality: 0.7) { try write(d, name + ".jpg"); s.pictures = name + ".jpg"; s.every = every; s.count = count; s.ratio = Double(w) / Double(h) }
                }
            }
        }
        try write(try JSONEncoder().encode(s), name + ".json")
        return s
    }
}
