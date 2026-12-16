// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/Calibration.swift Sources/CalibrationRun.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift

import Foundation

/// The simulated analyser with a standard on its ports, measured raw, as the wizard does.
func measure(_ sim: SimulatedVNA, _ standard: CalStandard, _ run: CalibrationRun, sweeps: Int = 2) throws -> CalMeasurement {
    sim.standard = standard
    defer { sim.standard = nil }
    var taken: [Sweep] = []
    for _ in 0..<sweeps {
        var whole = Sweep(freqs: [], s11: [], s21: [], raw: true)
        for segment in SweepPlan.segments(start: run.start, stop: run.stop, points: run.points) {
            let part = try sim.scan(segment, raw: true)
            whole.freqs += part.freqs
            whole.s11 += part.s11
            whole.s21 += part.s21
        }
        taken.append(whole)
    }
    return CalMeasurement.average(taken, of: standard)!
}

@main enum CalibrationRunTests {
    static func main() throws {
        let sim = SimulatedVNA()
        sim.pointTime = 0
        sim.noise = 0

        // The steps, in order, with and without a through.
        var run = CalibrationRun()
        run.name = "bench"
        run.start = 400e6
        run.stop = 1000e6
        run.points = 301
        equal(run.steps, [.open, .short, .load])
        equal(run.next, .open)
        check(!run.complete, "nothing measured yet")
        run.withThrough = true
        equal(run.steps, [.open, .short, .load, .isolation, .through])

        // Measuring through the simulated analyser: each standard is the next one, none is doubted.
        for standard in run.steps {
            equal(run.next, standard)
            run.record(try measure(sim, standard, run), for: standard)
            equal(run.doubt(about: standard), nil, "\(standard.rawValue):")
        }
        check(run.complete && run.next == nil, "all five measured")
        equal(run.measurements[.open]?.sweep.count, 301)
        equal(run.measurements[.open]?.spread, 0, "two identical sweeps:")

        // The set it builds takes the analyser's errors out again: any device reads as it really is.
        let set = try run.build(created: "2026-12-10T21:00:00")
        equal(set.name, "bench")
        check(set.hasThrough && set.isolation != nil, "with a through and isolation")
        let terms = try set.terms()
        for dut in [DemoDUT.antenna, .filter, .cable] {
            sim.dut = dut
            var raw = Sweep(freqs: [], s11: [], s21: [], raw: true)
            for segment in SweepPlan.segments(start: 400e6, stop: 1000e6, points: 301) {
                let part = try sim.scan(segment, raw: true)
                raw.freqs += part.freqs
                raw.s11 += part.s11
                raw.s21 += part.s21
            }
            let fixed = try set.apply(raw, terms: terms)
            var worst11 = 0.0, worst21 = 0.0, uncorrected = 0.0
            for i in fixed.freqs.indices {
                let truth = dut.response(fixed.freqs[i])
                worst11 = max(worst11, (fixed.s11[i] - truth.s11).magnitude)
                worst21 = max(worst21, (fixed.s21[i] - truth.s21).magnitude)
                uncorrected = max(uncorrected, (raw.s11[i] - truth.s11).magnitude)
            }
            check(worst11 < 1e-9, "\(dut.rawValue): S11 off by \(worst11)")
            check(worst21 < 1e-9, "\(dut.rawValue): S21 off by \(worst21)")
            check(uncorrected > 0.05, "\(dut.rawValue): the raw reading really was wrong (\(uncorrected))")
        }

        // Doubts: the wrong standard on the port.
        var wrong = CalibrationRun()
        wrong.start = 400e6
        wrong.stop = 1000e6
        wrong.points = 101
        wrong.withThrough = true
        wrong.record(try measure(sim, .open, wrong), for: .open)
        wrong.record(try measure(sim, .open, wrong), for: .short)
        check(wrong.doubt(about: .short)?.contains("SHORT") == true, "the open measured as the short")
        wrong.record(try measure(sim, .short, wrong), for: .short)
        equal(wrong.doubt(about: .short), nil)
        wrong.record(try measure(sim, .short, wrong), for: .load)
        check(wrong.doubt(about: .load)?.contains("LOAD") == true, "the short measured as the load")
        wrong.record(try measure(sim, .load, wrong), for: .load)
        wrong.record(try measure(sim, .load, wrong), for: .open)
        check(wrong.doubt(about: .open)?.contains("OPEN") == true, "the load measured as the open")
        wrong.record(try measure(sim, .isolation, wrong), for: .isolation)
        wrong.record(try measure(sim, .isolation, wrong), for: .through)
        check(wrong.doubt(about: .through)?.contains("cable") == true, "no cable for the through")
        wrong.record(try measure(sim, .through, wrong), for: .isolation)
        check(wrong.doubt(about: .isolation)?.contains("port 2") == true, "the cable still on for the isolation")

        // Doubts: sweeps that don't agree (a loose connector).
        var loose = try measure(sim, .open, wrong)
        loose.spread = 0.3
        wrong.record(loose, for: .open)
        check(wrong.doubt(about: .open)?.contains("0.30") == true, "sweeps that differ")

        // In the analyser, the isolation step only where the firmware has one.
        var inDevice = CalibrationRun()
        (inDevice.onDevice, inDevice.withThrough) = (true, true)
        equal(inDevice.steps, [.open, .short, .load, .through], "stock: no isolation")
        inDevice.deviceIsolation = true
        equal(inDevice.steps, [.open, .short, .load, .isolation, .through], "as on the Mac")
        inDevice.withThrough = false
        equal(inDevice.steps, [.open, .short, .load], "nor without a through")

        // The H's raw open reflects about 0.07, its load about 0.01: the open doubted by that.
        var onH = CalibrationRun()
        onH.analyser = .h
        let hOpen = Sweep(freqs: [1e6, 2e6, 3e6], s11: Array(repeating: Complex(0.04, -0.06), count: 3), s21: Array(repeating: .zero, count: 3), raw: true)
        onH.record(CalMeasurement(sweep: hOpen, spread: nil), for: .open)
        equal(onH.doubt(about: .open), nil, "the H's open")
        var hLoad = hOpen
        hLoad.s11 = Array(repeating: Complex(-0.005, -0.008), count: 3)
        onH.record(CalMeasurement(sweep: hLoad, spread: nil), for: .open)
        check(onH.doubt(about: .open)?.contains("OPEN") == true, "the H's load measured as the open")
        onH.analyser = .f2
        onH.record(CalMeasurement(sweep: hOpen, spread: nil), for: .open)
        check(onH.doubt(about: .open) != nil, "on the F V2 that open is doubted")

        // Averaging: the mean, and the largest difference between the sweeps.
        let a = Sweep(freqs: [1e6, 2e6], s11: [Complex(1), Complex(0, 1)], s21: [.zero, .zero], raw: true)
        let b = Sweep(freqs: [1e6, 2e6], s11: [Complex(0.8), Complex(0, 1)], s21: [.zero, Complex(0.5)], raw: true)
        let mean = CalMeasurement.average([a, b], of: .open)
        equal(mean?.sweep.s11, [Complex(0.9), Complex(0, 1)])
        check(abs((mean?.spread ?? 0) - 0.2) < 1e-12, "the spread of S11")
        check(abs((CalMeasurement.average([a, b], of: .through)?.spread ?? 0) - 1) < 1e-12, "a through's spread, relative to its reading")
        check(abs((CalMeasurement.average([a, b], of: .isolation)?.spread ?? 0) - 0.5) < 1e-12, "the isolation's, not")

        // The F V2's raw through reads 3 to 20 and its sweeps differ by 2 to 5 %: settled, where
        // a loose connector's are not.
        let f2 = [1e6, 3e9]
        let t1 = Sweep(freqs: f2, s11: [.zero, .zero], s21: [Complex(3.4), Complex(19.5)], raw: true)
        var t2 = t1
        t2.s21 = [Complex(3.35), Complex(19.0, 0.5)]
        var throughRun = CalibrationRun()
        throughRun.analyser = .f2
        throughRun.withThrough = true
        let settled = CalMeasurement.average([t1, t2], of: .through)!
        check(settled.spread! > 0.03 && settled.spread! < throughRun.spreadLimit(for: .through), "the F V2's through, 3 % apart")
        throughRun.record(settled, for: .through)
        equal(throughRun.doubt(about: .through), nil, "a settled through on the F V2")
        t2.s21[1] = Complex(15)
        throughRun.record(CalMeasurement.average([t1, t2], of: .through)!, for: .through)
        check(throughRun.doubt(about: .through)?.contains("23.1 %") == true, "a loose one, in per cent")
        throughRun.analyser = .h
        equal(throughRun.spreadLimit(for: .through), 0.04, "the H's, under 2 % apart, kept tighter:")
        equal(CalMeasurement.average([a], of: .open)?.spread, nil, "one sweep has no spread:")
        check(CalMeasurement.average([a, Sweep(freqs: [1e6], s11: [.one], s21: [.zero])], of: .open) == nil, "different points can't be averaged")
        check(CalMeasurement.average([], of: .open) == nil, "nothing to average")

        // Measuring a standard again forgets it and the ones after it.
        run.redo(from: .load)
        equal(run.next, .load)
        check(run.measurements[.short] != nil && run.measurements[.through] == nil, "the ones before stay")
        do {
            _ = try run.build(created: "")
            check(false, "an unfinished run can't be built")
        } catch {}

        // Without a through: S11 only.
        var onePort = CalibrationRun()
        onePort.name = " one "
        onePort.start = 400e6
        onePort.stop = 1000e6
        onePort.points = 51
        for standard in onePort.steps { onePort.record(try measure(sim, standard, onePort), for: standard) }
        let plain = try onePort.build(created: "now")
        equal(plain.name, "one", "the name is trimmed:")
        check(!plain.hasThrough, "no through")

        // The same standard three times can't be solved, and says so when it is built.
        var same = onePort
        for standard in same.steps { same.record(try measure(sim, .open, same), for: standard) }
        do {
            _ = try same.build(created: "")
            check(false, "three opens can't make a calibration")
        } catch {}

        // Names.
        equal(CalibrationRun.nameProblem("bench"), nil)
        equal(CalibrationRun.nameProblem("868 MHz antenna jig"), nil)
        check(CalibrationRun.nameProblem("") != nil && CalibrationRun.nameProblem("   ") != nil, "empty")
        check(CalibrationRun.nameProblem("../etc") != nil && CalibrationRun.nameProblem(".hidden") != nil, "paths and dot files")
        check(CalibrationRun.nameProblem(String(repeating: "x", count: 61)) != nil, "too long")

        // Saving, listing, loading and deleting, in a folder of its own.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vmatvna-test-\(UUID().uuidString)")
        setenv("VNA_DATA_DIR", folder.path, 1)
        defer { try? FileManager.default.removeItem(at: folder) }
        equal(CalibrationStore.names(), [])
        try CalibrationStore.save(set)
        try CalibrationStore.save(plain)
        equal(CalibrationStore.names(), ["bench", "one"])
        equal(try CalibrationStore.load("bench"), set)
        try CalibrationStore.delete("one")
        equal(CalibrationStore.names(), ["bench"])
        do {
            _ = try CalibrationStore.load("one")
            check(false, "a deleted set is gone")
        } catch {}

        finish("CalibrationRunTests")
    }
}
