import Foundation
import Testing
@testable import Boards
@testable import NemekaKit

struct WorkTests {
    /// Nothing is downloaded without a yes, even for someone who chose not to be asked.
    @Test func everyDownloadAsks() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Boards")
        let asks = try ["Work.swift", "IDF.swift", "Packages.swift"].flatMap { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8).components(separatedBy: "Plugin.shared.confirm(").dropFirst() }
        let downloads = asks.filter { $0.contains("verb: \"Install\"") || $0.contains("verb: \"Download\"") }
        #expect(downloads.count >= 5)
        #expect(downloads.allSatisfy { $0.contains("always: true)") })
    }

    /// The person pressed Stop: the build stops with the call, also when it had not started yet.
    @Test func aProgramStopsWithItsCall() async throws {
        let began = Date()
        let long = Task { await Program.run("/bin/sleep", ["60"], timeout: 90) }
        try await Task.sleep(for: .milliseconds(300))
        long.cancel()
        #expect(await long.value.status == -2)
        let early = Task { withUnsafeCurrentTask { $0?.cancel() }; return await Program.run("/bin/sleep", ["60"], timeout: 90) }
        #expect(await early.value.status == -2)
        #expect(Date().timeIntervalSince(began) < 20)
        #expect(await Program.run("/bin/echo", ["hello"], timeout: 10).output == "hello\n")
    }

    @Test func aPasswordInClearIsRefusedAndASetupPageIsNot() {
        #expect(McuWork.wifiSecret(in: "WiFi.begin(\"home\", \"secret123\");") != nil)
        #expect(McuWork.wifiSecret(in: "const char* password = \"secret123\";") != nil)
        #expect(McuWork.wifiSecret(in: "WiFi.softAP(\"Setup\"); String password = \"\"; // pass = \"x\"") == nil)
        #expect(McuWork.wifiSecret(in: "WiFi.begin(ssid, pass);") == nil)
    }

    @Test func buildingWithoutTheBoardTakesTheOneThatHadTheProgram() {
        func known(_ key: String, _ program: String?, _ days: Double) -> KnownBoard {
            KnownBoard(key: key, name: key, chip: nil, target: McuTarget(fqbn: "esp32:esp32:esp32", options: [:], baud: 115_200), lastSeen: Date(timeIntervalSinceNow: -days * 86_400), lastPort: "", lastProgram: program, lastProgramAt: Date())
        }
        let all = [known("new", nil, 1), known("clock", "desk-clock (/x/desk-clock), flashed by this plugin", 30)]
        #expect(McuWork.fallback("desk-clock", known: all) == "clock")
        #expect(McuWork.fallback("other", known: all) == "new")
        #expect(McuWork.fallback(nil, known: []) == nil)
    }

    @Test func rawBytesReadLikeAnEditor() {
        #expect(McuWork.hexDump(Data("Hi\u{0}".utf8)).hasPrefix("48 69 00"))
        #expect(McuWork.hexDump(Data()) == "(no bytes)")
        #expect(McuWork.hexDump(Data(repeating: 1, count: 3_000)).contains("952 more bytes"))
    }

    @Test func anUnreadChipIsNeverPresentedAsKnown() {
        let said = McuWork.unreadChip(usb: "1A86:7523", product: "USB Serial", problem: nil, hasEsptool: false, guess: "esp32:esp32:esp32")
        #expect(said.contains("CHIP NOT READ") && said.contains("a guess") && said.contains("install"))
        #expect(McuWork.unreadChip(usb: "", product: "", problem: nil, hasEsptool: true, guess: "x", notEspressif: true).contains("never build or flash"))
    }

    @Test func theNewestStableIDF() {
        #expect(McuIDF.stable("v6.1.1\nv5.5.7\nrelease/v6.2\nmaster\nv6.0.3") == "v6.1.1")
        #expect(McuIDF.stable("master") == nil)
        let env = McuIDF.exported("PATH=/tools/cmake/bin:$PATH\nIDF_PYTHON_ENV_PATH=/env\nnot a line", over: ["PATH": "/usr/bin"])
        #expect(env["PATH"] == "/tools/cmake/bin:/usr/bin" && env["IDF_PYTHON_ENV_PATH"] == "/env" && env.count == 2)
    }

    @Test func aNoteHasOneNamePerModel() {
        #expect(Notes.slug("Waveshare ESP32-S3 Touch LCD 1.85C") == "waveshare-esp32-s3-touch-lcd-1-85c")
        #expect(Notes.slug("Écran é") == "ecran-e")
        #expect(Notes.slug("../..") == "")
    }

    @Test func jsonKeepsWholeNumbersWhole() {
        let v: JSONValue = ["n": 3, "x": 1.5, "list": [true, nil, "a"]]
        #expect(v.text.contains("\"n\":3") && !v.text.contains("3.0"))
        #expect((try? JSONDecoder().decode(JSONValue.self, from: Data(v.text.utf8))) == v)
        #expect(JSONValue.string("12").intValue == 12 && JSONValue.number(1e300).intValue == nil)
    }
}
