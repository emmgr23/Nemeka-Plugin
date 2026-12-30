import Foundation
import Testing
@testable import Boards
@testable import NemekaKit

struct ChipsTests {
    private let index = Data("""
    {"packages":[{"name":"esp32","platforms":[
      {"version":"4.0.0","toolsDependencies":[
        {"packager":"esp32","name":"esp-x32","version":"2512"},{"packager":"esp32","name":"esp-rv32","version":"2512"},{"packager":"esp32","name":"esptool_py","version":"5.3.1"},
        {"packager":"esp32","name":"esp32s3-libs","version":"4.0.0"},{"packager":"esp32","name":"esp32-libs","version":"4.0.0"},{"packager":"esp32","name":"esp32p4_es-libs","version":"4.0.0"},
        {"packager":"arduino","name":"dfu-util","version":"0.11.0"}]},
      {"version":"4.1.0-rc1"},{"version":"3.10.0"}],
     "tools":[
      {"name":"esp-x32","version":"2512","systems":[{"host":"x86_64-apple-darwin","url":"https://e/x-intel","checksum":"SHA-256:AA","size":"5"},{"host":"arm64-apple-darwin","url":"https://e/x","checksum":"SHA-256:BB","size":"324"}]},
      {"name":"esp-rv32","version":"2512","systems":[{"host":"arm64-apple-darwin","url":"https://e/r","checksum":"SHA-256:CC","size":818}]},
      {"name":"esptool_py","version":"5.3.1","systems":[{"host":"x86_64-apple-darwin","url":"https://e/t","checksum":"SHA-256:DD","size":"61"}]},
      {"name":"esp32s3-libs","version":"4.0.0","systems":[{"host":"arm64-apple-darwin","url":"https://e/s3","checksum":"SHA-256:EE","size":"82"}]},
      {"name":"esp32-libs","version":"4.0.0","systems":[{"host":"arm64-apple-darwin","url":"https://e/32","checksum":"SHA-256:EE","size":"47"}]},
      {"name":"esp32p4_es-libs","version":"4.0.0","systems":[{"host":"arm64-apple-darwin","url":"https://e/p4","checksum":"SHA-256:EE","size":"110"}]}]}]}
    """.utf8)

    @Test func aBoardOnlyBringsTheToolsOfItsChip() {
        let all = Chips.tools("4.0.0", in: index)
        func names(_ chips: Set<String>) -> [String] { all.filter { $0.serves(chips) }.map(\.name) }
        #expect(all.count == 6 && Chips.tools("9.9.9", in: index).isEmpty && Chips.tools("4.0.0", in: Data()).isEmpty)
        #expect(names(["esp32s3"]) == ["esp-x32", "esptool_py", "esp32s3-libs"])
        // The plain ESP32 is not the prefix of all the others.
        #expect(names(["esp32"]) == ["esp-x32", "esptool_py", "esp32-libs"])
        #expect(names(["esp32p4"]) == ["esp-rv32", "esptool_py", "esp32p4_es-libs"])
        #expect(names([]) == ["esptool_py"])
        #expect(names(["esp32s3", "esp32c6"]).contains("esp-rv32"))
    }

    @Test func theArchiveOfThisMacAndTheIntelOneOnlyWhenThereIsNoOther() {
        let all = Chips.tools("4.0.0", in: index)
        #if arch(arm64)
        #expect(all.first?.url == "https://e/x" && all.first?.sha256 == "bb" && all.first?.bytes == 324)
        #expect(all.first { $0.name == "esp-rv32" }?.bytes == 818)
        #expect(all.first { $0.name == "esptool_py" }?.url == "https://e/t")
        #endif
        #expect(Chips.newest(in: index) == "4.0.0" && Chips.newest(in: Data("{}".utf8)) == nil)
    }

    /// The name arduino-cli gave to this very folder on a Mac: another formula and it would download everything a second time.
    @Test func theFolderOfAnOlderVersionIsTheOneOfArduino() {
        #expect(Chips.olderName("esp-rv32", "2511") == "esp32_esp-rv32_2511_331e4d78533fd380")
    }

    @Test func theChipOfABoardThatHasItsOwnName() {
        let boards = "menu.x=y\nXIAO_ESP32C3.name=XIAO\nXIAO_ESP32C3.build.mcu=esp32c3\nXIAO_ESP32C3.build.core=esp32\n"
        #expect(Chips.mcu(of: "XIAO_ESP32C3", in: boards) == "esp32c3" && Chips.mcu(of: "XIAO_ESP32C", in: boards) == nil)
        #expect(Chips.chip(of: "esp32:esp32:esp32s3:CDCOnBoot=cdc") == "esp32s3" && Chips.chip(of: "arduino:avr:uno") == nil)
    }

    @Test func anArchiveIsCheckedByItsContent() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("chips-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        #expect(Chips.sha256(of: f) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && Chips.sha256(of: f.appendingPathExtension("no")).isEmpty)
    }
}
