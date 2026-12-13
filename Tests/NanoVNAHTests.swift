// sources: Sources/Release.swift Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/Calibration.swift Sources/CalibrationRun.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/NanoVNAH.swift Sources/Serial.swift

import Foundation

/// A stand-in for the NanoVNA-H's shell, written from its firmware's source (hugen79/NanoVNA-H at
/// 8ac9166, the v0.2.3-2-g8ac9166 on the bench) and the replies measured from it: `scan` answers
/// nothing and leaves the analyser paused, the readings are read back with `frequencies` and
/// `data`, `sweep` ignores a point count, and with the correction on, any new range works the
/// calibration out again from the slot saved or recalled last.
final class FakeH: Shell {
    /// A calibration, as the firmware keeps one: its status words and which measurement made it.
    struct Cal: Equatable {
        var status: Set<String> = []
        var made = "none"
    }

    var log: [String] = []
    var board = "NanoVNA-H"
    var home = (500_000_000, 900_000_000)
    var freqs: [Int] = []
    var paused = false
    var applied = true
    var cal = Cal(status: ["load", "Es", "Er"], made: "slot 0")
    var slots: [Int: (home: (Int, Int), cal: Cal)] = [0: ((500_000_000, 900_000_000), Cal(status: ["load", "Es", "Er"], made: "slot 0"))]
    var lastSaved = 0
    var s11 = Complex(0.2, 0.1)
    var measured: [[Complex]] = [[], []]
    /// Which calibration corrected the last scan, if any.
    var correctedWith: String?

    init() { setFrequencies(home.0, home.1, 101) }

    static func raw(_ g: Complex) -> Complex { Complex(0.05, 0.01) + Complex.polar(0.9, -0.4) * g / (Complex.one - Complex(0.1) * g) }

    private func setFrequencies(_ start: Int, _ stop: Int, _ points: Int) {
        freqs = (0..<101).map { i in i < points ? start + Int((Int64(i) * Int64(stop - start)) / Int64(points - 1)) : 0 }
    }

    /// cal_interpolate(lastsaveid): the slot's calibration, for these frequencies.
    private func interpolate() {
        if let slot = slots[lastSaved] { cal = slot.cal; cal.status.formUnion(["applied"]) }
    }

    /// Scans to cut short, as a touch or the jog switch does: only the first point is measured,
    /// the rest of the arrays stay as the scan before left them.
    var cutShort = 0
    /// Its own sweep set by centre and span: `sweep` says the centre and the span made negative.
    var centreSpan = false
    private var scans = 0

    private func measure() {
        let corrected = applied && cal.made != "none"
        correctedWith = corrected ? cal.made : nil
        let points = freqs.filter { $0 != 0 }.count
        scans += 1
        // A little noise, as real readings have: no two scans read exactly alike.
        let noise = Complex(1e-8 * Double(scans % 7 + 1), 0)
        let fresh = [Array(repeating: (corrected ? s11 : Self.raw(s11)) + noise, count: points), Array(repeating: Complex(0.01) + noise, count: points)]
        guard cutShort > 0 else { return measured = fresh }
        cutShort -= 1
        measured = (0..<2).map { ch in (0..<points).map { $0 == 0 ? fresh[ch][0] : ($0 < measured[ch].count ? measured[ch][$0] : .zero) } }
    }

    func bytes(_ cmd: String, count: Int, timeout: Double) throws -> [UInt8] {
        log.append(cmd)
        // A screen of one colour, high byte first: red 31, green 0, blue 31 is 0xF81F.
        return (0..<count).map { $0 % 2 == 0 ? 0xF8 : 0x1F }
    }

