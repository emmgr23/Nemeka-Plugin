import Foundation
import IOKit
import NemekaKit

/// THE BOARDS PLUGGED IN, and the ones seen before. macOS tells when one comes or goes: nothing is polled.
final class McuBoards {
    static let shared = McuBoards()

    private(set) var ports: [McuPort] = []
    private(set) var known: [KnownBoard] = []
    /// Being read by esptool right now, and why a chip could not be read (by key).
    private(set) var identifying: Set<String> = []
    private(set) var identifyProblem: [String: String] = [:]
    /// The board the page shows, and the one a tool uses when several are plugged in.
    var chosen: String?

    /// A flash makes the board go and come back: it is not read again meanwhile.
    private var quietUntil: [String: Date] = [:]
    /// One program per port: the ports a tool holds now.
    private var inUse: [String: Int] = [:]
    func take(_ key: String) { inUse[key, default: 0] += 1 }
    func give(_ key: String) { let n = (inUse[key] ?? 1) - 1; inUse[key] = n > 0 ? n : nil }
    private(set) var noEspressifAnswer: Set<String> = []
    func saidNotEspressif(_ key: String) -> Bool { noEspressifAnswer.contains(key) || board(key)?.notEspressif == true }
    private var pending: Task<Void, Never>?

    nonisolated static var url: URL { McuToolchain.state.appendingPathComponent("boards.json") }

    init() {
        known = Store.load([KnownBoard].self, from: Self.url) ?? []
        for i in known.indices where known[i].edited != true {
            if let chip = known[i].chip, let fixed = McuTarget.forChip(chip), known[i].target.fqbn != fixed.fqbn { known[i].target = fixed }
        }
    }

    func start() {
        UsbWatch.start()
        refresh()
        Log.info("\(ports.count) board(s) plugged in, of \(UsbWatch.ports().count) serial port(s) on this Mac. \(known.count) known.")
    }

    /// A USB port is born in several steps: read half a second later.
    func changed() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { refresh() }
        }
    }

    func refresh() {
        let now = UsbWatch.ports().filter(McuUSB.isBoard).sorted { $0.path < $1.path }
        let fresh = now.filter { p in !ports.contains { $0.path == p.path && $0.key == p.key } }
        ports = now
        if let c = chosen, board(c) == nil, port(c) == nil { chosen = nil }
        for p in fresh {
            let quiet = (quietUntil[p.key] ?? .distantPast) > Date()
            remember(p)
            Log.info("Microcontrollers: \(p.product.isEmpty ? "board" : p.product) on \(p.shortPort) (\(String(format: "%04X:%04X", p.vendorID, p.productID)))\(quiet ? ", back after flashing" : "").")
            // The monitor follows its board, plugged somewhere else or back after a flash.
            if let m = SerialSessions.shared.existing(p.key), m.wantsOpen {
                m.follow(p.path)
                if !m.isOpen { m.start() }
            }
            if quiet { continue }
            if chosen == nil || port(chosen!) == nil { chosen = p.key }
            // Read once: a board already known is not restarted each time.
            if chip(p.key) == nil, McuUSB.probesByItself(vendorID: p.vendorID) { Task { await identify(p) } }
        }
    }

    func quiet(_ key: String, seconds: Double = 25) { quietUntil[key] = Date().addingTimeInterval(seconds) }

    func port(_ key: String) -> McuPort? { ports.first { $0.key == key } }
    func board(_ key: String) -> KnownBoard? { known.first { $0.key == key } }
    func chip(_ key: String) -> McuChip? { board(key)?.chip }
    func guess(_ p: McuPort) -> McuGuess { McuUSB.guess(vendorID: p.vendorID, productID: p.productID, product: p.product) }
    func displayName(_ p: McuPort) -> String { board(p.key)?.name ?? guess(p).name }

    func family(_ key: String) -> McuFamily {
        if let p = port(key) { return guess(p).family }
        switch board(key)?.target.pack {
        case .esp32, .esp8266: return .esp32
        case .pico: return .rp2040
        case .avr: return .avr
        case nil: return .unknown
        }
    }

    private func remember(_ p: McuPort) {
        if let i = known.firstIndex(where: { $0.key == p.key }) {
            known[i].lastSeen = Date(); known[i].lastPort = p.path
        } else {
            let g = guess(p)
            known.insert(KnownBoard(key: p.key, name: g.name, chip: nil, target: McuTarget.from(chip: nil, guess: g, port: p), lastSeen: Date(), lastPort: p.path, edited: nil), at: 0)
        }
        save()
    }

    private func change(_ key: String, _ body: (inout KnownBoard) -> Void) {
        guard let i = known.firstIndex(where: { $0.key == key }) else { return }
        body(&known[i])
        save()
    }

    func setTarget(_ key: String, _ target: McuTarget, edited: Bool = true) {
        guard board(key)?.target != target else { return }
        change(key) { $0.target = target; $0.edited = edited ? true : nil }
        SerialSessions.shared.existing(key)?.setBaud(target.baud)
    }

    /// The last program sent, and when: newer than any note.
    func noteProgram(_ key: String, _ what: String) { change(key) { $0.lastProgram = String(what.prefix(240)); $0.lastProgramAt = Date() } }

    func forget(_ key: String) {
        known.removeAll { $0.key == key }
        if chosen == key { chosen = nil }
        save()
    }

    private func save() { Store.save(known, to: Self.url) }

    nonisolated static func noEspressifChip(_ output: String) -> Bool {
        output.contains("Failed to connect to Espressif") || output.contains("No serial data received")
    }

    /// READS THE CHIP: esptool restarts the board to do it. A board that is not an ESP32 is asked once, not at every gesture.
    func identify(_ p: McuPort, force: Bool = false) async {
        guard guess(p).family == .esp32, !identifying.contains(p.key), force || !saidNotEspressif(p.key), force || inUse[p.key] == nil else { return }
        guard let esptool = McuToolchain.esptool else {
            identifyProblem[p.key] = "Install the ESP32 boards to read the chip."
            return
        }
        identifying.insert(p.key)
        identifyProblem[p.key] = nil
        defer { identifying.remove(p.key) }
        let monitor = SerialSessions.shared.existing(p.key)
        let reopen = monitor?.isOpen ?? false
        await monitor?.stopAndWait()
        quiet(p.key, seconds: 8)
        var r = await Program.run(esptool.path, ["--port", p.path, "flash_id"], timeout: 30)
        if r.output.contains("invalid choice") { r = await Program.run(esptool.path, ["--port", p.path, "flash-id"], timeout: 30) }
        if reopen { try? await Task.sleep(for: .milliseconds(600)); monitor?.start() }
        guard let chip = McuChip.parse(r.output) else {
            identifyProblem[p.key] = "esptool could not read the chip. " + McuToolchain.lastLines(r.output)
            if Self.noEspressifChip(r.output) {
                noEspressifAnswer.insert(p.key)
                if board(p.key)?.notEspressif != true { change(p.key) { $0.notEspressif = true } }
                identifyProblem[p.key] = "No ESP32 chip answered on this port: it may be another kind of board (its maker's own tools program it), or an ESP32 that needs its BOOT button held. “Read the chip” tries again."
            }
            Log.info("Microcontrollers: esptool on \(p.shortPort) failed: \(McuToolchain.lastLines(r.output))")
            return
        }
        noEspressifAnswer.remove(p.key)
        let g = guess(p)
        change(p.key) {
            $0.chip = chip; $0.notEspressif = nil
            if !g.certain { $0.name = chip.shortName }
            if $0.edited != true { $0.target = McuTarget.from(chip: chip, guess: g, port: p) }
        }
        Log.info("Microcontrollers: \(chip.chip), \(chip.memory) on \(p.shortPort).")
    }

    /// OUT OF DOWNLOAD MODE: some boards stay there after an upload, and their program does not run.
    func wakeFromDownload(_ p: McuPort) async -> Bool {
        guard guess(p).family == .esp32, let esptool = McuToolchain.esptool else { return false }
        await SerialSessions.shared.existing(p.key)?.stopAndWait()
        quiet(p.key, seconds: 8)
        return await Program.run(esptool.path, ["--port", p.path, "--after", "watchdog-reset", "chip-id"], timeout: 30).status == 0
    }
}

