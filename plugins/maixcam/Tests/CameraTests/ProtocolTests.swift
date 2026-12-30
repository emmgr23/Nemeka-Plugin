import AppKit
import Foundation
import Testing
@testable import Camera
@testable import NemekaKit

/// Without a camera: what a real one said, read by the code that talks to it.
struct ProtocolTests {
    static let sample = """
        from maix import camera, display, image, nn, app
        det = nn.YOLO11(model="/root/models/yolo11n.mud")
        cam = camera.Camera(det.input_width(), det.input_height(), det.input_format())
        disp = display.Display()
        while not app.need_exit():
            img = cam.read()
            disp.show(img)
        """

    @Test func theCameraOfTheConversationFirstThenTheOnlyOneThatIsOn() {
        func d(_ n: String, on: Bool, here: Bool = false) -> Device { Device(host: n + ".local", name: n, addresses: [n], online: on, here: here) }
        func pick(_ w: String?, _ l: [Device]) -> String? { try? MaixCameras.pick(w, among: l).get().name }
        #expect(pick(nil, [d("a", on: true), d("b", on: false)]) == "a" && pick(nil, [d("a", on: true), d("b", on: false, here: true)]) == "b")
        #expect(pick(nil, [d("a", on: true), d("b", on: true)]) == nil && pick("B", [d("a", on: true), d("b", on: true)]) == "b" && pick(nil, []) == nil)
        // A name that does not match, with a single camera: that one.
        #expect(pick("the camera", [d("a", on: false)]) == "a" && pick("zoo", [d("a", on: true), d("b", on: true)]) == nil)
    }

    @Test func howFarTwoNamesAre() {
        #expect(MaixIndex.distance(Array("draw"), Array("draw")) == 0 && MaixIndex.distance(Array("rect"), Array("text")) == 2 && MaixIndex.distance([], Array("ab")) == 2)
    }

    @Test func aFrameHasTheMeasuredShape() {
        let measured: [UInt8] = [0xAC, 0xBE, 0xCB, 0xCA, 5, 0, 0, 0, 0, 3, 0x6F, 0x6B, 0xE1]
        #expect(Array(MaixFrame(.run, Data("ok".utf8)).encoded) == measured)
        #expect(MaixFrame(raw: 4, payload: Data([0]) + Data("code already running".utf8)).accepted == false)
        #expect(MaixFrame(raw: 4, payload: Data([0]) + Data("code already running".utf8)).reason == "code already running")
    }

    @Test func gluedCutAndDamagedFramesAreRead() {
        var r = MaixReader()
        let a = MaixFrame(.output, Data("un".utf8)), b = MaixFrame(.output, Data("deux".utf8)), image = MaixFrame(.picture, Data([1]) + Data(repeating: 7, count: 10_000))
        #expect(r.take(a.encoded + b.encoded) == [a, b])
        let whole = image.encoded
        #expect(r.take(Data([9, 9, 0xAC, 0xBE]) + whole.prefix(5)).isEmpty)
        #expect(r.take(whole[5..<700]).isEmpty)
        #expect(r.take(Data(whole[700...])) == [image])
        var wrong = [UInt8](a.encoded); wrong[wrong.count - 1] ^= 1
        #expect(r.take(Data(wrong) + b.encoded) == [b])
    }

