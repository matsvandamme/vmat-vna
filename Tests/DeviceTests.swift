// sources: Sources/Release.swift Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/Calibration.swift Sources/CalibrationRun.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift

import Foundation

/// A stand-in for the analyser's shell that behaves the way firmware 0.6.0 was measured to
/// (docs/device-protocol.md, and Tests/fake_device.py for the Python driver): the 11 to 301
/// point limit, exact zeros above the device's own calibrated range, `cal off` giving raw
/// readings, and any change of range switching the correction back on.
final class FakeShell: Shell {
    var model = "NanoVNA-F_V2"
    var sweep = (700_000_000, 1_000_000_000, 101)
    var correction = true
    var log: [String] = []
    var s11 = Complex.one
    var calStop = 1_000_000_000
    /// The analyser's own calibration: what has been taken, and the arrays the steps copied.
    var taken = ["load", "open", "short"]
    var arrays: [String: [Complex]] = [:]
    var lastScan: [Complex] = []
    var slots: [Int: (taken: [String], sweep: (Int, Int, Int))] = [0: (["load", "open", "short"], (100_000_000, 200_000_000, 101))]
    /// The open firmware's image 3: no storage, and a calibration it can't solve is refused.
    var openFirmware = false
    var version = "0.6.0"
    var pointAveraging = 1

    /// What an uncorrected reading of g looks like.
    static func raw(_ g: Complex) -> Complex { Complex(0.05, 0.01) + Complex.polar(0.9, -0.4) * g / (Complex.one - Complex(0.1) * g) }

    private func setSweep(_ start: Int, _ stop: Int, _ points: Int) {
        if (start, stop, points) != sweep {
            sweep = (start, stop, points)
            correction = true
        }
    }

    func bytes(_ cmd: String, count: Int, timeout: Double) throws -> [UInt8] {
        log.append(cmd)
        // A screen of one colour: red 31, green 0, blue 31 in every pixel.
        return (0..<count).map { $0 % 2 == 0 ? 0x1F : 0xF8 }
    }

    func command(_ cmd: String, timeout: Double) throws -> [String] {
        log.append(cmd)
        let words = cmd.split(separator: " ").map(String.init)
        let args = words.dropFirst().compactMap { Int($0) }
        switch words.first {
        case "info": return ["Model:        \(model)", "Frequency:    50k ~ 3GHz", "Build time:   Jun 18 2025 - 13:48:38 CST"]
        case "version": return [version]
        case "avg":
            guard openFirmware || version.hasPrefix("open-") else { return ["avg?"] }
            if let n = args.first {
                guard (1...16).contains(n) else { return ["usage: avg [1-16]"] }
                pointAveraging = n
                return []
            }
            return ["\(pointAveraging)"]
        case "SN": return ["573638384510488E"]
        case "vbat": return ["3730 mV"]
        case "cal":
            if words.count == 1 { return taken.isEmpty ? [] : [taken.joined(separator: " ") + " cal'ed"] }
            switch words[1] {
            case "on", "off": correction = words[1] == "on"
            case "reset": taken = []; arrays = [:]; correction = false
            case "open", "short", "load", "thru":
                // Nothing is measured: the last scan is copied.
                arrays[words[1]] = lastScan
                if !taken.contains(words[1]) { taken = (taken + [words[1]]).sorted() }
            case "done":
                if openFirmware && Set(taken).isSuperset(of: ["open", "short", "load"]) == false {
                    return ["cal done: needs open, short and load"]
                }
                calStop = sweep.1; correction = true
            default: return ["usage: cal [load|open|short|thru|done|reset|on|off]"]
            }
            return []
        case "save", "recall":
            if openFirmware { return ["\(words[0]): this firmware keeps its calibration in RAM until power-off"] }
            // A word that isn't a number reads as 0, as on the real firmware.
            let slot = words.count > 1 ? (Int(words[1]) ?? 0) : -1
            guard (0...6).contains(slot) else { return ["usage: \(words[0]) {id}"] }
            if words[0] == "save" {
                slots[slot] = (taken, sweep)
            } else if let held = slots[slot] {
                (taken, sweep) = held
            }
            return []
        case "data":
            return (arrays["open"] ?? []).map { String(format: "%.6f %.6f", $0.re, $0.im) }
        case "sweep":
            if args.isEmpty { return ["\(sweep.0) \(sweep.1) \(sweep.2)"] }
            setSweep(args[0], args[1], args[2])
            return []
        case "scan":
            guard (11...301).contains(args[2]) else { return ["sweep points exceeds range 11 -201"] }
            setSweep(args[0], args[1], args[2])
            let freqs = SweepPlan.frequencies(start: Double(args[0]), stop: Double(args[1]), points: args[2])
            let readings = freqs.map { f in !correction ? Self.raw(s11) : (f > calStop ? .zero : s11) }
            lastScan = readings
            return zip(freqs, readings).map { f, g in String(format: "%d %.6f %.6f %.6f %.6f", f, g.re, g.im, 0.0, 0.0) }
        default: return ["\(words.first ?? "")?"]
        }
    }
}

