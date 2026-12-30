import AVFoundation
import Foundation
import Testing
import MediaAudioAnalysis
import MediaEngine
import MediaProject


nonisolated enum FilmFixtures {
    struct Missing: Error, CustomStringConvertible { let description: String }

    static func folder(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nemeka-film-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func writeMovie(to destination: URL, frames: Int = 60) async throws {
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
        ])
        input.mediaTimeScale = 30000
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Missing(description: "Cannot start the movie") }
        writer.startSession(atSourceTime: .zero)
        var frame = 0
        let deadline = ContinuousClock.now + .seconds(240)
        while frame < frames {
            guard writer.status == .writing, ContinuousClock.now < deadline else {
                throw writer.error ?? Missing(description: "The movie writer stalled")
            }
            if input.isReadyForMoreMediaData {
                guard pixels.append(try picture(frame: frame),
                                    withPresentationTime: CMTime(value: Int64(frame * 1001), timescale: 30000)) else {
                    throw writer.error ?? Missing(description: "Cannot append frame \(frame)")
                }
                frame += 1
            } else {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames * 1001), timescale: 30000))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Missing(description: "The movie is incomplete") }
    }

    private static func picture(frame: Int) throws -> CVPixelBuffer {
        var value: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_32BGRA, nil, &value) == kCVReturnSuccess,
              let buffer = value else { throw Missing(description: "Cannot allocate a picture") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else {
            throw Missing(description: "Cannot reach the picture's pixels")
        }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<180 {
            for x in 0..<320 {
                let offset = y * stride + x * 4
                bytes[offset] = 40
                bytes[offset + 1] = 60
                bytes[offset + 2] = UInt8(truncatingIfNeeded: 30 + frame * 3)
                bytes[offset + 3] = 255
            }
        }
        return buffer
    }

    static var clip: Media {
        Media(fields: ["id": .string("m"), "path": .string("clip.mp4"),
                       "fps": FrameRate().json, "frames": .integer(60)])
    }
}

extension FilmSerie {
struct EngineTests {
    @Test("An unreadable project throws")
    func unreadableProjectThrows() {
        #expect(throws: (any Error).self) { try Project.decode(Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try Project.decode(Data("pas du json".utf8)) }
    }

    @Test("An edit goes back and forth")
    func editUndoRedo() throws {
        var history = ProjectHistory(project: Project(name: "Annuler"))
        try history.apply(.group(label: "Base", author: .user, ops: [
            .setFormat(width: 320, height: 180), .addMedia(FilmFixtures.clip),
        ]), label: "Base")
        try history.apply(.insert(track: "v1", item: Item(id: "a", media: "m", at: 0, duration: 30)), label: "Plan 1")
        try history.apply(.insert(track: "v1", item: Item(id: "b", media: "m", at: 30, duration: 20)), label: "Plan 2")
        #expect(history.project.duration == 50)
        #expect(history.lastUndo?.label == "Plan 2")

        try history.undo()
        #expect(history.project.duration == 30)
        #expect(history.canRedo)
        try history.redo()
        #expect(history.project.duration == 50)
    }

    @Test("A refused edit leaves no step")
    func invalidEditLeavesNothing() throws {
        var history = ProjectHistory(project: Project(name: "Refus"))
        try history.apply(.addMedia(FilmFixtures.clip), label: "Media")
        let before = history.undoEntries.count
        #expect(throws: (any Error).self) {
            try history.apply(.insert(track: "v1", item: Item(id: "x", media: "m", at: -10, duration: 5)), label: "Faux")
        }
        #expect(history.undoEntries.count == before)
    }

    @Test("Two shots export at the planned length")
    func exportsAtPlannedLength() async throws {
        let root = try FilmFixtures.folder("export")
        defer { try? FileManager.default.removeItem(at: root) }
        try await FilmFixtures.writeMovie(to: root.appendingPathComponent("clip.mp4"))
        let project = try Project(name: "Deux plans").applying(.group(label: "Film", author: .user, ops: [
            .setFormat(width: 320, height: 180), .addMedia(FilmFixtures.clip),
            .insert(track: "v1", item: Item(id: "a", media: "m", at: 0, duration: 30)),
            .insert(track: "v1", item: Item(id: "b", media: "m", at: 30, duration: 15)),
        ])).project
        let snapshot = try await CompositionBuilder().build(project, root: root)
        let out = root.appendingPathComponent("film.mp4")
        _ = try await Exporter().export(snapshot, to: out, settings: ExportSettings(preset: .quickDraft))

        let asset = AVURLAsset(url: out)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        let expected = 45.0 * 1001.0 / 30000.0
        #expect(abs(try await asset.load(.duration).seconds - expected) < 0.05)
    }

    @Test("An export never replaces a file")
    func exportNeverOverwrites() async throws {
        let root = try FilmFixtures.folder("overwrite")
        defer { try? FileManager.default.removeItem(at: root) }
        try await FilmFixtures.writeMovie(to: root.appendingPathComponent("clip.mp4"))
        let out = root.appendingPathComponent("taken.mp4")
        try Data("a garder".utf8).write(to: out)
        let project = try Project(name: "Pris").applying(.group(label: "Film", author: .user, ops: [
            .setFormat(width: 320, height: 180), .addMedia(FilmFixtures.clip),
            .insert(track: "v1", item: Item(id: "a", media: "m", at: 0, duration: 10)),
        ])).project
        let snapshot = try await CompositionBuilder().build(project, root: root)
        await #expect(throws: (any Error).self) {
            _ = try await Exporter().export(snapshot, to: out, settings: ExportSettings(preset: .quickDraft))
        }
        #expect(try Data(contentsOf: out) == Data("a garder".utf8))
    }

    @Test("Frames are read at the exact time")
    func exactStills() async throws {
        let root = try FilmFixtures.folder("stills")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("clip.mp4")
        try await FilmFixtures.writeMovie(to: url)
        let images = try await MediaStills.images(url: url, isImage: false, fps: FrameRate(), frames: [0, 40], maximumSide: nil)
        #expect(images.count == 2)
        let first = try #require(images[0]), later = try #require(images[40])
        #expect(first.width == 320 && first.height == 180)
        let a = try MediaStills.png(first), b = try MediaStills.png(later)
        #expect(a != b)
    }

    @Test("The loudness of a known sound")
    func loudnessOfAKnownTone() throws {
        let rate = LoudnessMeter.sampleRate
        let samples = (0..<Int(rate * 5)).map { Float(0.1 * sin(2 * Double.pi * 1000 * Double($0) / rate)) }
        let result = try LoudnessMeter.measure([samples])
        #expect(abs(result.integratedLUFS - (-23.7)) < 1.5)
        #expect(result.truePeakDbTP < -19 && result.truePeakDbTP > -21)
        #expect(throws: (any Error).self) { try LoudnessMeter.measure([[Float](repeating: 0, count: 48_000)]) }
    }
}
}
