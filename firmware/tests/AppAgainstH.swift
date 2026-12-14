// VMAT VNA's own NanoVNA-H code (Sources/NanoVNAH.swift, Device.swift and Serial.swift, unchanged)
// against the H's open firmware, image 3, on a pseudo-terminal (tests/h_host_shell.c): the
// identity, raw and corrected scans, the calibration "in the analyser" made the way the app makes
// it, and the slots it doesn't have yet.
//
//   swiftc ... firmware/tests/AppAgainstH.swift -o app_vs_h && app_vs_h path/to/h_host_shell_N N   (3 or 4)

import Foundation

@main
struct AppAgainstH {
    static func main() {
        let server = Process()
        server.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let out = Pipe()
        server.standardOutput = out
        let image = Int(CommandLine.arguments.dropFirst(2).first ?? "3") ?? 3
        do {
            try server.run()
            try run(out, image: image)
        } catch {
            print("FAIL app_vs_h\(image): \(error)")
            server.terminate()
            exit(1)
        }
        server.terminate()
        server.waitUntilExit()
        finish("app_vs_h\(image)")
    }

    static func run(_ out: Pipe, image: Int) throws {
        var first = Data()
        while !first.contains(0x0A) { first.append(out.fileHandleForReading.availableData) }
        let path = String(decoding: first.prefix { $0 != 0x0A }, as: UTF8.self)
        let shell = try SerialShell(path: path)
        _ = try shell.command("dut load", timeout: 3)

        let vna = try NanoVNAH(shell: shell)
        check(vna.firmware == .open, "told apart from hugen79's and DiSlord's")
        equal(vna.identity.firmware, "open-h-0.1.0-i\(image)")
        equal(vna.identity.rawFamily, "open")
        equal(vna.identity.kind.hOpenImage, image)
        check(!vna.identity.kind.isOpen, "none of the F V2's open-firmware abilities")
        check(vna.identity.kind.hasOwnCalibration, "its own calibration")
        equal(vna.identity.kind.hasSlots, image >= 4, "slots from image 4")
        check(vna.identity.hasDeviceIsolation, "an isolation step")
        equal(vna.identity.deviceCalibrationProblem(slot: nil), nil)
        equal(vna.identity.deviceCalibrationProblem(slot: 0) == nil, image >= 4, "a slot refused before image 4")
        equal(try vna.batteryVolts(), 4.012)
        check(vna.identity.kind.hasPointAveraging, "averaging on the analyser")
        try vna.setPointAveraging(4)
        equal(try shell.command("avg", timeout: 3), ["4"])
        try vna.setPointAveraging(1)

        // A raw scan: an H's small raw readings, its points where the app asked.
        let range = SweepPlan.Segment(start: 200_000_000, stop: 800_000_000, points: 101)
        let raw = try vna.scan(range, raw: true)
        equal(raw.count, 101)
        equal(raw.freqs.first, 200_000_000)
        equal(raw.freqs.last, 800_000_000)
        check(raw.s11.allSatisfy { $0.magnitude > 0.005 && $0.magnitude < 0.05 }, "a load's raw readings")

        // The calibration in the analyser, step for step as the app makes it: reset, the range
        // scanned, each standard taken (the analyser measures it), then worked out.
        try vna.resetCalibration()
        _ = try vna.scan(range, raw: true)
        for (dut, standard) in [("open", CalStandard.open), ("short", .short), ("load", .load), ("thru", .through), ("none", .isolation)] {
            _ = try shell.command("dut \(dut)", timeout: 3)
            try vna.takeStandard(standard)
        }
        try vna.finishCalibration(range)
        equal(Set(try vna.deviceCalibration()), Set(["load", "open", "short", "thru", "isoln"]))
        _ = try shell.command("dut load", timeout: 3)
        let corrected = try vna.scan(range, raw: false)
        check(corrected.s11.allSatisfy { $0.magnitude < 1e-4 }, "a load reads 0 once corrected")
        _ = try shell.command("dut open", timeout: 3)
        check(try vna.scan(range, raw: false).s11.allSatisfy { ($0 - Complex(1)).magnitude < 1e-4 }, "an open reads 1")
        check(try vna.scan(range, raw: true).s11.allSatisfy { ($0 - Complex(1)).magnitude > 0.5 }, "raw leaves it out")

        if image < 4 {
            // No slots in this image: both ways refused, and its calibration still on.
            var refused = 0
            do { try vna.save(slot: 0) } catch VNAError.refused { refused += 1 }
            do { _ = try vna.recall(slot: 0) } catch VNAError.refused { refused += 1 }
            equal(refused, 2)
        } else {
            // Kept in slot 2, forgotten at a power-off, recalled with its range; an empty slot
            // loads nothing and isn't an error.
            try vna.save(slot: 2)
            _ = try shell.command("dut poweroff", timeout: 3)
            equal(try vna.deviceCalibration(), [])
            let (back, changed) = try vna.recall(slot: 2)
            check(changed, "the slot changed what is loaded")
            equal(back, range)
            _ = try shell.command("dut load", timeout: 3)
            check(try vna.scan(range, raw: false).s11.allSatisfy { $0.magnitude < 1e-4 }, "corrected after the recall")
            equal(try vna.recall(slot: 4).changed, false, "an empty slot")
        }
        try vna.restore()
        check(try shell.command("cal", timeout: 3).joined().contains("cal'ed"), "still on after the app lets go")
    }
}