@main enum DeviceTests {
    static func main() throws {
        // Identity, and refusing anything that isn't this model.
        let shell = FakeShell()
        let vna = try NanoVNAF2(shell: shell)
        equal(vna.identity.model, "NanoVNA-F_V2")
        equal(vna.identity.firmware, "0.6.0")
        equal(vna.identity.serial, "573638384510488E")
        equal(vna.identity.build, "Jun 18 2025 - 13:48:38 CST")
        equal(vna.identity.title, "NanoVNA-F V2 · 0.6.0")
        equal(try vna.batteryVolts(), 3.73)
        equal(try vna.deviceCalibration(), ["load", "open", "short"])
        let other = FakeShell()
        other.model = "NanoVNA-H"
        do {
            _ = try NanoVNAF2(shell: other)
            check(false, "another model should be refused")
        } catch let error as VNAError {
            if case .wrongModel = error {} else { check(false, "wrong error: \(error)") }
        }

        // A scan with the analyser's own correction.
        shell.s11 = Complex(0.2, 0.1)
        let scan = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: false)
        equal(scan.count, 51)
        equal(scan.freqs.first, 800e6)
        equal(scan.freqs.last, 900e6)
        check(!scan.raw && !scan.allZero, "a corrected scan")
        check((scan.s11[25] - Complex(0.2, 0.1)).magnitude < 1e-6, "its readings")

        // Above the analyser's calibrated range everything is zero.
        check(try vna.scan(.init(start: 2_000_000_000, stop: 3_000_000_000, points: 21), raw: false).allZero, "zeros outside the device calibration")

        // Raw: the range first, then the correction off, then the scan.
        shell.log = []
        let raw = try vna.scan(.init(start: 2_000_000_000, stop: 3_000_000_000, points: 21), raw: true)
        check(raw.raw && !raw.allZero, "a raw scan has readings where the corrected one has none")
        check((raw.s11[0] - FakeShell.raw(Complex(0.2, 0.1))).magnitude < 1e-5, "raw readings")
        equal(shell.log, ["sweep 2000000000 3000000000 21", "cal off", "scan 2000000000 3000000000 21 7"])

        // A corrected scan after a raw one on the same range: the device would leave its correction off.
        let after = try vna.scan(.init(start: 2_000_000_000, stop: 3_000_000_000, points: 21), raw: false)
        check(after.allZero, "the correction is back on")
        check(shell.correction, "the correction is back on in the device")

