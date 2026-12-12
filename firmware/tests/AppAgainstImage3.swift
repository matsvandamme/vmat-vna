// VMAT VNA's own device code (Sources/Device.swift and Serial.swift, unchanged) against image 3's or
// 4's shell on a pseudo-terminal (tests/host_shell.c, built with IMAGE=3 or 4): the calibration "in
// the analyser" made step for step the way the app makes it (Model.measure, finishDeviceCalibration),
// then corrected, raw and out-of-range sweeps the way the app asks for them; then the save slots,
// refused by image 3 and kept by image 4.
//
//   swiftc ... firmware/tests/AppAgainstImage3.swift -o app_vs_image3 && app_vs_image3 path/to/host_shell_N N

import Foundation

@main
struct AppAgainstImage3 {
    static func truth(_ f: Double) -> Complex {
        let f0 = 868e6
        let z = Complex(46, 46 * 14 * (f / f0 - f0 / f))
        return (z - Complex(50)) / (z + Complex(50))
    }

    static func main() {
        let server = Process()
        server.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let out = Pipe()
        server.standardOutput = out
        // The shell must never outlive the test (it would hold test.sh's output open): stopped
        // before finish(), which exits, and on any error.
        do {
            try server.run()
            try run(out, image: Int(CommandLine.arguments.dropFirst(2).first ?? "3") ?? 3)
        } catch {
            print("FAIL app_vs_image\(CommandLine.arguments.dropFirst(2).first ?? "3"): \(error)")
            server.terminate()
            exit(1)
        }
        server.terminate()
        server.waitUntilExit()
        finish("app_vs_image" + (CommandLine.arguments.dropFirst(2).first ?? "3"))
    }

