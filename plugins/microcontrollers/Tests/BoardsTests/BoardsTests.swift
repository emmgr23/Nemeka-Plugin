import Foundation
import Testing
@testable import Boards
@testable import NemekaKit

/// What is read from USB, esptool, arduino-cli and a serial port, without any board.
struct BoardsTests {
    @Test
    func esptoolV4() throws {
        let out = """
        esptool.py v4.8.1
        Serial port /dev/cu.usbmodem1101
        Connecting...
        Detecting chip type... ESP32-S3
        Chip is ESP32-S3 (QFN56) (revision v0.2)
        Features: WiFi, BLE, Embedded PSRAM 8MB (AP_3v3)
        Crystal is 40MHz
        MAC: 7c:df:a1:e2:3b:58
        Uploading stub...
        Manufacturer: c8
        Device: 4017
        Detected flash size: 8MB
        Hard resetting via RTS pin...
        """
        let chip = try #require(McuChip.parse(out))
        #expect(chip.variant == "esp32s3")
        #expect(chip.shortName == "ESP32-S3")
        #expect(chip.psramMB == 8)
        #expect(chip.flashMB == 8)
        #expect(chip.mac == "7c:df:a1:e2:3b:58")
        #expect(chip.memory == "8 MB flash · 8 MB PSRAM")
    }

    @Test
    func esptoolV5() throws {
        let out = """
        esptool v5.0.2
        Connected to ESP32-C3 on /dev/cu.usbmodem2101:
        Chip type:          ESP32-C3 (QFN32) (revision v0.4)
        Features:           Wi-Fi, BT 5 (LE), Single Core, 160MHz, Embedded Flash 4MB (XMC)
        Crystal frequency:  40MHz
        USB mode:           USB-Serial/JTAG
        MAC:                34:85:18:01:02:03
        Detected flash size: 4MB
        """
        let chip = try #require(McuChip.parse(out))
        #expect(chip.variant == "esp32c3")
        #expect(chip.psramMB == nil)
        #expect(chip.flashMB == 4)
        #expect(chip.crystal == "40MHz")
    }

    @Test
    func noChip() {
        #expect(McuChip.parse("A fatal error occurred: Failed to connect to ESP32: No serial data received.") == nil)
    }

    @Test
    func targetFromChip() throws {
        let port = McuPort(path: "/dev/cu.usbmodem1101", vendorID: 0x303A, productID: 0x1001, product: "USB JTAG/serial debug unit",
                           vendor: "Espressif", serial: "7C:DF:A1:E2:3B:58", location: 0x01100000)
        let chip = McuChip(chip: "ESP32-S3 (QFN56) (revision v0.2)", features: "Embedded PSRAM 8MB", mac: "", flashMB: 8, psramMB: 8, crystal: "")
        let g = McuUSB.guess(vendorID: port.vendorID, productID: port.productID, product: port.product)
        let t = McuTarget.from(chip: chip, guess: g, port: port)
        #expect(t.fqbn == "esp32:esp32:esp32s3")
        #expect(t.options == ["FlashSize": "8M", "PSRAM": "opi", "CDCOnBoot": "cdc"])
        #expect(t.full == "esp32:esp32:esp32s3:CDCOnBoot=cdc,FlashSize=8M,PSRAM=opi")
        #expect(t.pack == .esp32)
        #expect(port.key == "7C:DF:A1:E2:3B:58")
    }

    @Test
    func classicESP32() {
        let port = McuPort(path: "/dev/cu.usbserial-0001", vendorID: 0x10C4, productID: 0xEA60, product: "CP2102 USB to UART Bridge Controller",
                           vendor: "Silicon Labs", serial: "", location: 0x14200000)
        let g = McuUSB.guess(vendorID: port.vendorID, productID: port.productID, product: port.product)
        #expect(g.family == .esp32)
        #expect(!g.certain)
        let chip = McuChip(chip: "ESP32-D0WD-V3 (revision v3.1)", features: "WiFi, BT, Dual Core, 240MHz, PSRAM 2MB", mac: "", flashMB: 4, psramMB: 2, crystal: "")
        #expect(chip.variant == "esp32")
        let t = McuTarget.from(chip: chip, guess: g, port: port)
        #expect(t.fqbn == "esp32:esp32:esp32")
        #expect(t.options == ["FlashSize": "4M", "PSRAM": "enabled"])
        #expect(port.key == "10c4:ea60@14200000")
    }