    func command(_ cmd: String, timeout: Double) throws -> [String] {
        log.append(cmd)
        let words = cmd.split(separator: " ").map(String.init)
        let args = words.dropFirst().compactMap { Int($0) }
        switch words.first {
        case "info": return ["Kernel:       4.0.0", "Architecture: ARMv6-M", "Board:        \(board)", "Build time:   Oct 18 2019 - 16:10:54"]
        case "version": return ["v0.2.3-2-g8ac9166"]
        case "vbat": return ["3469 mV"]
        case "sweep":
            if args.isEmpty {
                return [centreSpan ? "\((home.0 + home.1) / 2) \(home.0 - home.1) 101" : "\(home.0) \(home.1) 101"]
            }
            centreSpan = false
            home = (args[0], args.count > 1 ? args[1] : home.1)
            setFrequencies(home.0, home.1, 101)
            if applied { interpolate() }
            return []
        case "scan":
            guard args.count == 2 || args.count == 3 else { return ["usage: sweep {start(Hz)} {stop(Hz)} [points]"] }
            let points = args.count == 3 ? args[2] : 101
            guard points > 0, points <= 101 else { return ["sweep points exceeds range"] }
            paused = true
            setFrequencies(args[0], args[1], points)
            if applied { interpolate() }
            measure()
            return []
        case "frequencies": return freqs.filter { $0 != 0 }.map(String.init)
        case "data":
            let n = args.first ?? 0
            guard n == 0 || n == 1 else { return [] }
            return measured[n].map { String(format: "%.9f %.9f", $0.re, $0.im) }
        case "resume":
            setFrequencies(home.0, home.1, 101)
            if applied { interpolate() }
            paused = false
            return []
        case "cal":
            if words.count == 1 {
                let order = ["load", "open", "short", "thru", "isoln", "Es", "Er", "Et"]
                return [order.filter { cal.status.contains($0) }.map { $0 + " " }.joined() + (applied ? "cal'ed " : "")]
            }
            switch words[1] {
            case "on": applied = true
            case "off": applied = false
            case "reset": cal = Cal(); applied = false
            case "load", "open", "short", "thru", "isoln":
                cal.status.insert(words[1])
                if words[1] == "open" || words[1] == "short" { applied = false }
            case "done":
                if cal.status.remove("open") != nil { cal.status.insert("Es") }
                if cal.status.remove("short") != nil { cal.status.insert("Er") }
                if cal.status.remove("thru") != nil { cal.status.insert("Et") }
                cal.made = "made here"
                applied = true
            default: return ["usage: cal [load|open|short|thru|isoln|done|reset|on|off|in]"]
            }
            return []
        case "save":
            guard let n = args.first, (0..<5).contains(n) else { return ["save {id}"] }
            slots[n] = (home, cal)
            lastSaved = n
            return []
        case "recall":
            guard let n = args.first, (0..<5).contains(n) else { return ["recall {id}"] }
            if let slot = slots[n] {
                home = slot.home
                cal = slot.cal
                applied = true
                lastSaved = n
                setFrequencies(home.0, home.1, 101)
            }
            paused = false
            return []
        default: return ["\(words.first ?? "") ?"]
        }
    }
}

/// DiSlord's firmware on the H, written from its source (DiSlord/NanoVNA-D at v1.2.46) and not yet
/// measured: `scan start stop points mask` prints what the mask asks for, a scan's point count
/// becomes the analyser's own, a calibration step measures the standard over the analyser's own
/// sweep, the calibration stays in memory whatever the range, and an empty slot loads nothing.
final class FakeD: Shell {
    var log: [String] = []
    var board = "NanoVNA"
    var lcd = "320x240"
    /// Before 1.0.38: no bracket on the version line.
    var old = false
    /// Its screen shows the range as centre and span.
    var centreSpan = true
    /// frequency0, frequency1 and sweep_points.
    var own = (start: 500_000_000, stop: 900_000_000, points: 101)
    var paused = false
    var applied = true
    var status: Set<String> = ["load", "Es", "Er"]
    var made = "slot 0"
    var calRange = (start: 500_000_000, stop: 900_000_000, points: 101)
    var slots: [Int: (own: (Int, Int, Int), status: Set<String>, made: String)] = [0: ((500_000_000, 900_000_000, 101), ["load", "Es", "Er"], "slot 0")]
    /// The ranges the calibration steps measured over.
    var stepsAt: [[Int]] = []
    /// An electrical delay is set on the analyser: readings with it applied are off.
    var edelay = true
    /// Settings › decimal comma.
    var commas = false
    var s11 = Complex(0.2, 0.1)
    var correctedWith: String?

    func bytes(_ cmd: String, count: Int, timeout: Double) throws -> [UInt8] {
        log.append(cmd)
        return (0..<count).map { $0 % 2 == 0 ? 0xF8 : 0x1F }
    }

