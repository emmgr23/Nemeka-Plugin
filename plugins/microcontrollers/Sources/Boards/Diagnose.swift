import Foundation

/// MEASURE INSTEAD OF GUESSING: a small program tests the pins and the I2C bus, a pattern tests a screen,
/// and this file reads what the board answers.
nonisolated enum McuDiag {
    static let maxPins = 16
    static let sketchName = "nemeka-diagnose"

    static func pins(from text: String) -> [Int] {
        var seen = Set<Int>()
        return text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            .filter { (0...99).contains($0) && seen.insert($0).inserted }
    }

    static func sketch(pins: [Int], sda: Int?, scl: Int?) -> String {
        let list = pins.prefix(maxPins).map(String.init).joined(separator: ", ")
        let i2c = (sda != nil && scl != nil)
        let scan = !i2c ? "" : """
              Serial.print("DIAG;I2C;sda=\(sda ?? -1);scl=\(scl ?? -1);found=");
              bool first = true;
              for (int a = 1; a < 127; a++) {
                Wire.beginTransmission(a);
                if (Wire.endTransmission() == 0) {
                  if (!first) Serial.print(",");
                  Serial.print("0x");
                  if (a < 16) Serial.print("0");
                  Serial.print(a, HEX);
                  first = false;
                }
              }
              Serial.println();
            """
        return """
        // Test written by Nemeka. It replaces the program of the board:
        // flash the project again afterwards. Each result is a line “DIAG;...”.
        #include <Arduino.h>
        \(i2c ? "#include <Wire.h>" : "")

        const int PINS[] = {\(list.isEmpty ? "-1" : list)};
        const int N = \(pins.isEmpty ? 0 : min(pins.count, maxPins));

        // A healthy pin reads 1 then 0 when driven. Left free, its level says if the board pulls it.
        // An INPUT ONLY pin (GPIO 34 to 39 of the ESP32) is only read, and marked -2.
        bool canDrive(int pin) {
        #if defined(GPIO_IS_VALID_OUTPUT_GPIO)
          return GPIO_IS_VALID_OUTPUT_GPIO(pin);
        #elif defined(digitalPinCanOutput)
          return digitalPinCanOutput(pin);
        #else
          return true;
        #endif
        }

        void probe(int pin) {
          pinMode(pin, INPUT);
          delay(2);
          int level = digitalRead(pin);
          if (!canDrive(pin)) {
            Serial.print("DIAG;PIN;");
            Serial.print(pin);
            Serial.print(";free="); Serial.print(level);
            Serial.println(";up=-2;down=-2;hi=-2;lo=-2");
            return;
          }
          pinMode(pin, INPUT_PULLUP);
          delay(2);
          int up = digitalRead(pin);
          int down = -1;
        #ifdef INPUT_PULLDOWN
          pinMode(pin, INPUT_PULLDOWN);
          delay(2);
          down = digitalRead(pin);
        #endif
          pinMode(pin, OUTPUT);
          digitalWrite(pin, HIGH);
          delay(2);
          int p1 = digitalRead(pin);
          digitalWrite(pin, LOW);
          delay(2);
          int p0 = digitalRead(pin);
          pinMode(pin, INPUT);
          Serial.print("DIAG;PIN;");
          Serial.print(pin);
          Serial.print(";free="); Serial.print(level);
          Serial.print(";up="); Serial.print(up);
          Serial.print(";down="); Serial.print(down);
          Serial.print(";hi="); Serial.print(p1);
          Serial.print(";lo="); Serial.println(p0);
        }

        void report() {
          Serial.println("DIAG;BEGIN");
          for (int i = 0; i < N; i++) probe(PINS[i]);
        \(scan)
          Serial.println("DIAG;DONE");
        }

        void setup() {
          Serial.begin(115200);
          delay(3000);
        \(i2c ? "  Wire.begin(\(sda ?? -1), \(scl ?? -1));" : "")
          report();
        }

        void loop() {
          delay(5000);
          report();
        }

        """
    }

    nonisolated struct Pin: Equatable {
        var pin: Int
        var free: Int, up: Int, down: Int, hi: Int, lo: Int
    }

    nonisolated struct Report: Equatable {
        var pins: [Pin] = []
        var i2c: [String]?
        var complete = false
        var isEmpty: Bool { pins.isEmpty && i2c == nil }
    }

    static func parse(_ serial: String) -> Report {
        var done: Report?
        var current = Report()
        for raw in serial.split(whereSeparator: \.isNewline) {
            guard let start = raw.range(of: "DIAG;") else { continue }
            let parts = raw[start.lowerBound...].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            switch parts[1] {
            case "BEGIN": current = Report()
            case "DONE": current.complete = true; done = current
            case "PIN" where parts.count >= 8:
                func v(_ i: Int) -> Int { Int(parts[i].split(separator: "=").last ?? "") ?? -1 }
                if let pin = Int(parts[2]) { current.pins.append(Pin(pin: pin, free: v(3), up: v(4), down: v(5), hi: v(6), lo: v(7))) }
            case "I2C":
                let found = parts.first { $0.hasPrefix("found=") }.map { String($0.dropFirst(6)) } ?? ""
                current.i2c = found.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            default: break
            }
        }
        return done ?? current
    }

    static func explain(_ p: Pin) -> String {
        if p.hi == -2 {
            return "pin \(p.pin): INPUT ONLY on this chip (it cannot be driven and has no internal pull-up or pull-down), so only its level was read: \(p.free) when left free. With a button on it, read again while the button is held to see it change."
        }
        if p.hi != 1 || p.lo != 0 {
            return "pin \(p.pin): DOES NOT FOLLOW when driven (read \(p.hi) when driven high, \(p.lo) when driven low). Something on the board holds it: a short, or another chip driving it."
        }
        var notes: [String] = []
        if p.up == 0 { notes.append("held low even against the internal pull-up (a strong pull-down or a chip driving it)") }
        else if p.down == 1 { notes.append("held high even against the internal pull-down (a strong pull-up or a chip driving it)") }
        else if p.free == 0 { notes.append("reads 0 when left free (a weak pull-down on the board)") }
        else if p.down == -1 { notes.append("reads \(p.free) when left free") }
        else { notes.append("reads 1 when left free (a weak pull-up, or floating)") }
        return "pin \(p.pin): drives fine (1 then 0), " + notes.joined(separator: ", ") + "."
    }

    static func text(_ r: Report) -> String {
        guard !r.isEmpty else {
            return "MEASURED: nothing. The board printed no DIAG line. Read the serial again in a few seconds (the test repeats every 5 s); if it stays silent, the test program is not running."
        }
        var out = ["MEASURED ON THE BOARD" + (r.complete ? "" : " (the pass was cut short, read again for the rest)") + ":"]
        out += r.pins.map { "- " + explain($0) }
        if let i2c = r.i2c {
            out.append(i2c.isEmpty ? "- I2C: nothing answers. Wrong pins, no pull-ups, or the chips are held in reset."
                                   : "- I2C: \(i2c.count) chip(s) answer at \(i2c.joined(separator: ", ")).")
        }
        out.append("These lines are facts. Change ONE thing at a time, and write what was measured in the board note.")
        return out.joined(separator: "\n")
    }

    static let patternSnippet = """
        // Test pattern of Nemeka. Call nemekaPattern(*gfx, width, height) once the screen is initialised.
        // Top to bottom: BLACK, RED, GREEN, BLUE, WHITE, GREY, then 16 columns (bit 15 on the left ... bit 0 on the right).
        template <typename G> void nemekaPattern(G &g, int w, int h) {
          g.fillScreen(0x0000);
          const uint16_t bands[6] = {0x0000, 0xF800, 0x07E0, 0x001F, 0xFFFF, 0x8410};
          int top = h / 6, bh = h / 12;
          for (int i = 0; i < 6; i++) g.fillRect(0, top + i * bh, w, bh, bands[i]);
          int cw = (w * 5 / 8) / 16, x0 = (w - cw * 16) / 2, y = top + 6 * bh + bh / 4;
          for (int i = 0; i < 16; i++) g.fillRect(x0 + i * cw, y, cw - 1, bh * 3 / 2, (uint16_t)(1u << (15 - i)));
        }
        """

    static func mask(_ bits: Set<Int>) -> UInt16 { bits.reduce(UInt16(0)) { $0 | (1 << UInt16($1)) } }

    static func missingBits(_ bits: [Int]) -> String {
        let set = Set(bits.filter { (0...15).contains($0) })
        guard !set.isEmpty else { return "No missing column: every bit of the colour reaches the screen. The data path is right; a wrong colour then comes from the screen's settings (init sequence, inversion, colour order), not from a wire." }
        let sorted = set.sorted(by: >).map(String.init).joined(separator: ", ")
        for lines in [4, 8, 2] {
            for k in 0..<lines where set == Set(stride(from: k, through: 15, by: lines)) {
                return "Missing bits \(sorted): exactly the bits carried by data line D\(k) of a \(lines)-line bus. That ONE line does not reach the screen (always read as 0 if the columns are black, as 1 if they match a tinted background). Measure that pin with the pins test, and check it is driven during a transfer, before touching the init sequence. "
                    + "Until it is fixed, every colour drawn loses those bits, so a design shows other hues on the board than in a mockup "
                    + "(a turquoise that needs a lost green bit turns blue): use only colours whose lost bits are already 0 (colour & 0x\(String(Self.mask(set), radix: 16, uppercase: true)) == 0), "
                    + "show the mockup with those exact colours, and write that mask in the board note."
            }
        }
        let fields = [("red", 11...15), ("green", 5...10), ("blue", 0...4)].filter { !set.isDisjoint(with: Set($0.1)) }.map(\.0)
        return "Missing bits \(sorted): no single data line explains them (colours touched: \(fields.joined(separator: ", "))). Very dark columns are normal for the lowest bit or two of each colour. If whole colours are swapped or missing, look at the colour order (RGB/BGR), the pixel format (16 or 18 bits) and the byte order before the wiring."
    }
}