    @Test
    func usbGuesses() {
        #expect(McuUSB.guess(vendorID: 0x2341, productID: 0x0070, product: "Nano ESP32").fqbn == "esp32:esp32:nano_nora")
        #expect(McuUSB.guess(vendorID: 0x2341, productID: 0x0043, product: "").fqbn == "arduino:avr:uno")
        #expect(McuUSB.guess(vendorID: 0x2E8A, productID: 0x000A, product: "Pico").family == .rp2040)
        #expect(McuUSB.guess(vendorID: 0x0483, productID: 0x5740, product: "Flipper Zero").family == .flipper)
        #expect(McuUSB.guess(vendorID: 0x05AC, productID: 0x1234, product: "Thing").family == .unknown)
        let bt = McuPort(path: "/dev/cu.Bluetooth-Incoming-Port", vendorID: 0, productID: 0, product: "", vendor: "", serial: "", location: 0)
        #expect(!McuUSB.isBoard(bt))
    }

    @Test
    func buildOutput() {
        #expect(McuBuildOutput.sketchName("LED breathe (blue)!") == "LED_breathe_blue")
        #expect(McuBuildOutput.sketchName("3 leds") == "s_3_leds")
        #expect(McuBuildOutput.sketchName("../../etc") == "etc")
        #expect(McuBuildOutput.sketchName("") == "sketch")
        #expect(McuBuildOutput.baud(in: "void setup() {\n  Serial.begin(921600);\n}") == 921_600)
        #expect(McuBuildOutput.baud(in: "void setup() {}") == nil)
        let s = McuBuildOutput.size("Sketch uses 312345 bytes (23%) of program storage space. Maximum is 1310720 bytes.")
        #expect(s?.bytes == 312_345)
        #expect(s?.percent == 23)
    }

    @Test
    func missingLibrary() {
        let out = """
        /Users/emm/Desktop/Nemeka/ESP32/breathe/breathe.ino:1:10: fatal error: Adafruit_NeoPixel.h: No such file or directory
            1 | #include <Adafruit_NeoPixel.h>
        compilation terminated.
        """
        #expect(McuBuildOutput.missingHeaders(out) == ["Adafruit_NeoPixel.h"])
        let json = """
        {"libraries":[
          {"name":"Adafruit NeoMatrix","latest":{"version":"1.3.3","provides_includes":["Adafruit_NeoMatrix.h"]}},
          {"name":"NeoPixel Helpers","latest":{"version":"0.2.0","provides_includes":["Adafruit_NeoPixel.h","Helpers.h"]}},
          {"name":"Adafruit NeoPixel","latest":{"version":"1.12.3","provides_includes":["Adafruit_NeoPixel.h"]}}
        ]}
        """
        let hit = McuBuildOutput.library(providing: "Adafruit_NeoPixel.h", in: json)
        #expect(hit?.name == "Adafruit NeoPixel")
        #expect(hit?.version == "1.12.3")
        #expect(McuBuildOutput.library(providing: "Nothing.h", in: json) == nil)
        #expect(McuBuildOutput.library(providing: "X.h", in: "error: unknown") == nil)
    }