    private func number(_ x: Double) -> String {
        let text = String(format: "%.9f", x)
        return commas ? text.replacingOccurrences(of: ".", with: ",") : text
    }

    func command(_ cmd: String, timeout: Double) throws -> [String] {
        log.append(cmd)
        let words = cmd.split(separator: " ").map(String.init)
        let args = words.dropFirst().compactMap { Int($0) }
        switch words.first {
        case "info":
            return ["Board: \(board)", "2019-2024 Copyright @DiSlord (based on @edy555 source)", "Licensed under GPL.",
                    "  https://github.com/DiSlord/NanoVNA-D", "Donate support:", "  WebMoney: Z313822869119",
                    old ? "Version: 1.0.30 [101p, 12k IF, 192k ADC]" : "Version: 1.2.46 [p:101, IF:12k, ADC:192k, Lcd:\(lcd)]",
                    "Build Time: Aug 19 2025 - 21:12:40"]
        case "version": return ["1.2.46"]
        case "vbat": return ["4012 mV"]
        case "sweep":
            if args.isEmpty { return ["\(own.start) \(own.stop) \(own.points)"] }
            // Zeros are skipped; a start or a stop switches its screen to start and stop.
            if args[0] != 0 { own.start = args[0]; own.stop = max(own.stop, own.start); centreSpan = false }
            if args.count > 1, args[1] != 0 { own.stop = args[1]; own.start = min(own.start, own.stop); centreSpan = false }
            if args.count > 2, args[2] != 0 { own.points = min(max(args[2], 21), 101) }
            return []
        case "scan":
            guard (2...4).contains(args.count) else { return ["usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]"] }
            guard args[0] > 0, args[1] > 0, args[0] <= args[1] else { return ["frequency range is invalid"] }
            let points = args.count > 2 ? args[2] : own.points
            guard points > 0, points <= 101 else { return ["sweep points exceeds range 101"] }
            let mask = args.count > 3 ? args[3] : 0
            own.points = points
            paused = true
            let corrected = applied && mask & 8 == 0 && made != "none"
            correctedWith = corrected ? made : nil
            var g = corrected ? s11 : FakeH.raw(s11)
            if edelay, mask & 16 == 0 { g = g * Complex.polar(1, 0.3) }
            guard mask & 7 != 0 else { return [] }
            return (0..<points).map { i in
                let f = args[0] + Int((Int64(i) * Int64(args[1] - args[0]) + Int64(points - 1) / 2) / Int64(max(points - 1, 1)))
                return "\(f) \(number(g.re)) \(number(g.im)) \(number(0.01)) \(number(0)) "
            }
        case "pause": paused = true; return []
        case "resume": paused = false; return []
        case "cal":
            if words.count == 1 {
                let order = ["load", "open", "short", "thru", "isoln", "Es", "Er", "Et"]
                return [order.filter { status.contains($0) }.map { $0 + " " }.joined() + (applied ? "cal'ed " : "")]
            }
            switch words[1] {
            case "on": applied = true
            case "off": applied = false
            case "reset": status = []; applied = false; made = "none"
            case "load", "open", "short", "thru", "isoln":
                // A new range or point count empties what was taken.
                if own != calRange { status = []; calRange = own }
                if words[1] != "load" { status.subtract(["Es", "Er"]) }
                status.insert(words[1])
                applied = false
                stepsAt.append([own.start, own.stop, own.points])
            case "done":
                if status.remove("open") != nil { status.insert("Es") }
                if status.remove("short") != nil { status.insert("Er") }
                if status.remove("thru") != nil { status.insert("Et") }
                made = "made here"
                applied = true
            default: return ["usage: cal [load|open|short|thru|isoln|done|on|off|reset]"]
            }
            return []
        case "save":
            guard let n = args.first, (0..<5).contains(n) else { return ["usage: save 0..4"] }
            slots[n] = ((own.start, own.stop, own.points), status, made)
            return []
        case "recall":
            guard let n = args.first, (0..<5).contains(n) else { return ["usage: recall 0..4"] }
            guard let slot = slots[n] else { return ["Err, default load"] }
            own = (slot.own.0, slot.own.1, slot.own.2)
            status = slot.status
            made = slot.made
            applied = true
            return []
        default: return ["\(words.first ?? "")?"]
        }
    }
}