    @Test func whatItSaysOfItselfWithoutItsKey() throws {
        let said = Data(#"{"sysVer":"maixcam2-2026-01-27-maixpy-v4.12.5","maixpyVer":"4.12.5","apiKey":"SECRET","device":"MaixCAM2","runtime":"1.2.5"}"#.utf8)
        let i = try #require(MaixInfo.read(said))
        #expect(i.maixpy == "4.12.5" && i.device == "MaixCAM2" && i.model == "MaixCAM 2")
        #expect(!String(decoding: try JSONEncoder().encode(i), as: UTF8.self).contains("SECRET"))
        #expect(MaixInfo.read(Data("{}".utf8)) == nil)
    }

    @Test func aFlashedCardHasNoAppAnyMore() {
        let old = MaixInfo(maixpy: "4.12.5", system: "maixcam2-2026-01-27", device: "MaixCAM2")
        var c = MaixCameras.Card(info: old, apps: [.init(id: "a", project: "a", title: "A", about: "", version: "1.0.0", installed: Date())], startsWith: "a", before: "4.12.1")
        c.meet(MaixInfo(maixpy: "4.13.0", system: "maixcam2-2026-01-27", device: "MaixCAM2"))
        #expect(c.apps?.count == 1 && c.startsWith == "a" && c.info?.maixpy == "4.13.0")
        c.meet(MaixInfo(maixpy: "4.13.0", system: "maixcam2-2026-12-01", device: "MaixCAM2"))
        #expect(c.apps == nil && c.startsWith == nil && c.before == nil && c.info?.system == "maixcam2-2026-12-01")
    }

    @Test func driversAreSilentAndACutAccentIsWhole() {
        let said = """
            -- [I] maix multi-media driver used count: 1
            [SAMPLE-VO][SAMPLE_VO_WIN_INFO-334] Win-info: {1, 1, 480x640}
            AX_VIN_SetPoolAttr success!
            [COMM_ISP][COMMON_ISP_RegisterSns][  180] set sensor bus idx 0
            i2c_init: i2c device is /dev/i2c-0
            -- [I] init fb0 done

            screen 640 480
            -- [I] model info:
            \ttype: yolo11
            \tinput size: 640x480

            3 tasses à gauche
            \tdécalée exprès
            -- [E] model path /root/models/nope.mud not exists
            """ + "\n"
        let bytes = Data(said.utf8)
        let cut = bytes.range(of: Data("à".utf8))!.lowerBound + 1
        var o = MaixOutput()
        let lines = o.take(bytes.prefix(cut)) + o.take(bytes[cut...]) + o.take(Data("sans retour".utf8)) + o.end()
        #expect(lines == ["screen 640 480", "3 tasses à gauche", "\tdécalée exprès", "-- [E] model path /root/models/nope.mud not exists", "sans retour"])
    }

    @Test func theLensDriverIsHeardOnlyWhenItFails() {
        #expect(MaixOutput.lensDriver("[COMM_ISP][COMMON_ISP_RegisterAeAlgLib][  314] bUser3a 0"))
        #expect(!MaixOutput.lensDriver("[COMM_ISP][COMMON_SYS_Init][ 12] AX_SYS_Init failed, ret=0x80070103"))
        #expect(!MaixOutput.lensDriver("AX_VIN_StartPipe error"))
        #expect(!MaixOutput.lensDriver("i2c 3 tasses"))
    }

    @Test func fencesGoAndALongOutputShowsItsTwoEnds() {
        #expect(MaixCAM.unfenced("```python\nprint(1)\n```") == "print(1)\n")
        #expect(MaixCAM.unfenced("print(1)") == "print(1)")
        let c = MaixCAM.cap((1...300).map { "line \($0)" })
        #expect(c.hasPrefix("line 1\n") && c.contains("(240 lines left out)") && c.hasSuffix("line 300"))
    }

    @Test func drawingAsksNothingTouchingTheCameraDoes() {
        #expect(MaixGuard.touches(Self.sample).isEmpty)
        #expect(MaixGuard.touches("img.save('/root/photo.jpg')\nopen('notes.txt','w')").isEmpty)
        #expect(MaixGuard.touches("import subprocess\nsubprocess.run(['ls'])").count == 1)
        #expect(MaixGuard.touches("import shutil; shutil.rmtree('/root/x')").first?.contains("deletes") == true)
        #expect(MaixGuard.touches("open('/maixapp/auto_start.txt','w')").first?.contains("system files") == true)
        #expect(MaixGuard.touches("from maix import network\nw = network.wifi.Wifi()\nw.connect('a','b')").first?.contains("Wi-Fi") == true)
        #expect(MaixGuard.readsWifiPassword("print(open('/boot/configs').read())"))
        #expect(MaixGuard.readsWifiPassword("os.system('cat /etc/wpa_supplicant.conf')"))
        #expect(!MaixGuard.readsWifiPassword(Self.sample))
    }

    @Test func aNameBecomesAFolderAnIdentifierAndATitle() {
        #expect(MaixProjects.slug("Compte les tasses !") == "compte-les-tasses")
        #expect(MaixProjects.slug("  Été/../..  ") == "ete")
        #expect(MaixProjects.slug("日本") == "")
        #expect(MaixProjects.appID("compte-les-tasses") == "compte_les_tasses" && MaixProjects.appID("3d") == "app_3d")
        #expect(MaixProjects.readable("count-cups") == "Count cups")
        #expect(MaixProjects.next(nil) == "1.0.0" && MaixProjects.next("1.0.9") == "1.0.10")
    }

    @Test func anAppSheetHasOneLinePerField() {
        let y = MaixProjects.appYAML(id: "a", title: "Le \"grand\"\nexec: autre", about: "", version: "1.0.0", files: ["main.py"])
        #expect(y == "id: a\nname: \"Le \\\"grand\\\" exec: autre\"\nversion: 1.0.0\nauthor: Nemeka\nicon: nemeka-icon.png\ndesc: \"\"\nfiles:\n  - main.py\n")
        #expect(MaixProjects.icon("Tasses").flatMap(NSImage.init(data:))?.representations.first?.pixelsWide == 128)
    }

    @Test func theArchiveHasTheProgramAtItsRoot() async throws {
        let slug = "zip-trial-\(UUID().uuidString.prefix(6).lowercased())", dir = MaixProjects.project(slug)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(MaixProjects.write("print(1)", slug) == nil)
        try FileManager.default.createDirectory(at: dir.appending(path: "assets"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appending(path: "assets/a.txt"))
        try Data("x".utf8).write(to: dir.appending(path: MaixProjects.pictureName))
        MaixProjects.save(.init(title: "Trial"), slug)
        #expect(MaixProjects.files(dir) == ["assets/a.txt", "main.py"])
        let data = try await MaixProjects.archive(slug, adding: ["app.yaml": Data("id: a".utf8)]).get()
        let text = String(decoding: data, as: UTF8.self)
        #expect(data.prefix(2) == Data("PK".utf8) && text.contains("main.py") && text.contains("app.yaml") && text.contains("assets/a.txt"))
        #expect(!text.contains(MaixProjects.pictureName) && !text.contains(MaixProjects.sheetName) && !text.contains("__MACOSX"))
    }

    @Test func theAppsOfTheCamera() {
        let l = MaixApps.read("bruit\nNEMEKA-APPS {\"apps\": [{\"id\": \"light23\", \"name\": \"lightTest\", \"version\": \"1.0.0\"}], \"startsWith\": \"\"}\n")
        #expect(l?.apps.first?.name == "lightTest" && l?.startsWith == "")
        #expect(MaixApps.quoted("a\"; os.system(\"x") == "\"a\\\"; os.system(\\\"x\"")
    }

    static let stub = [
        "image": """
            \"\"\"
            maix.image module, image related definition and functions
            \"\"\"
            from __future__ import annotations
            __all__ = ['Format', 'Image', 'load_font']
            class Format:
                \"\"\"
                Members:

                  FMT_RGB888

                  FMT_GRAYSCALE
                \"\"\"
            class Image:
                def __init__(self, width: int, height: int, format: Format = ..., bg: Color = ...) -> None:
                    ...
                def __str__(self) -> str:
                    \"\"\"
                    To string
                    \"\"\"
                def draw_string(self, x: int, y: int, textstring: str, color: Color = ..., scale: float = 1) -> Image:
                    \"\"\"
                    Draw text on image

                    Args:
                      - x: text left top point's coordinate x
                    \"\"\"
                def draw_rect(self, x: int, y: int, w: int, h: int, color: maix._maix.image.Color, thickness: int = 1) -> Image:
                    \"\"\"
                    Fill rectangle color to image
                    \"\"\"
                def width(self) -> int:
                    \"\"\"
                    Get image's width
                    \"\"\"
            def load_font(name: str, path: str, size: int = 16) -> maix._maix.err.Err:
                \"\"\"
                Load font from file
                \"\"\"
            COLOR_RED: Color  # value = <maix._maix.image.Color object>
            COLOR_WHITE: Color  # value = <maix._maix.image.Color object>
            """,
        "nn": """
            class Object:
                class_id: int
                score: float
                def __init__(self, x: int = 0) -> None:
                    ...
            class YOLO11:
                labels: list[str]
                def __init__(self, model: str = '', dual_buff: bool = True) -> None:
                    ...
                def detect(self, img: maix._maix.image.Image, conf_th: float = 0.5) -> list[Object]:
                    \"\"\"
                    Detect objects from image
                    \"\"\"
            """,
    ]

    @Test func theReferenceIsCutIntoSheets() {
        let i = MaixIndex(Self.stub)
        #expect(i.entries.first { $0.path == "nn.YOLO11" }?.signature == "(model: str = '', dual_buff: bool = True)")
        #expect(i.entries.first { $0.path == "nn.YOLO11.detect" }?.signature == "(img: image.Image, conf_th: float = 0.5) -> list[Object]")
        #expect(i.entries.first { $0.path == "nn.Object" }?.fields == ["class_id: int", "score: float"])
        #expect(i.entries.first { $0.path == "image.Format" }?.doc == ["One of: FMT_RGB888, FMT_GRAYSCALE"])
        #expect(!i.entries.contains { $0.name.hasPrefix("_") || $0.name.isEmpty })
        let one = i.search("maix.nn.YOLO11 image.draw_string")
        #expect(one.contains(".detect(img: image.Image") && one.contains("Draw text on image") && !one.contains("load_font"))
        #expect(i.search("draw text").hasPrefix("image.Image.draw_string("))
        #expect(i.search("image").contains("image also has:"))
        #expect(i.search("bluetooth").isEmpty)
    }

    @Test func anInventedNameGivesTheRealOne() throws {
        let i = MaixIndex(Self.stub)
        let text = try #require(i.instead("AttributeError: 'maix._maix.image.Image' object has no attribute 'draw_text'"))
        #expect(text.hasPrefix("image.Image has no draw_text. The closest it has:\nimage.Image.draw_string(x: int, y: int, textstring: str"))
        #expect(i.instead("AttributeError: module 'maix._maix.nn' has no attribute 'YOLOv9'")?.contains("nn.YOLO11(") == true)
        #expect(i.instead("AttributeError: module 'maix._maix.image' has no attribute 'COLOR_PINK'") == "image has no COLOR_PINK. There are: COLOR_RED, COLOR_WHITE.")
        #expect(i.instead("ImportError: cannot import name 'buttons' from 'maix' (/usr/local/lib/python3.13/site-packages/maix/__init__.py)") == "maix has no buttons. Its modules: image, nn.")
        #expect(i.instead("AttributeError: 'NoneType' object has no attribute 'x'") == nil)
    }

    @Test func theGuideComesBackAsItLeft() throws {
        let g = MaixGuide(maixpy: "4.12.5", models: ["/root/models/yolo11n.mud"], fonts: [], modules: Self.stub)
        let packed = try (JSONEncoder().encode(g) as NSData).compressed(using: .zlib) as Data
        let text = packed.base64EncodedString()
        let lines = stride(from: 0, to: text.count, by: 60).map { String(text.dropFirst($0).prefix(60)) }.joined(separator: "\n")
        #expect(MaixGuide.read("NEMEKA-GUIDE-BEGIN\n\(lines)\nNEMEKA-GUIDE-END") == g)
        #expect(MaixGuide.read("Traceback") == nil)
    }

    @Test func theUpdateIsTheOneOfThisCamera() throws {
        let list = Data(#"""
            [{"tag_name":"v4.12.5","prerelease":false,"assets":[{"name":"MaixPy-4.12.5-py3-none-any.whl","browser_download_url":"https://github.com/sipeed/MaixPy/releases/download/v4.12.5/MaixPy-4.12.5-py3-none-any.whl"}]},
             {"tag_name":"v4.12.1","prerelease":false,"assets":[{"name":"maixpy-4.12.1-cp312-cp312-manylinux2014_x86_64.whl","browser_download_url":"https://github.com/x"},{"name":"MaixPy-4.12.1-cp313-cp313-manylinux2014_aarch64.whl","browser_download_url":"https://github.com/sipeed/MaixPy/releases/download/v4.12.1/MaixPy-4.12.1-cp313-cp313-manylinux2014_aarch64.whl"}]},
             {"tag_name":"v4.13.0","prerelease":true,"assets":[{"name":"MaixPy-4.13.0-cp313-cp313-manylinux2014_aarch64.whl","browser_download_url":"https://github.com/y"}]}]
            """#.utf8)
        #expect(MaixUpdates.latest(in: list, for: "MaixCAM2")?.version == "4.12.1")
        #expect(MaixUpdates.latest(in: list, for: "MaixCAM-Pro")?.version == "4.12.5")
        #expect(MaixUpdates.read("x\nNEMEKA-MAIXPY {\"before\": \"4.12.5\", \"now\": \"4.13.0\", \"problem\": \"\"}") == .init(before: "4.12.5", now: "4.13.0", problem: ""))
    }

}