/// USB, as macOS sees it: the serial ports, the board behind each one, and a call at each plug.
nonisolated enum UsbWatch {
    nonisolated(unsafe) private static var notifyPort: IONotificationPortRef?
    nonisolated(unsafe) private static var iterators: [io_iterator_t] = []

    static func start() {
        guard notifyPort == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(p, DispatchQueue.main)
        notifyPort = p
        for kind in ["IOServiceFirstMatch", "IOServiceTerminate"] {
            var it: io_iterator_t = 0
            let r = IOServiceAddMatchingNotification(p, kind, IOServiceMatching("IOSerialBSDClient"), { _, iterator in
                UsbWatch.drain(iterator)
                Task { @MainActor in McuBoards.shared.changed() }
            }, nil, &it)
            // Emptying the iterator arms the notification.
            if r == KERN_SUCCESS { drain(it); iterators.append(it) }
        }
    }

    static func drain(_ it: io_iterator_t) { while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) } }

    static func ports() -> [McuPort] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [McuPort] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = property(service, "IOCalloutDevice", parents: false) as? String else { continue }
            func int(_ k: String) -> Int { (property(service, k) as? NSNumber)?.intValue ?? 0 }
            func text(_ keys: String...) -> String { keys.lazy.compactMap { property(service, $0) as? String }.first { !$0.isEmpty } ?? "" }
            out.append(McuPort(path: path, vendorID: int("idVendor"), productID: int("idProduct"), product: text("USB Product Name", "kUSBProductString"),
                               vendor: text("USB Vendor Name", "kUSBVendorString"), serial: text("USB Serial Number", "kUSBSerialNumberString"), location: int("locationID")))
        }
        return out
    }

    /// Of the port, or of the USB device that carries it.
    private static func property(_ entry: io_registry_entry_t, _ key: String, parents: Bool = true) -> Any? {
        IORegistryEntrySearchCFProperty(entry, "IOService", key as CFString, kCFAllocatorDefault, parents ? 0x1 | 0x2 : 0)
    }
}