    @Test
    func cliJSON() {
        let cores = """
        {"platforms":[{"id":"esp32:esp32","installed_version":"3.3.0","latest_version":"3.3.4",
          "releases":{"3.1.1":{"name":"esp32"},"3.3.0":{"name":"esp32"},"3.3.4":{"name":"esp32"},"2.0.17":{"name":"esp32"}}}]}
        """
        let p = McuJSON.platforms(cores)
        #expect(p.count == 1)
        #expect(p[0].installed == "3.3.0")
        #expect(p[0].versions == ["3.3.4", "3.3.0", "3.1.1", "2.0.17"])
        let bare = McuJSON.platforms(#"[{"id":"arduino:avr","installed":"1.8.6","latest":"1.8.6","releases":{}}]"#)
        #expect(bare.first?.installed == "1.8.6")
        let libs = """
        {"installed_libraries":[
          {"library":{"name":"lvgl","version":"8.3.10","location":"user","sentence":"Graphics"},"release":{"version":"9.4.0"}},
          {"library":{"name":"WiFi","version":"3.3.0","location":"platform"}}]}
        """
        let l = McuJSON.installedLibraries(libs)
        #expect(l.filter(\.inSketchbook).map(\.name) == ["lvgl"])
        #expect(l.first?.latest == "9.4.0")
        let search = #"{"libraries":[{"name":"lvgl","available_versions":["8.3.10","9.4.0","8.4.0"],"latest":{"version":"9.4.0","sentence":"Graphics"}}]}"#
        #expect(McuJSON.libraryVersions(search, name: "LVGL") == ["9.4.0", "8.4.0", "8.3.10"])
        #expect(McuJSON.searchResults(search).first?.latest == "9.4.0")
        #expect(McuVersion.newer("3.10.0", than: "3.9.2"))
        #expect(!McuVersion.newer("3.3.0", than: "3.3.0"))
    }

    @Test
    func sketchYAML() throws {
        let out = """
        Sketch uses 312345 bytes (23%) of program storage space.
        Used library      Version Path
        lvgl              8.3.10  /Users/emm/Desktop/Nemeka/ESP32/libraries/lvgl
        Adafruit NeoPixel 1.12.3  /Users/emm/Desktop/Nemeka/ESP32/libraries/Adafruit_NeoPixel
        WiFi              3.3.0   /Users/emm/Library/Application Support/Nemeka/x/WiFi

        Used platform Version Path
        esp32:esp32   3.3.0   /Users/emm/Desktop/Nemeka/ESP32/Boards/packages/esp32/hardware/esp32/3.3.0
        """
        let used = McuSketchYAML.usedLibraries(out)
        #expect(used.map(\.name) == ["lvgl", "Adafruit NeoPixel", "WiFi"])
        #expect(used[2].path.hasSuffix("x/WiFi"))
        let yaml = McuSketchYAML.render(fqbn: "esp32:esp32:esp32s3:CDCOnBoot=cdc", port: "/dev/cu.usbmodem1101",
                                        platform: "esp32:esp32", platformVersion: "3.3.0",
                                        indexURL: McuPack.esp32.index, libraries: Array(used.prefix(2)),
                                        date: Date(timeIntervalSince1970: 1_795_000_000))
        #expect(yaml.contains("      - platform: esp32:esp32 (3.3.0)"))
        #expect(yaml.contains("      - Adafruit NeoPixel (1.12.3)"))
        let g = try #require(McuSketchYAML.lastGood(yaml))
        #expect(g.platform == "esp32:esp32")
        #expect(g.platformVersion == "3.3.0")
        #expect(g.libraries == ["lvgl": "8.3.10", "Adafruit NeoPixel": "1.12.3"])
        #expect(g.fqbn == "esp32:esp32:esp32s3:CDCOnBoot=cdc")
        #expect(McuSketchYAML.lastGood("default_fqbn: x\n") == nil)
    }

    @Test
    func crashDecoder() {
        #expect(McuDecoder.addresses(in: "Backtrace: 0x42002a1e:0x3fcebd70 0x42003b05:0x3fcebd90 |<-CORRUPTED")
                == ["0x42002a1e", "0x42003b05"])
        #expect(McuDecoder.addresses(in: "MEPC    : 0x42000abc  RA      : 0x42000def  SP      : 0x3fc9b000") == ["0x42000abc", "0x42000def"])
        #expect(McuDecoder.addresses(in: "brightness 48").isEmpty)
        let a2l = """
        0x42002a1e: drawRing() at /Users/emm/Desktop/Nemeka/ESP32/Projects/round/round.ino:58
         (inlined by) loop() at /Users/emm/Desktop/Nemeka/ESP32/Projects/round/round.ino:91
        0x40379990: ?? ??:0
        """
        #expect(McuDecoder.format(a2l) == ["↳ drawRing() at round.ino:58", "  ↳ loop() at round.ino:91"])
        #expect(McuDecoder.isRISCV("esp32:esp32:esp32c3:CDCOnBoot=cdc"))
        #expect(!McuDecoder.isRISCV("esp32:esp32:esp32s3"))
    }

    @Test
    func monitorReading() {
        let m = SerialMonitor(key: "k", path: "/dev/null-test", name: "Test", baud: 115_200, family: .esp32)
        m.mark("flashed by Nemeka", byNemeka: true)
        #expect(m.lines.count == 1)
        #expect(m.lines[0].byNemeka)
        #expect(m.readNew().contains("flashed by Nemeka"))
        #expect(m.readNew().isEmpty)
    }

