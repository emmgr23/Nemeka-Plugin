import AppKit
import AVFoundation
import Foundation
import Testing
import MediaProject
import NemekaKit
@testable import Editor

extension FilmSerie {
@MainActor
struct CropTests {
    static let keyboard = (x: 40, y: 100, w: 240, h: 70)
    static let colours: [(UInt8, UInt8, UInt8)] = [(220, 40, 40), (40, 200, 60), (40, 70, 230)]

    static func writeKeyboards(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
        ])
        input.mediaTimeScale = 30000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var frame = 0
        while frame < 90 {
            if input.isReadyForMoreMediaData {
                var value: CVPixelBuffer?
                CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_32BGRA, nil, &value)
                let buffer = value!
                CVPixelBufferLockBaseAddress(buffer, [])
                let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                let c = colours[min(2, frame / 30)]
                let k = keyboard
                for y in 0..<180 { for x in 0..<320 {
                    let o = y * stride + x * 4
                    let inside = x >= k.x && x < k.x + k.w && y >= k.y && y < k.y + k.h
                    bytes[o] = inside ? c.2 : 120; bytes[o + 1] = inside ? c.1 : 120; bytes[o + 2] = inside ? c.0 : 120; bytes[o + 3] = 255
                } }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame * 1001), timescale: 30000)))
                frame += 1
            } else {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    @Test("Framing: the area fills the picture, centred")
    func cadrage() {
        let box = Film.CropBox(x: 0.125, y: 0.5, w: 0.75, h: 0.5)
        let canvas = Film.canvasSize(source: CGSize(width: 1600, height: 900), box: box)
        #expect(canvas.width == 1200 && canvas.height == 450)
        let f = Film.framing(source: CGSize(width: 1600, height: 900), canvas: CGSize(width: 1200, height: 450), box: box, fills: true)
        #expect(abs(f.zoom - 4.0 / 3.0) < 1e-9)
        #expect(abs(f.pan) < 1e-9)
        #expect(abs(f.tilt - 900 * 0.25) < 1e-9)
        #expect(f.left == 0.125 && abs(f.right - 0.125) < 1e-12 && f.top == 0.5 && f.bottom == 0)
        #expect(Film.CropBox(x: -0.2, y: 0.5, w: 0.5, h: 0.9).clamped == Film.CropBox(x: 0, y: 0.5, w: 0.3, h: 0.5))
        #expect(Film.CropBox(x: 0.5, y: 0.5, w: 0.001, h: 0.3).clamped == nil)
        #expect(Film.CropBox(x: .nan, y: 0, w: 1, h: 1).clamped == nil)
        let clavier = Film.CropBox(x: 0.02, y: 0.65, w: 0.96, h: 0.31)
        let serre = Film.compose(Film.CropBox(x: 0, y: 0.05, w: 1, h: 0.95), inside: clavier)
        #expect(abs(serre.y - (0.65 + 0.05 * 0.31)) < 1e-12 && abs(serre.h - 0.95 * 0.31) < 1e-12)
        #expect(abs(serre.x - 0.02) < 1e-12 && abs(serre.w - 0.96) < 1e-12)
        #expect(Film.compose(box, inside: nil) == box)
        let big = Film.canvasSize(source: CGSize(width: 8000, height: 4001), box: Film.CropBox(x: 0, y: 0, w: 1, h: 1))
        #expect(big.width == 3840 && big.height % 2 == 0)
    }

    @Test("Scenes: a flash does not count, the area that changes is found")
    func grilles() {
        func g(_ t: Double, _ paint: (Int, Int) -> (UInt8, UInt8, UInt8)) -> FilmScenes.Grid {
            var rgb: [UInt8] = []
            for y in 0..<10 { for x in 0..<20 { let c = paint(x, y); rgb += [c.0, c.1, c.2] } }
            return FilmScenes.Grid(time: t, w: 20, h: 10, rgb: rgb)
        }
        let grey: (Int, Int) -> (UInt8, UInt8, UInt8) = { _, _ in (120, 120, 120) }
        func band(_ c: (UInt8, UInt8, UInt8)) -> (Int, Int) -> (UInt8, UInt8, UInt8) {
            { x, y in (x >= 4 && x < 16 && y >= 6) ? c : (120, 120, 120) }
        }
        var grids: [FilmScenes.Grid] = []
        for i in 0..<12 { grids.append(g(Double(i) * 0.25, i < 4 ? band((220, 40, 40)) : i < 8 ? band((40, 200, 60)) : band((40, 70, 230)))) }
        grids[1] = g(0.25, grey)
        let cuts = FilmScenes.changes(grids)
        #expect(cuts == [1.0, 2.0])
        let spans = FilmScenes.spans(grids, changes: cuts, duration: 3)
        #expect(spans.count == 3)
        let zone = FilmScenes.area(spans.map(\.middle))
        #expect(zone != nil)
        if let z = zone {
            #expect(abs(z.x - 0.15) < 0.06 && abs(z.y - 0.5) < 0.11 && abs(z.w - 0.7) < 0.11 && z.y + z.h > 0.95)
        }
        #expect(FilmScenes.color(spans[1].middle, in: zone).hasPrefix("#"))
        var noisy = grids
        noisy[5] = g(1.25, { x, y in (x == 6 && y == 7) ? (255, 255, 255) : band((40, 200, 60))(x, y) })
        noisy[9] = g(2.25, { x, y in (x == 1 && y == 1) ? (0, 0, 0) : band((40, 70, 230))(x, y) })
        let busiest = FilmScenes.steppingArea(noisy)
        #expect(busiest != nil)
        #expect(FilmScenes.themeChanges(noisy, area: busiest) == [1.0, 2.0])
        #expect(FilmScenes.changes(noisy).count >= 2)
        var picked = [Bool](repeating: false, count: 20 * 40)
        for y in 30..<40 { for x in 1..<19 { picked[y * 20 + x] = true } }
        for (x, y) in [(3, 2), (15, 8), (9, 17)] { picked[y * 20 + x] = true }
        let block = FilmScenes.densestBlock(picked, w: 20, h: 40)
        #expect(block == Film.CropBox(x: 0.05, y: 0.75, w: 0.9, h: 0.25))
        let r = FilmScenes.rotated(grids[0], quarterTurns: 1)
        #expect(r.w == 10 && r.h == 20)
        #expect(FilmScenes.rotated(FilmScenes.rotated(r, quarterTurns: 2), quarterTurns: 1) == grids[0])
    }

    @Test("End to end: three themes found, placed, cropped", .timeLimit(.minutes(3)))
    func boutEnBout() async throws {
        let root = try FilmFixtures.folder("recadrage")
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = root.appendingPathComponent("claviers.mp4")
        try await Self.writeKeyboards(to: clip)
        let report = try await FilmScenes.analyze(clip)
        #expect(report.scenes.count == 3)
        #expect(report.scenes.dropFirst().map { abs($0.start - 1) < 0.3 || abs($0.start - 2) < 0.3 } == [true, true])
        let zone = try #require(report.area)
        let k = Self.keyboard
        #expect(abs(zone.x - Double(k.x) / 320) < 0.05 && abs(zone.y - Double(k.y) / 180) < 0.07)
        #expect(abs(zone.w - Double(k.w) / 320) < 0.07 && abs(zone.h - Double(k.h) / 180) < 0.1)

        let store = Films(root: root.appendingPathComponent("store", isDirectory: true))
        var m = try (store.create("Claviers", in: UUID(), width: 1080, height: 1920))
        let id = try m.addMedia(clip, probe: try await FilmEngine.probe(clip))
        var ids: [String] = []
        for sc in report.scenes { ids.append(try m.place(media: id, track: "v1", at: nil, from: sc.start + 0.1, length: sc.end - sc.start - 0.2).id) }
        let exact = Film.CropBox(x: Double(k.x) / 320, y: Double(k.y) / 180, w: Double(k.w) / 320, h: Double(k.h) / 180)
        try m.crop(ids, box: exact, resize: true)
        #expect(m.size.width == 240 && m.size.height == 70)
        let times = m.shots.filter { $0.number != nil }.map { ($0.start + $0.end) / 2 }
        let stills = try await FilmEngine.stills(m.project, at: times)
        for (i, t) in times.enumerated() {
            let data = try #require(stills[t])
            let rep = try #require(NSBitmapImageRep(data: data))
            let want = Self.colours[i]
            for (px, py) in [(3, 3), (rep.pixelsWide / 2, rep.pixelsHigh / 2), (rep.pixelsWide - 4, rep.pixelsHigh - 4)] {
                let c = try #require(rep.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB))
                let got = (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
                func dist(_ c: (UInt8, UInt8, UInt8)) -> Int { abs(got.0 - Int(c.0)) + abs(got.1 - Int(c.1)) + abs(got.2 - Int(c.2)) }
                let nearest = (Self.colours + [(120, 120, 120)]).enumerated().min { dist($0.element) < dist($1.element) }!.offset
                #expect(nearest == i, "scene \(i + 1) at \(px),\(py): \(got), want \(want)")
            }
        }
        #expect(m.isCropped)
        #expect(m.currentCrop(of: ids[0]) != nil)
        try m.crop([ids[0]], box: Film.CropBox(x: 0.2, y: 0.6, w: 0.5, h: 0.3), resize: true)
        #expect(m.size.width == 240 && m.size.height == 70)
        let probe = try await FilmEngine.probe(clip)
        let spans = report.scenes.map { (from: $0.start + 0.1, length: $0.end - $0.start - 0.2) }
        let steps = m.steps.count
        #expect(try m.placeScenes(clip, probe: probe, spans: spans, replacing: true) == 3)
        #expect(m.shots.filter { $0.number != nil }.count == 3)
        #expect(m.steps.count == steps + 1)
        #expect(try m.placeScenes(clip, probe: probe, spans: spans, replacing: true) == 3)
        #expect(m.shots.filter { $0.number != nil }.count == 3)
        ids = m.shots.filter { $0.number != nil }.map(\.id)
        try m.crop(ids, box: nil, resize: false)
        #expect(!m.isCropped)
        for id in ids {
            let crop = m.project.tracks.flatMap(\.items).first { $0.id == id }?.fields["crop"]?.object ?? [:]
            #expect(["left", "right", "top", "bottom"].allSatisfy { (crop[$0]?.double ?? 0) == 0 })
        }
    }
}

struct FilmFinDeFichierTests {
    @Test("What is left of a file, in frames of the film, rounded down")
    func reste() {
        let n = Film.framesLeft(mediaFrames: 14_130, sourceIn: 0, mediaFPS: 60, projectFPS: 30_000.0 / 1_001)
        #expect(n == 7057)
        #expect(Double(n) / (30_000.0 / 1_001) * 60 <= 14_130)
        #expect(Film.framesLeft(mediaFrames: 10, sourceIn: 10, mediaFPS: 30, projectFPS: 30) == 0)
        #expect(Film.framesLeft(mediaFrames: 90, sourceIn: 0, mediaFPS: 30, projectFPS: 30) == 90)
    }
}

struct FilmFichierDuDossierTests {
    @Test("A dictated name finds its file")
    func nomDicte() {
        let names = ["Conversation", ".DS_Store", "Test Vidéo.mp4", "musique-fond.m4a", "notes.txt"]
        #expect(Editor.closest(to: "test video.mp4", among: names) == "Test Vidéo.mp4")
        #expect(Editor.closest(to: "test_video.MP4", among: names) == "Test Vidéo.mp4")
        #expect(Editor.closest(to: "test video", among: names) == "Test Vidéo.mp4")
        #expect(Editor.closest(to: "musique fond.m4a", among: names) == "musique-fond.m4a")
        #expect(Editor.closest(to: "autre.mp4", among: names) == nil)
        #expect(Editor.closest(to: "clip", among: ["clip.mp4", "clip.mov"]) == nil)
    }
}
}