@main enum NanoVNAHTests {
    static func main() throws {
        // Identity: the board line, no serial number command.
        let shell = FakeH()
        let vna = try NanoVNAH(shell: shell)
        equal(vna.identity.model, "NanoVNA-H")
        equal(vna.identity.analyser, .h)
        equal(vna.identity.firmware, "v0.2.3-2-g8ac9166")
        equal(vna.identity.title, "NanoVNA-H · v0.2.3-2-g8ac9166")
        equal(vna.identity.serial, "")
        check(!shell.log.contains("SN"), "no serial number asked for")
        check(!vna.identity.kind.isOpen && !vna.identity.kind.hasPointAveraging, "the stock firmware's abilities")
        equal(try vna.batteryVolts(), 3.469)
        equal(try vna.deviceCalibration(), ["load", "open", "short"], "Es and Er are the open and the short, worked out")
        for board in ["NanoVNA-H 4", "NanoVNA"] {
            let other = FakeH()
            other.board = board
            do {
                _ = try NanoVNAH(shell: other)
                check(false, "\(board) should be refused")
            } catch let error as VNAError {
                if case .wrongModel = error {} else { check(false, "wrong error: \(error)") }
            }
        }
        // And the F V2's driver refuses the H.
        do {
            _ = try NanoVNAF2(shell: FakeH())
            check(false, "the F V2's driver should refuse the H")
        } catch {}

        // A corrected scan: scan, then the frequencies and both arrays read back.
        shell.log = []
        let scan = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 101), raw: false)
        equal(shell.log, ["scan 800000000 900000000 101", "frequencies", "data 0", "data 1"])
        equal(scan.count, 101)
        equal(scan.freqs.first, 800e6)
        equal(scan.freqs.last, 900e6)
        equal(scan.freqs[1], 801e6)
        check(!scan.raw, "corrected")
        check((scan.s11[50] - Complex(0.2, 0.1)).magnitude < 1e-6, "its readings")
        equal(shell.correctedWith, "slot 0", "the firmware's calibration from its slot")
        check(shell.paused, "a scan leaves the analyser paused")

        // Fewer points: the rest of the analyser's arrays aren't read.
        equal(try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 21), raw: false).count, 21)

        // Raw: the correction off before the scan, and only once.
        shell.log = []
        let raw = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: true)
        check(raw.raw, "raw")
        check((raw.s11[0] - FakeH.raw(Complex(0.2, 0.1))).magnitude < 1e-5, "raw readings")
        equal(shell.log.first, "cal off")
        shell.log = []
        _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: true)
        check(!shell.log.contains("cal off"), "already off")
        // Corrected again: on before the scan.
        shell.log = []
        _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: false)
        equal(shell.log.first, "cal on")

        // Restore: the correction on, then its own sweep again; nothing twice.
        _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: true)
        shell.log = []
        try vna.restore()
        equal(shell.log, ["cal on", "resume"])
        check(!shell.paused && shell.applied, "as it was found")
        equal(shell.home.0, 500_000_000, "its own sweep never changed")
        equal(shell.freqs.first, 500_000_000)
        shell.log = []
        try vna.restore()
        equal(shell.log, [], "nothing to put back")

        // Idle between the app's sweeps: its own sweeping again.
        _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 11), raw: false)
        shell.log = []
        try vna.idle()
        equal(shell.log, ["resume"])

        // A scan cut short (a touch, the jog switch): its readings repeat the scan before past the
        // first point, so it is taken again.
        shell.s11 = Complex(0.5, 0)
        _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: false)
        shell.s11 = Complex(-0.5, 0)
        shell.cutShort = 1
        shell.log = []
        let again = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: false)
        equal(shell.log.filter { $0.hasPrefix("scan") }.count, 2, "scanned again")
        check(again.s11.allSatisfy { ($0 - Complex(-0.5, 0)).magnitude < 1e-6 }, "the new readings, not the old")
        // Cut short every time: said so, not taken for readings.
        shell.cutShort = 10
        do {
            _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: false)
            check(false, "scans cut short every time should fail")
        } catch let VNAError.io(why) {
            check(why.contains("jog switch"), why)
        }
        shell.cutShort = 0
        shell.s11 = Complex(0.2, 0.1)
        // Its own sweep set by centre and span: read as start and stop.
        let byCentre = FakeH()
        byCentre.home = (788_000_000, 988_000_000)
        byCentre.centreSpan = true
        check(try byCentre.command("sweep", timeout: 1) == ["888000000 -200000000 101"], "the fake says it as hugen79's does")
        equal(try NanoVNAH(shell: byCentre).recall(slot: 4).range, .init(start: 788_000_000, stop: 988_000_000, points: 101))

        // An analyser without a calibration: a raw scan doesn't switch on what was never on.
        let bare = FakeH()
        bare.applied = false
        bare.cal = FakeH.Cal()
        let plain = try NanoVNAH(shell: bare)
        equal(try plain.deviceCalibration(), [])
        _ = try plain.scan(.init(start: 800_000_000, stop: 900_000_000, points: 11), raw: true)
        _ = try plain.scan(.init(start: 800_000_000, stop: 900_000_000, points: 11), raw: false)
        try plain.restore()
        check(!bare.log.contains("cal on") && !bare.log.contains("cal off"), "its correction left alone: \(bare.log)")
        check(!bare.applied, "still off")

        // Limits: 11 to 101 points, 50 kHz to 1.5 GHz.
        for (s, why) in [(SweepPlan.Segment(start: 800_000_000, stop: 900_000_000, points: 5), "5 points"),
                         (.init(start: 800_000_000, stop: 900_000_000, points: 102), "102 points"),
                         (.init(start: 1_000_000_000, stop: 2_000_000_000, points: 101), "above 1.5 GHz"),
                         (.init(start: 10_000, stop: 1_000_000, points: 101), "below 50 kHz")] {
            shell.log = []
            do {
                _ = try vna.scan(s, raw: false)
                check(false, "\(why) should be refused")
            } catch {}
            equal(shell.log, [], "\(why): nothing sent")
        }

        // An isolation step in the analyser: both of the H's firmwares, the open firmware from image
        // 3; not SYSJOINT's stock firmware.
        check(vna.identity.hasDeviceIsolation, "the H")
        check(!DeviceIdentity(model: "NanoVNA-F_V2", firmware: "0.6.0", build: "", serial: "").hasDeviceIsolation, "stock: none")
        check(DeviceIdentity(model: "NanoVNA-F_V2", firmware: "open-0.5.7-i5", build: "", serial: "").hasDeviceIsolation, "open firmware")
        check(!DeviceIdentity(model: "NanoVNA-F_V2", firmware: "open-0.1.1-i2", build: "", serial: "").hasDeviceIsolation, "image 2: no calibration")

        // The model's limits, and long sweeps stitched from 101-point scans.
        let h = AnalyserModel.h
        equal(h.maxHz, 1.5e9)
        equal(h.maxScanPoints, 101)
        equal(h.slots, 0...4)
        equal(h.slotsText, "The analyser has slots 0 to 4")
        equal(AnalyserModel.f2.slots, 0...6)

        // The screen: 320 × 240, high byte first.
        let shot = try vna.screenshot()
        equal(shot.width, 320)
        equal(shot.height, 240)
        equal(shell.log.last, "capture")
        equal(Array(shot.rgb.prefix(3)), [255, 0, 255])
        equal(shot.rgb.count, 320 * 240 * 3)
        // The F V2's is low byte first: the same bytes read the other way round are another colour.
        equal(Screenshot(width: 1, height: 1, rgb565: [0xF8, 0x1F]).rgb, [24, 255, 197])

        // No point averaging, no firmware over USB, no files.
        for refused in [{ try vna.setPointAveraging(4) }, { try vna.updateFirmware([], progress: { _ in }) },
                        { _ = try vna.listFiles() }, { try vna.restart() }] as [() throws -> Void] {
            do {
                try refused()
                check(false, "should be refused")
            } catch {}
        }

        // Its own calibration needs a slot, and covers its 101 points.
        check(vna.identity.deviceCalibrationProblem(slot: nil) != nil, "no slot: refused")
        equal(vna.identity.deviceCalibrationProblem(slot: 2), nil)
        equal(vna.identity.deviceCalibrationPoints(201), 101)
        equal(vna.identity.deviceCalibrationPoints(51), 101)
        let f2 = DeviceIdentity(model: "NanoVNA-F_V2", firmware: "0.6.0", build: "", serial: "")
        equal(f2.deviceCalibrationProblem(slot: nil), nil)
        equal(f2.deviceCalibrationPoints(51), 51)

        // Making one: reset, each standard after a scan of the range, done, then a slot. The slot
        // keeps the one made here, not the one the slot saved last held.
        try vna.resetCalibration()
        equal(try vna.deviceCalibration(), [])
        let range = SweepPlan.Segment(start: 100_000_000, stop: 200_000_000, points: 101)
        for standard in [CalStandard.open, .short, .load, .through] {
            _ = try vna.scan(range, raw: false)
            check(shell.correctedWith == nil, "standards are measured raw")
            try vna.takeStandard(standard)
        }
        _ = try vna.scan(range, raw: true)
        shell.log = []
        try vna.takeStandard(.isolation)
        equal(shell.log, ["cal isoln"], "its isolation step")
        do {
            try vna.finishCalibration(.init(start: 100_000_000, stop: 200_000_000, points: 51))
            check(false, "51 points should be refused")
        } catch {}
        shell.log = []
        try vna.finishCalibration(range)
        equal(shell.log, ["sweep 100000000 200000000", "cal done"])
        equal(try vna.deviceCalibration(), ["load", "open", "short", "thru", "isoln"])
        check(shell.paused, "not resumed before it is saved")
        shell.log = []
        try vna.idle()
        equal(shell.log, [], "idle leaves an unsaved calibration alone")
        try vna.save(slot: 2)
        equal(shell.log, ["save 2", "resume"])
        equal(shell.slots[2]?.cal.made, "made here", "the slot holds the new calibration")
        equal(shell.slots[2].map { [$0.home.0, $0.home.1] }, [100_000_000, 200_000_000], "and its range")
        _ = try vna.scan(.init(start: 120_000_000, stop: 180_000_000, points: 51), raw: false)
        equal(shell.correctedWith, "made here", "and corrects with it from then on")

        // Saving later: its own sweep first, so the slot gets its calibration for that.
        _ = try vna.scan(.init(start: 150_000_000, stop: 160_000_000, points: 11), raw: false)
        shell.log = []
        try vna.save(slot: 3)
        equal(shell.log, ["resume", "save 3"])
        do {
            try vna.save(slot: 5)
            check(false, "slot 5 should be refused")
        } catch {}

        // Recalling a slot: its range and calibration become the analyser's; an empty one
        // changes nothing.
        shell.log = []
        let back = try vna.recall(slot: 0)
        equal(back.range, .init(start: 500_000_000, stop: 900_000_000, points: 101))
        check(back.changed, "slot 0 holds another calibration")
        equal(shell.cal.made, "slot 0")
        check(!shell.paused, "it sweeps again by itself")
        check(try !vna.recall(slot: 4).changed, "an empty slot changes nothing")
        shell.log = []
        try vna.restore()
        equal(shell.log, [], "nothing to put back after a recall")

        // USB names: the H's ChibiOS port and later firmwares' NanoVNA name; not other ChibiOS-free boards.
        let chibi = USBDevice(name: "STMicroelectronics ChibiOS/RT Virtual COM Port", vendor: "STMicroelectronics", vendorID: 0x0483, productID: 0x5740)
        equal(chibi.analyserModel, .h)
        equal(USBDevice(name: "SYSJOINT NanoVnaPro Virtual ComPort", vendor: "SYSJOINT", vendorID: 0x0483, productID: 0x5740).analyserModel, .f2)
        equal(USBDevice(name: "NanoVNA-H", vendor: nil, vendorID: 0x0483, productID: 0x5740).analyserModel, .h)
        equal(USBDevice(name: "STMicroelectronics STM32 Virtual ComPort", vendor: "STMicroelectronics", vendorID: 0x0483, productID: 0x5740).analyserModel, nil)
        equal(USBDevice(name: "ChibiOS/RT Virtual COM Port", vendor: nil, vendorID: 0x1209, productID: 0x0001).analyserModel, nil)

        // Touchstone files say which analyser.
        let one = Sweep(freqs: [1e6], s11: [Complex(0.1)], s21: [.zero])
        check(Touchstone.text(one, ports: 1, analyser: .h).hasPrefix("! VMAT VNA, NanoVNA-H\n"), "the H's header")
        check(Touchstone.text(one, ports: 1, analyser: .f2).hasPrefix("! VMAT VNA, NanoVNA-F V2\n"), "the F V2's header")

        // A calibration set remembers its analyser; an F V2's is written as before (no field).
        var set = CalibrationSet(name: "h", created: "now", freqs: [1e6, 2e6], open: [.one, .one], short: [Complex(-1), Complex(-1)],
                                 load: [.zero, .zero])
        equal(set.analyser, .f2, "sets name an F V2 unless told otherwise")
        check(!(String(data: try set.json(), encoding: .utf8) ?? "").contains("analyser"), "an F V2's set is written as before")
        set.analyser = .h
        equal(try CalibrationSet(json: try set.json()).analyser, .h)
        let strange = (String(data: try set.json(), encoding: .utf8) ?? "").replacingOccurrences(of: "NanoVNA-H", with: "Other")
        do {
            _ = try CalibrationSet(json: Data(strange.utf8))
            check(false, "an unknown analyser should be refused")
        } catch {}
        SweepPlan.analyser = .h
        equal(CalibrationRun().analyser, .h, "a run is the connected analyser's")
        SweepPlan.analyser = .f2

        // A set measured on the H names its firmware: hugen79's and DiSlord's raw readings differ.
        equal(vna.identity.rawFamily, "hugen79")
        equal(try NanoVNAH(shell: FakeD()).identity.rawFamily, "DiSlord")
        equal(DeviceIdentity(model: "NanoVNA-F_V2", firmware: "0.6.0", build: "", serial: "").rawFamily, nil, "the F V2: none")
        let onDiSlord = try NanoVNAH(shell: FakeD()).identity
        var legacy = set  // an H set from before the firmware was kept: hugen79's
        legacy.firmware = nil
        check(legacy.problem(on: onDiSlord)?.contains("hugen79's firmware") == true, "refused on DiSlord's")
        equal(legacy.problem(on: vna.identity), nil, "taken on hugen79's")
        var made = set
        made.firmware = "DiSlord"
        equal(made.problem(on: onDiSlord), nil)
        check(made.problem(on: vna.identity) != nil, "a DiSlord set on hugen79's")
        equal(try CalibrationSet(json: try made.json()).firmware, "DiSlord")
        check(made.problem(on: DeviceIdentity(model: "NanoVNA-F_V2", firmware: "0.6.0", build: "", serial: ""))?.contains("made on a NanoVNA-H") == true,
              "an H set on the F V2")
        var f2set = set
        f2set.analyser = .f2
        f2set.firmware = nil
        check(!(String(data: try f2set.json(), encoding: .utf8) ?? "").contains("firmware"), "an F V2's set is written as before")

        // DiSlord's firmware: "Board: NanoVNA" and the version line say which shell answers.
        let d = FakeD()
        let dv = try NanoVNAH(shell: d)
        equal(dv.firmware, .dislord)
        equal(vna.firmware, .hugen79)
        equal(dv.identity.model, "NanoVNA-H")
        equal(dv.identity.firmware, "1.2.46")
        equal(dv.identity.build, "Aug 19 2025 - 21:12:40")
        equal(try dv.batteryVolts(), 4.012)
        equal(try dv.deviceCalibration(), ["load", "open", "short"])
        // A DiSlord firmware from before the raw scan's mask bit: refused, not driven as hugen79's.
        let older = FakeD()
        older.old = true
        do {
            _ = try NanoVNAH(shell: older)
            check(false, "an old DiSlord firmware should be refused")
        } catch let error as VNAError {
            if case .refused(let why) = error { check(why.contains("1.0.38"), why) } else { check(false, "wrong error: \(error)") }
        }
        // Its H4 build: another board and screen.
        for (board, lcd) in [("NanoVNA-H 4", "480x320"), ("NanoVNA", "480x320")] {
            let h4 = FakeD()
            (h4.board, h4.lcd) = (board, lcd)
            do {
                _ = try NanoVNAH(shell: h4)
                check(false, "\(board) \(lcd) should be refused")
            } catch let error as VNAError {
                if case .wrongModel = error {} else { check(false, "wrong error: \(error)") }
            }
        }

        // A scan is one command, with its readings; never its electrical delay or S21 offset.
        d.log = []
        let ds = try dv.scan(.init(start: 800_000_000, stop: 900_000_000, points: 101), raw: false)
        equal(d.log, ["scan 800000000 900000000 101 55"])
        equal(ds.count, 101)
        equal(ds.freqs[1], 801e6)
        check((ds.s11[3] - Complex(0.2, 0.1)).magnitude < 1e-6, "corrected, without its delay: \(ds.s11[3])")
        equal(d.correctedWith, "slot 0")
        check(d.paused, "a scan leaves it paused")
        // Raw: the mask leaves its correction out; nothing switched off.
        d.log = []
        let draw = try dv.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: true)
        equal(d.log, ["scan 800000000 900000000 51 63"])
        check(draw.raw && (draw.s11[0] - FakeH.raw(Complex(0.2, 0.1))).magnitude < 1e-6, "raw readings")
        check(d.applied, "its correction stays on")
        // Its numbers with a decimal comma.
        d.commas = true
        check((try dv.scan(.init(start: 800_000_000, stop: 900_000_000, points: 11), raw: false).s11[0] - Complex(0.2, 0.1)).magnitude < 1e-6,
              "a decimal comma read")
        d.commas = false
        // The scans left their point count (11) as its own: restore puts its own back first.
        equal(d.own.points, 11)
        d.log = []
        try dv.restore()
        equal(d.log, ["sweep 0 0 101", "resume"])
        check(!d.paused && d.own == (500_000_000, 900_000_000, 101), "as it was found")
        check(d.centreSpan, "its screen still shows centre and span")
        d.log = []
        try dv.restore()
        equal(d.log, [], "nothing to put back")

        // Its own calibration: each standard measured over the range just scanned, kept whatever
        // the range afterwards, then a slot.
        try dv.resetCalibration()
        equal(try dv.deviceCalibration(), [])
        let fresh = try NanoVNAH(shell: FakeD())
        do {
            try fresh.takeStandard(.open)
            check(false, "a standard before any scan should be refused")
        } catch {}
        // Given up after a step: its own range back, not only its point count.
        _ = try dv.scan(range, raw: false)
        try dv.takeStandard(.open)
        d.log = []
        try dv.restore()
        equal(d.log, ["sweep 500000000 900000000 101", "resume"])
        d.stepsAt = []
        for standard in [CalStandard.open, .short, .load, .through] {
            _ = try dv.scan(range, raw: false)
            try dv.takeStandard(standard)
        }
        check(d.stepsAt.allSatisfy { $0 == [100_000_000, 200_000_000, 101] }, "every standard over the range: \(d.stepsAt)")
        d.log = []
        try dv.finishCalibration(range)
        equal(d.log, ["sweep 100000000 200000000 101", "cal done"])
        equal(try dv.deviceCalibration(), ["load", "open", "short", "thru"])
        d.log = []
        try dv.idle()
        equal(d.log, ["sweep 0 0 101", "resume"], "its own sweeping again on the calibration's range")
        check(d.own == (100_000_000, 200_000_000, 101), "the calibration's range is its own")
        try dv.save(slot: 2)
        equal(d.log.last, "save 2")
        equal(d.slots[2]?.made, "made here")
        equal(d.slots[2].map { [$0.own.0, $0.own.1, $0.own.2] }, [100_000_000, 200_000_000, 101])
        _ = try dv.scan(.init(start: 120_000_000, stop: 180_000_000, points: 51), raw: false)
        equal(d.correctedWith, "made here")

        // Slots: an empty one answers "Err, default load" and changes nothing.
        let dback = try dv.recall(slot: 0)
        equal(dback.range, .init(start: 500_000_000, stop: 900_000_000, points: 101))
        check(dback.changed, "slot 0 holds another calibration")
        check(try !dv.recall(slot: 4).changed, "an empty slot changes nothing")
        equal(try dv.screenshot().rgb.prefix(3).map { $0 }, [255, 0, 255])

        finish("NanoVNAHTests")
    }
}