    @Test
    func gdbLines() {
        let stop = MIRecord.parse(#"*stopped,reason="signal-received",frame={addr="0x4200abcd",func="loop",args=[],file="/x/round-buttons.ino",fullname="/x/round-buttons.ino",line="58"},thread-id="1""#)
        #expect(stop?.kind == "*" && stop?.name == "stopped")
        #expect(stop?.fields["frame"].map(McuDebugger.place) == "loop() · round-buttons.ino:58")
        let stack = MIRecord.parse(#"^done,stack=[frame={level="0",addr="0x1",func="loop",file="a.ino",line="58"},frame={level="1",addr="0x40041a76",func="??"}]"#)
        #expect(stack?.fields["stack"]?.items.count == 2)
        #expect(stack?.fields["stack"]?.items.last?["frame"].map(McuDebugger.where_) == "0x40041a76")
        let vars = MIRecord.parse(#"12^done,variables=[{name="x",type="int",value="214"},{name="s",type="char *",value="0x3f \"ok\""}]"#)
        #expect(vars?.fields["variables"]?.items.first?["value"]?.text == "214")
        #expect(vars?.fields["variables"]?.items.last?["value"]?.text == "0x3f \"ok\"")
        #expect(MIRecord.parse(#"~"Reading symbols...\n""#)?.fields["text"]?.text == "Reading symbols...\n")
        #expect(MIRecord.parse("(gdb)") == nil)
        #expect(McuDebugger.tools(variant: "esp32s3", usbDebugPort: false, toolsDir: URL(fileURLWithPath: "/nonexistent")) == nil)
    }

    @Test
    func diagnosisReadsTheBoard() {
        #expect(McuDiag.pins(from: "46, 45;42 41 45") == [46, 45, 42, 41])
        let code = McuDiag.sketch(pins: [46, 45], sda: 11, scl: 10)
        #expect(code.contains("const int PINS[] = {46, 45};") && code.contains("Wire.begin(11, 10);") && code.contains("DIAG;I2C;sda=11;scl=10;found="))
        #expect(!McuDiag.sketch(pins: [5], sda: nil, scl: nil).contains("Wire"))
        let serial = """
            iree_bas=0
            DIAG;PIN;46;free=1;up=1;down=0;hi=1;lo=0
            DIAG;DONE
            DIAG;BEGIN
            DIAG;PIN;46;free=1;up=1;down=0;hi=1;lo=0
            DIAG;PIN;45;free=0;up=1;down=0;hi=1;lo=0
            DIAG;PIN;9;free=0;up=0;down=0;hi=0;lo=0
            DIAG;I2C;sda=11;scl=10;found=0x15,0x20,0x51
            DIAG;DONE
            DIAG;BEGIN
            DIAG;PIN;46;free=1
            """
        let r = McuDiag.parse(serial)
        #expect(r.complete && r.pins.map(\.pin) == [46, 45, 9] && r.i2c == ["0x15", "0x20", "0x51"])
        let text = McuDiag.text(r)
        #expect(text.contains("pin 45: drives fine (1 then 0), reads 0 when left free"))
        #expect(text.contains("pin 9: DOES NOT FOLLOW"))
        #expect(text.contains("3 chip(s) answer at 0x15, 0x20, 0x51"))
        #expect(McuDiag.text(McuDiag.parse("Boot: autre programme")).contains("MEASURED: nothing"))
        #expect(McuDiag.missingBits([13, 9, 5, 1]).contains("data line D1 of a 4-line bus"))
        #expect(McuDiag.missingBits([7, 15]).contains("data line D7 of a 8-line bus"))
        #expect(McuDiag.missingBits([]).contains("No missing column"))
        #expect(McuDiag.missingBits([12, 3]).contains("no single data line"))
    }

    @Test
    func serialWatchNotices() {
        var w = SerialWatch()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        #expect(SerialWatch.shape("TOUCH x=214 y=214 center") == SerialWatch.shape("TOUCH x=256 y=0 center"))
        var said: [String] = []
        for i in 0..<80 { if let n = w.feed("APPUI x=\(200 + i % 3) y=214 centre", at: t0.addingTimeInterval(Double(i) * 0.25)) { said.append(n) } }
        #expect(said.count == 1 && said[0].contains("same line 30 times"))
        var long = SerialWatch()
        var again = 0
        for i in 0..<1800 { if long.feed("TEMP 21", at: t0.addingTimeInterval(Double(i) * 0.1)) != nil { again += 1 } }
        #expect(again == 1)
        for i in 0..<400 { if long.feed("TEMP 21", at: t0.addingTimeInterval(300 + Double(i) * 0.1)) != nil { again += 1 } }
        #expect(again == 2)
        var calm = SerialWatch()
        for i in 0..<40 { #expect(calm.feed("Identifiant dalle: 00 00 00 00", at: t0.addingTimeInterval(Double(i) * 5)) == nil) }
        var boot = SerialWatch()
        #expect(boot.feed("rst:0x15 (USB_UART_CHIP_RESET),boot:0x8", at: t0) == nil)
        #expect(boot.feed("rst:0xc (RTC_SW_CPU_RST),boot:0x8", at: t0.addingTimeInterval(4)) == nil)
        #expect(boot.feed("rst:0xc (RTC_SW_CPU_RST),boot:0x8", at: t0.addingTimeInterval(8))?.contains("restarting in a loop") == true)
        #expect(boot.feed("waiting for download", at: t0.addingTimeInterval(9))?.contains("download mode") == true)
        #expect(boot.feed("waiting for download", at: t0.addingTimeInterval(10)) == nil)
        #expect(SerialMonitor.bootloaderDone("entry 0x403c88b8"))
        #expect(!SerialMonitor.bootloaderDone("assistant etape 3: demarrage"))
    }

    @Test
    func profileKeepsLibraries() {
        let out = """
        Used library            Version Path
        GFX Library for Arduino 1.6.9   /Users/emm/Desktop/Nemeka/ESP32/libraries/GFX_Library_for_Arduino
        SPI                     3.3.7   /Users/emm/Desktop/Nemeka/ESP32/Boards/packages/esp32/hardware/esp32/3.3.7/libraries/SPI
        Wire                    3.3.7   /Users/emm/Desktop/Nemeka/ESP32/Boards/packages/esp32/hardware/esp32/3.3.7/libraries/Wire

        Used platform Version Path
        """
        let kept = McuSketchYAML.usedLibraries(out).filter { !McuSketchYAML.isPlatformLibrary($0.path) }
        #expect(kept.map(\.name) == ["GFX Library for Arduino"])
        let yaml = McuSketchYAML.render(fqbn: "esp32:esp32:esp32s3", port: nil, platform: "esp32:esp32", platformVersion: "3.3.7",
                                        indexURL: nil, libraries: kept)
        #expect(McuSketchYAML.lastGood(yaml)?.libraries["GFX Library for Arduino"] == "1.6.9")
    }

    @Test
    func pathIncludes() {
        let code = "#include <Wire.h>\n#include \"../../libraries/GFX_Library_for_Arduino/src/Arduino_GFX_Library.h\"\n#include \"waveshare_init.h\""
        #expect(McuBuildOutput.pathIncludes(code) == ["../../libraries/GFX_Library_for_Arduino/src/Arduino_GFX_Library.h"])
        #expect(McuBuildOutput.pathIncludes("#include \"config.h\"").isEmpty)
    }

    @Test
    func lostLineGivesTheColourMask() {
        let said = McuDiag.missingBits([13, 9, 5, 1])
        #expect(said.contains("D1"))
        #expect(said.contains("0x2222"))
        #expect(McuDiag.mask([13, 9, 5, 1]) == 0x2222)
    }

    @Test
    func placeholderIsRefused() {
        let old = String(repeating: "// ligne de code\n", count: 100)
        #expect(McuBuildOutput.looksLikePlaceholder("// placeholder\n", replacing: old))
        #expect(!McuBuildOutput.looksLikePlaceholder("void setup(){}\nvoid loop(){}", replacing: old))
        #expect(!McuBuildOutput.looksLikePlaceholder("// placeholder", replacing: "// vide"))
    }

    @Test
    func roomyPartition() {
        let s3 = McuTarget(fqbn: "esp32:esp32:esp32s3", options: ["FlashSize": "16M", "PSRAM": "opi"], baud: 115_200)
        #expect(s3.withRoomyPartition.options["PartitionScheme"] == "app3M_fat9M_16MB")
        #expect(McuTarget(fqbn: "esp32:esp32:esp32", options: ["FlashSize": "8M"], baud: 115_200).withRoomyPartition.options["PartitionScheme"] == "default_8MB")
        #expect(McuTarget(fqbn: "esp32:esp32:esp32", options: ["FlashSize": "4M"], baud: 115_200).withRoomyPartition.options["PartitionScheme"] == nil)
        #expect(McuTarget(fqbn: "esp32:esp32:nano_nora", options: ["FlashSize": "16M"], baud: 115_200).withRoomyPartition.options["PartitionScheme"] == nil)
        let chosen = McuTarget(fqbn: "esp32:esp32:esp32s3", options: ["FlashSize": "16M", "PartitionScheme": "huge_app"], baud: 115_200)
        #expect(chosen.withRoomyPartition == chosen, "un choix d'emm reste")
    }

    @Test
    func doubleCarriageReturn() {
        var lines: [String] = [], partial = ""
        TerminalText.apply("Compteur: 310\r\r\nCompteur: 311\r\r\n", lines: &lines, partial: &partial)
        #expect(lines == ["Compteur: 310", "Compteur: 311"])
        lines = []; partial = ""
        TerminalText.apply(" 10%\r 50%\r100%\n", lines: &lines, partial: &partial)
        #expect(lines == ["100%"])
        lines = []; partial = ""
        TerminalText.apply("Counter: 7\r", lines: &lines, partial: &partial)
        TerminalText.apply("\r\n", lines: &lines, partial: &partial)
        #expect(lines == ["Counter: 7"], "cut between two reads")
    }

    @Test
    func theTestProgramSkipsInputOnlyPins() {
        let sketch = McuDiag.sketch(pins: [0, 35], sda: nil, scl: nil)
        #expect(sketch.contains("GPIO_IS_VALID_OUTPUT_GPIO"))
        #expect(sketch.contains("hi=-2;lo=-2"))
    }

    @Test
    func aPinReportIsExplained() {
        let r = McuDiag.parse("DIAG;BEGIN\nDIAG;PIN;35;free=1;up=-2;down=-2;hi=-2;lo=-2\nDIAG;DONE")
        #expect(McuDiag.explain(r.pins[0]).contains("INPUT ONLY"))
        #expect(!McuDiag.explain(r.pins[0]).contains("short"))
        let bad = McuDiag.Pin(pin: 4, free: 1, up: 1, down: 1, hi: 1, lo: 1)
        #expect(McuDiag.explain(bad).contains("DOES NOT FOLLOW"))
    }

    @Test func aSliceDecodesWithinItsBounds() {
        let big = Data(repeating: 0x41, count: 300) + Data("é".utf8)
        let slice = big.suffix(100)
        let d = TerminalText.decode(slice)
        #expect(d.text.hasSuffix("é"))
        #expect(d.rest.isEmpty)
    }

    @Test func aCutCharacterWaitsForItsEnd() {
        let cut = Data([0x41, 0xC3])
        let d = TerminalText.decode(cut.suffix(2))
        #expect(d.text == "A")
        #expect(d.rest == Data([0xC3]))
        #expect(TerminalText.decode(Data()).text == "")
    }

    @Test func aFloodIsCappedAndWatched() {
        let d = SerialDigester()
        let flood = Data(String(repeating: "TOUCH x=214 y=214 center\r\n", count: 5_000).utf8) + Data("half a line".utf8)
        let started = Date()
        let out = d.digest(flood, now: Date(timeIntervalSince1970: 1_000_000))
        #expect(Date().timeIntervalSince(started) < 1.0)
        let shown = out.items.filter { if case .line = $0 { true } else { false } }.count
        #expect(shown == SerialDigester.maxLines)
        #expect(out.skipped == 5_000 - SerialDigester.maxLines)
        #expect(out.items.contains { if case .notice(let n) = $0 { n.contains("same line") } else { false } })
        #expect(out.partial == "half a line")
    }

    @Test func watchingStaysFast() {
        var w = SerialWatch()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let started = Date()
        for i in 0..<20_000 { _ = w.feed("line \(i % 7) value \(i)", at: t0.addingTimeInterval(Double(i) * 0.001)) }
        #expect(Date().timeIntervalSince(started) < 2.0)
    }
}