        // Restore puts the analyser back, and does nothing twice.
        _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: 51), raw: true)
        check(!shell.correction, "off after a raw scan")
        shell.log = []
        try vna.restore()
        equal(shell.log, ["sweep 700000000 1000000000 101", "cal on"])
        check(shell.correction && shell.sweep == (700_000_000, 1_000_000_000, 101), "as it was found")
        shell.log = []
        try vna.restore()
        equal(shell.log, [], "nothing to put back")

        // An untouched analyser is left alone.
        let quiet = FakeShell()
        let untouched = try NanoVNAF2(shell: quiet)
        _ = try untouched.batteryVolts()
        quiet.log = []
        try untouched.restore()
        equal(quiet.log, [])

        // Point limits.
        for points in [5, 302] {
            do {
                _ = try vna.scan(.init(start: 800_000_000, stop: 900_000_000, points: points), raw: false)
                check(false, "\(points) points should be refused")
            } catch {}
        }

        // Splitting a long sweep.
        equal(SweepPlan.segments(start: 1e6, stop: 2e6, points: 101), [.init(start: 1_000_000, stop: 2_000_000, points: 101)])
        let plan = SweepPlan.segments(start: 100e6, stop: 200e6, points: 401)
        equal(plan.reduce(0) { $0 + $1.points }, 401)
        equal(plan.first?.start, 100_000_000)
        equal(plan.last?.stop, 200_000_000)
        for (a, b) in zip(plan, plan.dropFirst()) { equal(b.start - a.stop, 250_000, "the next segment starts one step on:") }
        check(plan.allSatisfy { (SweepPlan.minPoints...SweepPlan.segmentPoints).contains($0.points) }, "segment sizes")
        equal(SweepPlan.segments(start: 700e6, stop: 1000e6, points: 1001).count, 5)
        check(SweepPlan.problem(start: 800e6, stop: 900e6, points: 101) == nil, "a fine sweep")
        check(SweepPlan.problem(start: 10e3, stop: 900e6, points: 101) != nil, "below the band")
        check(SweepPlan.problem(start: 900e6, stop: 800e6, points: 101) != nil, "backwards")
        check(SweepPlan.problem(start: 800e6, stop: 900e6, points: 5) != nil, "too few points")

        // Stitching through the driver: no gaps, no repeats.
        var freqs: [Double] = []
        for s in SweepPlan.segments(start: 700e6, stop: 1000e6, points: 1001) { freqs += try vna.scan(s, raw: false).freqs }
        equal(freqs.count, 1001)
        equal(Set(zip(freqs, freqs.dropFirst()).map { $1 - $0 }), [300_000])

        // Sweeps: nearest point, best match.
        let sweep = Sweep(freqs: [1e6, 2e6, 3e6, 4e6], s11: [Complex(0.5), Complex(0.1), Complex(0.2), Complex(0.9)],
                          s21: [.zero, .zero, .zero, .zero])
        equal(sweep.index(nearest: 2.4e6), 1)
        equal(sweep.index(nearest: 2.6e6), 2)
        equal(sweep.index(nearest: 0), 0)
        equal(sweep.index(nearest: 9e9), 3)
        equal(sweep.bestMatch, 1)
        equal(Sweep(freqs: [], s11: [], s21: []).index(nearest: 1e6), nil)

        // Touchstone: round trips, and other people's formats.
        let two = Sweep(freqs: [1e6, 2e6], s11: [Complex(0.1, 0.2), Complex(0, -0.3)], s21: [Complex(0.5), Complex(0, 0.25)])
        for ports in [1, 2] {
            let back = Touchstone.read(Touchstone.text(two, ports: ports))
            equal(back?.freqs, two.freqs)
            equal(back?.s11, two.s11)
            equal(back?.s21, ports == 2 ? two.s21 : [.zero, .zero])
            equal(back?.hasS21, ports == 2)
        }
        let ma = Touchstone.read("! comment\n# MHz S MA R 50\n868 0.5 90\n")
        equal(ma?.freqs, [868e6])
        check(((ma?.s11[0] ?? .zero) - Complex(0, 0.5)).magnitude < 1e-12, "magnitude and angle")
        let db = Touchstone.read("# GHz S DB R 50\n1 -20 180\n")
        check(((db?.s11[0] ?? .zero) + Complex(0.1)).magnitude < 1e-12, "decibels and angle")
        check(Touchstone.read("! nothing here\n") == nil, "no data")

        // The simulated analyser: a matched antenna at 868 MHz, a filter that passes 433 MHz.
        let sim = SimulatedVNA()
        sim.pointTime = 0
        sim.noise = 0
        let antenna = try sim.scan(.init(start: 768_000_000, stop: 968_000_000, points: 201), raw: false)
        let best = antenna.bestMatch ?? 0
        check(abs(antenna.freqs[best] - 868e6) <= 1e6, "the antenna resonates at 868 MHz, found \(antenna.freqs[best])")
        check(RF.swr(antenna.s11[best]) < 1.2, "and is matched there")
        check(RF.swr(antenna.s11[0]) > 3, "and not 100 MHz away")
        sim.dut = .filter
        let filter = try sim.scan(.init(start: 383_000_000, stop: 483_000_000, points: 101), raw: false)
        let top = filter.s21.indices.max { filter.s21[$0].magnitude < filter.s21[$1].magnitude } ?? 0
        check(abs(filter.freqs[top] - 433.9e6) <= 1e6, "the filter passes 433.9 MHz")
        check(abs(RF.db(filter.s21[top]) + 1.2) < 0.05, "with 1.2 dB loss")
        check(RF.db(filter.s21[0]) < -40, "and rejects 383 MHz")
        check(RF.returnLoss(filter.s11[top]) > 25, "it is matched in its passband: the loss is dissipated, not reflected")
        check(RF.returnLoss(filter.s11[0]) < 1, "and reflects what it rejects")
        for dut in DemoDUT.allCases {
            sim.dut = dut
            let s = try sim.scan(.init(start: 50_000, stop: 3_000_000_000, points: 201), raw: false)
            check(s.s11.allSatisfy { $0.magnitude <= 1.0001 && $0.re.isFinite && $0.im.isFinite }, "\(dut.rawValue): a passive reflection")
        }

        // The analyser's own calibration: reset, a scan with each standard then its step, done.
        let own = FakeShell()
        let analyser = try NanoVNAF2(shell: own)
        let range = SweepPlan.Segment(start: 400_000_000, stop: 500_000_000, points: 51)
        try analyser.resetCalibration()
        equal(try analyser.deviceCalibration(), [], "nothing taken after a reset:")
        own.s11 = Complex.one
        _ = try analyser.scan(range, raw: true)
        own.log = []
        try analyser.takeStandard(.open)
        equal(own.log, ["cal open"], "a step measures nothing itself:")
        equal(own.arrays["open"]?.count, 51, "it copies the last scan:")
        for (standard, g) in [(CalStandard.short, Complex(-1)), (.load, .zero), (.through, .zero)] {
            own.s11 = g
            _ = try analyser.scan(range, raw: true)
            try analyser.takeStandard(standard)
        }
        equal(try analyser.deviceCalibration(), ["load", "open", "short", "thru"])
        do {
            try analyser.takeStandard(.isolation)
            check(false, "the analyser has no isolation step")
        } catch {}
        own.log = []
        try analyser.finishCalibration(range)
        equal(Array(own.log.prefix(3)), ["sweep 400000000 500000000 51", "cal done", "cal on"])
        check(own.correction, "its correction is on")
        own.log = []
        try analyser.restore()
        check(!own.log.contains { $0.hasPrefix("sweep 700000000") }, "it is left on the calibrated range, not the one found: \(own.log)")
        equal(own.sweep.0, 400_000_000)

        // Slots: saving, recalling, an empty one, and numbers out of range.
        try analyser.save(slot: 6)
        equal(own.log.last, "save 6")
        let fromZero = try analyser.recall(slot: 0)
        check(fromZero.changed && fromZero.range == .init(start: 100_000_000, stop: 200_000_000, points: 101), "slot 0: \(fromZero)")
        let fromSix = try analyser.recall(slot: 6)
        check(fromSix.changed && fromSix.range.start == 400_000_000, "slot 6 holds what was saved: \(fromSix)")
        // The app scanned elsewhere, raw, with a set of its own: an empty slot still reports
        // the analyser's own range, with its correction back on, and nothing changed.
        _ = try analyser.scan(.init(start: 2_000_000_000, stop: 2_100_000_000, points: 21), raw: true)
        let empty = try analyser.recall(slot: 3)
        check(!empty.changed && empty.range.start == 400_000_000, "an empty slot changes nothing: \(empty)")
        check(own.correction && own.sweep.0 == 400_000_000, "the analyser is back on its own range, corrected")
        // Saving does the same first, so the slot keeps the analyser's own sweep.
        _ = try analyser.scan(.init(start: 2_000_000_000, stop: 2_100_000_000, points: 21), raw: true)
        try analyser.save(slot: 5)
        check(own.slots[5].map { $0.sweep.0 == 400_000_000 } ?? false, "slot 5 holds the analyser's own range")
        for bad in [-1, 7] {
            do {
                _ = try analyser.recall(slot: bad)
                check(false, "slot \(bad) is refused before it reaches the analyser")
            } catch {}
            do {
                try analyser.save(slot: bad)
                check(false, "saving to slot \(bad) is refused")
            } catch {}
        }
        check(!own.log.contains("recall -1") && !own.log.contains("save 7"), "nothing out of range was sent")

        // The simulated analyser keeps track the same way.
        try sim.resetCalibration()
        equal(try sim.deviceCalibration(), [])
        try sim.takeStandard(.open)
        try sim.takeStandard(.short)
        try sim.takeStandard(.load)
        try sim.finishCalibration(range)
        try sim.save(slot: 2)
        _ = try sim.recall(slot: 0)
        equal(try sim.deviceCalibration(), ["load", "open", "short", "thru"])
        let back = try sim.recall(slot: 2)
        check(back.changed && back.range == range, "the simulated slot 2")
        equal(try sim.deviceCalibration(), ["load", "open", "short"])
        check(!(try sim.recall(slot: 5)).changed, "an empty simulated slot")

        // What each firmware can do, read from its version.
        let stock = FirmwareKind(version: "0.6.0")
        check(stock.openImage == nil && stock.hasOwnCalibration && stock.hasSlots && !stock.hasPointAveraging, "the stock firmware")
        for (version, image, cal, slots, avg) in [("open-0.1.1-i2", 2, false, false, false), ("open-0.2.0-i3", 3, true, false, true),
                                                  ("open-0.4.0-i4", 4, true, true, true)] {
            let k = FirmwareKind(version: version)
            check(k.openImage == image && k.hasOwnCalibration == cal && k.hasSlots == slots && k.hasPointAveraging == avg, version)
        }
        check(FirmwareKind(version: "open-garbled").openImage == nil, "a version it can't read counts as stock")
        check(FirmwareKind(version: "open-0.1.1-i2").deviceCalibrationProblem(slot: nil) != nil, "image 2: no calibration of its own")
        check(FirmwareKind(version: "open-0.2.0-i3").deviceCalibrationProblem(slot: 1) != nil, "image 3: no slots")
        check(FirmwareKind(version: "open-0.2.0-i3").deviceCalibrationProblem(slot: nil) == nil, "image 3: a calibration without a slot")
        check(stock.deviceCalibrationProblem(slot: 1) == nil, "stock: a slot")
        // Stopping a scan part-way: the open firmware from 0.4.1 only.
        check(!stock.canStopScan, "the stock firmware finishes every scan")
        for (version, can) in [("open-0.4.0-i4", false), ("open-0.4.1-i4", true), ("open-0.4.1-i2", true), ("open-0.5.0-i3", true),
                               ("open-0.10.0-i4", true), ("open-1.0-i5", true), ("open-0.3.9-i4", false)] {
            check(FirmwareKind(version: version).canStopScan == can, "\(version) stops a scan: \(can)")
        }
        equal(FirmwareKind(version: "open-0.4.1-i4").openVersion, [0, 4, 1])
        // The latest release, as GitHub's API gives it: the app's version from the tag, the firmware's
        // from its file's name, the checksums; and which version is newer.
        let reply: [String: Any] = [
            "tag_name": "v0.2.0", "name": "VMAT VNA 0.2.0", "html_url": "https://github.com/matsvandamme/vmat-vna/releases/tag/v0.2.0",
            "assets": [
                ["name": "VMAT-VNA-0.2.0.zip", "browser_download_url": "https://example.invalid/app.zip"],
                ["name": "open-firmware-0.5.10-update.bin", "browser_download_url": "https://example.invalid/fw.bin"],
                ["name": "SHA256SUMS", "browser_download_url": "https://example.invalid/SHA256SUMS"],
            ],
        ]
        let release = Release(json: reply)
        equal(release?.appVersion, "0.2.0")
        equal(release?.firmwareVersion, "0.5.10")
        equal(release?.firmwareName, "open-firmware-0.5.10-update.bin")
        check(release?.checksums != nil, "the checksums found")
        check(Release(json: ["name": "no tag"]) == nil, "a reply without a tag")
        check(Release.newer("0.5.10", than: "0.5.9"), "0.5.10 is newer than 0.5.9, by number, not by text")
        check(!Release.newer("0.5.6", than: "0.5.6") && !Release.newer("0.5", than: "0.5.0"), "the same version")
        check(Release.newer("1.0", than: "0.9.9") && !Release.newer("0.1.0", than: "0.2.0"), "major and minor")
        // A firmware over USB: the open firmware from 0.5.1, image 5.
        for (version, can) in [("0.6.0", false), ("open-0.5.0-i5", false), ("open-0.5.1-i5", true), ("open-0.5.1-i4", false),
                               ("open-0.6.0-i5", true), ("open-0.5.10-i6", true)] {
            check(FirmwareKind(version: version).canUpdateOverUSB == can, "\(version) updates over USB: \(can)")
        }
        for (version, has) in [("0.6.0", false), ("open-0.5.2-i5", false), ("open-0.5.3-i5", true), ("open-0.6.0-i5", true)] {
            check(FirmwareKind(version: version).hasFiles == has, "\(version) keeps files: \(has)")
        }
        // The file: what the analyser would refuse is refused here first; the version inside it.
        equal(CRC32.of(Array("123456789".utf8)), 0xCBF4_3926)
        var image = [UInt8](repeating: 0, count: 4096)
        image.replaceSubrange(0..<8, with: [0xF8, 0xFF, 0x00, 0x20, 0x4D, 0xC0, 0x01, 0x08])  // SP 0x2000FFF8, start 0x0801C04D
        check(FirmwareFile.problem(image)?.contains("start isn't inside") == true, "a start past the file's end")
        image += [UInt8](repeating: 0, count: 0x10000)
        check(FirmwareFile.problem(image) == nil, "a firmware: \(FirmwareFile.problem(image) ?? "")")
        check(FirmwareFile.problem(Array(image.prefix(512))) != nil, "too small")
        check(FirmwareFile.problem([UInt8](repeating: 0, count: 300_000)) != nil, "too big")
        var noStack = image
        noStack[3] = 0x08
        check(FirmwareFile.problem(noStack)?.contains("stack") == true, "the stack outside RAM")
        check(FirmwareFile.version(in: image) == nil, "no version in it")
        image.replaceSubrange(9000..<9014, with: Array("open-0.5.1-i5\0".utf8))
        equal(FirmwareFile.version(in: image), "open-0.5.1-i5")
        // Where the firmware can't, the device says so and sends nothing.
        let stockShell = FakeShell()
        let stockVNA = try NanoVNAF2(shell: stockShell)
        do {
            try stockVNA.updateFirmware(image) { _ in }
            check(false, "the stock firmware takes no update over USB")
        } catch VNAError.refused(let why) {
            check(why.contains("drive"), "it says to use the drive: \(why)")
        }
        check(!stockShell.log.contains { $0.hasPrefix("update") }, "nothing sent")

        // The simulator plays the firmware it is told: as the open firmware 0.4.1 a stop asked for
        // during a scan ends it, one asked for before it began doesn't.
        setenv("VMATVNA_DEMO_FIRMWARE", "open-0.4.1-i4", 1)
        let openSim = SimulatedVNA()
        unsetenv("VMATVNA_DEMO_FIRMWARE")
        openSim.pointTime = 0.002
        openSim.stopScan()
        equal(try openSim.scan(SweepPlan.Segment(start: 100_000_000, stop: 200_000_000, points: 21), raw: false).count, 21)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { openSim.stopScan() }
        var stopped = false
        let began = Date()
        do { _ = try openSim.scan(SweepPlan.Segment(start: 100_000_000, stop: 200_000_000, points: 301), raw: false) } catch VNAError.stopped { stopped = true } catch {}
        check(stopped && Date().timeIntervalSince(began) < 0.4, "the simulated open firmware stops a scan part-way")
        let stockSim = SimulatedVNA()
        stockSim.pointTime = 0.0005
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { stockSim.stopScan() }
        equal(try stockSim.scan(SweepPlan.Segment(start: 100_000_000, stop: 200_000_000, points: 101), raw: false).count, 101)

        // Averaging on the analyser: refused on the stock firmware, sent on the open one.
        do {
            try vna.setPointAveraging(4)
            check(false, "the stock firmware has no averaging of its own")
        } catch VNAError.refused {}
        check(!shell.log.contains("avg 4"), "nothing was sent to the stock firmware")
        let fourShell = FakeShell()
        fourShell.version = "open-0.4.0-i4"
        let four = try NanoVNAF2(shell: fourShell)
        try four.setPointAveraging(8)
        equal(fourShell.pointAveraging, 8)
        do {
            try four.setPointAveraging(32)
            check(false, "32 is refused before it is sent")
        } catch VNAError.refused {}

        // The open firmware refuses what it can't do in a line that starts with the command: the
        // app reports it instead of carrying on as if it had worked.
        let openShell = FakeShell()
        openShell.openFirmware = true
        let open = try NanoVNAF2(shell: openShell)
        for (what, attempt) in [("save", { try open.save(slot: 1) }), ("recall", { _ = try open.recall(slot: 1) })] as [(String, () throws -> Void)] {
            do {
                try attempt()
                check(false, "\(what) should be refused")
            } catch let VNAError.refused(why) {
                check(why.hasPrefix(what + ":"), "the firmware's own words: \(why)")
            }
        }
        try open.resetCalibration()
        try open.takeStandard(.open)
        do {
            try open.finishCalibration(range)
            check(false, "cal done without short and load should be refused")
        } catch let VNAError.refused(why) {
            check(why.hasPrefix("cal done:"), "cal done's own words: \(why)")
        }

        // The screen: read by length, 800 × 480 pixels of 16 bits, unpacked to red, green, blue.
        let shot = try vna.screenshot()
        equal(shell.log.last, "capture")
        equal(shot.rgb565.count, 800 * 480 * 2)
        equal(shot.rgb.count, 800 * 480 * 3)
        equal(Array(shot.rgb.prefix(3)), [255, 0, 255], "0xF81F is full red and full blue:")
        let made = try sim.screenshot()
        equal(made.rgb565.count, 800 * 480 * 2, "the simulated screen is the same size:")

        finish("DeviceTests")
    }
}