/// What code can see in a serial port without any model: a restart loop, a crash, the same line without end.
nonisolated struct SerialWatch {
    static let floodCount = 30
    static let floodWindow: TimeInterval = 10
    static let bootCount = 3
    static let bootWindow: TimeInterval = 30
    static let quiet: TimeInterval = 60

    private var recent: [(key: String, at: Date)] = []
    private var head = 0
    private var counts: [String: Int] = [:]
    private var boots: [Date] = []
    private var lastSaid: [String: Date] = [:]
    private var flooding: Set<String> = []

    static func shape(_ line: String) -> String {
        var out = ""
        var inNumber = false
        for c in line {
            if c.isNumber { if !inNumber { out.append("#") }; inNumber = true } else { out.append(c); inNumber = false }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    mutating func feed(_ line: String, at now: Date = Date()) -> String? {
        let lower = line.lowercased()
        if lower.contains("waiting for download") {
            return say("download", "the board is in download mode (\"waiting for download\"): its program is not running. Restart it, or flash again.", now)
        }
        if line.contains("Guru Meditation") || lower.contains("abort() was called") || lower.contains("stack overflow") {
            return say("crash", "the program crashed (\(line.trimmingCharacters(in: .whitespaces).prefix(80))).", now)
        }
        if line.contains("rst:0x") {
            boots.append(now)
            boots.removeAll { now.timeIntervalSince($0) > Self.bootWindow }
            if boots.count >= Self.bootCount {
                return say("bootloop", "the board restarted \(boots.count) times in \(Int(Self.bootWindow)) s: it is restarting in a loop.", now)
            }
            return nil
        }
        let key = Self.shape(line)
        guard key.count >= 3 else { return nil }
        while head < recent.count, now.timeIntervalSince(recent[head].at) > Self.floodWindow { dropOldest() }
        if !flooding.isEmpty { flooding = flooding.filter { counts[$0] != nil } }
        recent.append((key, now))
        counts[key, default: 0] += 1
        while recent.count - head > 400 { dropOldest() }
        if head > 1_000 { recent.removeFirst(head); head = 0 }
        let same = counts[key] ?? 0
        if same >= Self.floodCount, !flooding.contains(key) {
            flooding.insert(key)
            return say("flood:" + key, "the board printed the same line \(same) times in \(Int(Self.floodWindow)) s (\"\(line.trimmingCharacters(in: .whitespaces).prefix(60))\"). If the program is meant to print this often, ignore this. If not, something fires without a cause: an input read in a loop, or an event that never clears.", now)
        }
        return nil
    }

    private mutating func dropOldest() {
        let k = recent[head].key
        if let c = counts[k], c > 1 { counts[k] = c - 1 } else { counts[k] = nil }
        head += 1
    }

    private mutating func say(_ kind: String, _ text: String, _ now: Date) -> String? {
        if let last = lastSaid[kind], now.timeIntervalSince(last) < Self.quiet { return nil }
        lastSaid[kind] = now
        return text
    }
}