    static func run(_ out: Pipe, image: Int) throws {
        var first = Data()
        while !first.contains(0x0A) { first.append(out.fileHandleForReading.availableData) }
        let path = String(decoding: first.prefix { $0 != 0x0A }, as: UTF8.self)

        let shell = try SerialShell(path: path)
        let vna = try NanoVNAF2(shell: shell)
        equal(vna.identity.firmware, "open-0.5.1-i\(image)")
        _ = try shell.command("dut errors on", timeout: 3)  // the simulated analyser's error terms

        // Stopping a scan part-way, from another thread, the way the app's Stop does: the scan
        // ends with VNAError.stopped within a few points, and the next one is whole.
        check(vna.identity.kind.canStopScan, "0.4.1 stops a scan")
        _ = try shell.command("dut slow 20000", timeout: 3)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { vna.stopScan() }
        let began = Date()
        var stopped = false
        do { _ = try vna.scan(SweepPlan.Segment(start: 800_000_000, stop: 900_000_000, points: 301), raw: false) } catch VNAError.stopped { stopped = true }
        check(stopped, "the scan was stopped")
        check(Date().timeIntervalSince(began) < 1, "within a few points, not the six seconds it would take")
        _ = try shell.command("dut slow 0", timeout: 3)
        equal(try vna.scan(SweepPlan.Segment(start: 800_000_000, stop: 900_000_000, points: 11), raw: false).count, 11)

        // The app's steps: the first standard empties the old calibration, then each standard is
        // scanned raw and taken.
        let range = SweepPlan.Segment(start: 800_000_000, stop: 940_000_000, points: 141)
        let steps: [(String, CalStandard)] = [("open", .open), ("short", .short), ("load", .load), ("thru", .through)]
        for (n, (dut, standard)) in steps.enumerated() {
            _ = try shell.command("dut \(dut)", timeout: 3)
            if n == 0 { try vna.resetCalibration() }
            _ = try vna.scan(range, raw: true)
            try vna.takeStandard(standard)
        }
        try vna.finishCalibration(range)
        equal(try vna.deviceCalibration().sorted(), ["load", "open", "short", "thru"])

        // A calibration step stopped part-way, as the wizard's Cancel does: VNAError.stopped, and the
        // standard isn't taken (0.4.2).
        _ = try shell.command("sweep \(range.start) \(range.stop) \(range.points)", timeout: 3)  // the set's own range
        _ = try shell.command("dut load", timeout: 3)
        _ = try shell.command("dut slow 20000", timeout: 3)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { vna.stopScan() }
        var stepStopped = false
        do { try vna.takeStandard(.load) } catch VNAError.stopped { stepStopped = true }
        check(stepStopped, "the calibration step was stopped")
        _ = try shell.command("dut slow 0", timeout: 3)
        check(!(try vna.deviceCalibration()).contains("load"), "a stopped standard isn't taken")
        _ = try shell.command("cal load", timeout: 30)  // taken again, whole
        try vna.finishCalibration(range)

        // Averaging on the analyser, as the app sends it on connecting and from the front panel.
        check(vna.identity.kind.hasPointAveraging, "images 3 and 4 average points")
        try vna.setPointAveraging(4)
        equal(try shell.command("avg", timeout: 3), ["4"])
        try vna.setPointAveraging(1)

        // Corrected: the antenna's own S11, and half the signal through (less port 2's leak,
        // which the app's steps don't take out: there is no isolation step in the stock set).
        _ = try shell.command("dut antenna", timeout: 3)
        let sweep = try vna.scan(range, raw: false)
        equal(sweep.count, 141)
        let worst11 = zip(sweep.freqs, sweep.s11).map { ($1 - truth($0)).magnitude }.max() ?? 1
        let worst21 = sweep.s21.map { ($0 - Complex(0.5)).magnitude }.max() ?? 1
        check(worst11 < 1e-4, "corrected S11 is the antenna's own: \(worst11)")
        check(worst21 < 5e-3, "corrected S21 is the antenna's own, less the leak: \(worst21)")

        // Raw, then corrected again: the app's own bookkeeping of `cal off` and `cal on`.
        let raw = try vna.scan(range, raw: true)
        check((raw.s11[68] - truth(raw.freqs[68])).magnitude > 0.1, "a raw scan carries the error terms")
        let again = try vna.scan(range, raw: false)
        check((again.s11[68] - truth(again.freqs[68])).magnitude < 1e-4, "corrected again after a raw scan")

        // Outside the calibrated range: zeros, which the app reads as "outside".
        let outside = try vna.scan(.init(start: 700_000_000, stop: 750_000_000, points: 11), raw: false)
        check(outside.s11.allSatisfy { $0 == Complex(0) } && outside.s21.allSatisfy { $0 == Complex(0) }, "zeros outside")

        if image == 3 {
            // No storage in image 3: a slot is refused in the firmware's own words.
            do {
                try vna.save(slot: 1)
                check(false, "save should be refused")
            } catch let VNAError.refused(why) {
                check(why.hasPrefix("save:"), why)
            }
            let recalled = try? vna.recall(slot: 1)
            check(recalled == nil, "recall is refused too")
        } else {
            // Image 4 keeps it: saved as the app saves (its own range, correction on), then an empty
            // slot changes nothing, and the saved one comes back with its range.
            try vna.save(slot: 2)
            let empty = try vna.recall(slot: 5)
            check(!empty.changed, "an empty slot changes nothing")
            _ = try shell.command("cal reset", timeout: 3)
            equal(try vna.deviceCalibration(), [])
            let back = try vna.recall(slot: 2)
            check(back.changed, "slot 2 loads")
            equal(back.range, range, "with the calibration's range")
            equal(try vna.deviceCalibration().sorted(), ["load", "open", "short", "thru"])
            let again = try vna.scan(range, raw: false)
            let worst = zip(again.freqs, again.s11).map { ($1 - truth($0)).magnitude }.max() ?? 1
            check(worst < 1e-4, "corrected through the recalled calibration: \(worst)")
        }
    }
}
