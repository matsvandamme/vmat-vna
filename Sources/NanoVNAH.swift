// The NanoVNA-H behind its shell (hugen79's firmware for nanovna.com's analyser). Foundation only.
//
// Its shell is the F V2's ancestor and differs where it matters (docs/device-protocol.md, "The
// NanoVNA-H"): `scan start stop points` measures one scan and answers nothing, and leaves the
// analyser paused; the scan is then read back with `frequencies`, `data 0` and `data 1`. A scan
// doesn't change the analyser's own sweep, so `resume` puts it back exactly as it was. Its
// calibration follows a save slot: whenever the range changes, the firmware works the
// calibration out again from the slot it saved or recalled last.

import Foundation

final class NanoVNAH: VNADevice {
    let identity: DeviceIdentity
    private let shell: Shell
    private let model = AnalyserModel.h
    /// The analyser's own sweep when the app connected.
    private var home: (start: Int, stop: Int, points: Int)
    /// A scan left the analyser paused: `resume` restarts its own sweeping.
    private var paused = false
    /// Its correction was on when the app connected (or after a calibration made here), so a raw
    /// scan switches it off and restore switches it on again. Never switched on otherwise: with
    /// nothing measured it would correct with whatever its arrays hold.
    private var correctionOn: Bool
    private var correctionOff = false
    /// A calibration was just worked out here and isn't in a slot yet.
    private var unsaved = false

    init(shell: Shell) throws {
        self.shell = shell
        var info: [String: String] = [:]
        for line in try shell.command("info", timeout: 3) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            info[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // "Board: NanoVNA-H" (the H4 says "NanoVNA-H 4": a different board, not driven here).
        guard info["board"] == model.rawValue else { throw VNAError.wrongModel(info["board"] ?? info["model"] ?? "nothing") }
        // It has no serial number command.
        identity = DeviceIdentity(model: model.rawValue, firmware: try shell.command("version", timeout: 3).joined(separator: " "),
                                  build: info["build time"] ?? "", serial: "")
        let words = (try shell.command("sweep", timeout: 3).first ?? "").split(separator: " ").compactMap { Int($0) }
        guard words.count == 3 else { throw VNAError.io("Unexpected reply to sweep") }
        home = (words[0], words[1], words[2])
        correctionOn = try shell.command("cal", timeout: 3).joined(separator: " ").contains("cal'ed")
    }

    func batteryVolts() throws -> Double {
        let word = try shell.command("vbat", timeout: 3).first?.split(separator: " ").first.map(String.init) ?? ""
        guard let mv = Double(word) else { throw VNAError.io("Unexpected reply to vbat") }
        return mv / 1000
    }

    /// In the F V2's words. Once worked out, the H reports the open as "Es", the short as "Er"
    /// and the through as "Et"; "cal'ed" means it is switched on.
    func deviceCalibration() throws -> [String] {
        let words = Set(try shell.command("cal", timeout: 3).joined(separator: " ").split(separator: " ").map(String.init))
        let found: [(String, [String])] = [("load", ["load"]), ("open", ["open", "Es"]), ("short", ["short", "Er"]),
                                           ("thru", ["thru", "Et"]), ("isoln", ["isoln"])]
        return found.filter { !words.isDisjoint(with: $0.1) }.map(\.0)
    }

    func scan(_ s: SweepPlan.Segment, raw: Bool) throws -> Sweep {
        guard (SweepPlan.minPoints...model.maxScanPoints).contains(s.points) else {
            throw VNAError.refused("A scan on the NanoVNA-H takes \(SweepPlan.minPoints) to \(model.maxScanPoints) points")
        }
        guard Double(s.start) >= model.minHz, Double(s.stop) <= model.maxHz, s.start <= s.stop else {
            throw VNAError.refused("The NanoVNA-H covers \(Fmt.hz(model.minHz)) to \(Fmt.hz(model.maxHz))")
        }
        if raw, correctionOn, !correctionOff {
            _ = try shell.command("cal off", timeout: 3)
            correctionOff = true
        } else if !raw, correctionOff {
            _ = try shell.command("cal on", timeout: 3)
            correctionOff = false
        }
        // About 0.85 s for 101 points; it answers when the scan is done.
        paused = true
        let reply = try shell.command("scan \(s.start) \(s.stop) \(s.points)", timeout: 5 + Double(s.points) * 0.1)
        if let problem = reply.first { throw VNAError.refused("The analyser refused the scan: \(problem)") }
        let freqs = try shell.command("frequencies", timeout: 5).map { line -> Double in
            guard let f = Double(line) else { throw VNAError.io("Unexpected reply to frequencies: \(line)") }
            return f
        }
        func values(_ array: Int) throws -> [Complex] {
            try shell.command("data \(array)", timeout: 5).map { line in
                let n = line.split(separator: " ").compactMap { Double($0) }
                guard n.count == 2 else { throw VNAError.io("Unexpected reply to data \(array): \(line)") }
                return Complex(n[0], n[1])
            }
        }
        let sweep = Sweep(freqs: freqs, s11: try values(0), s21: try values(1), raw: raw)
        guard sweep.count == s.points, sweep.s11.count == s.points, sweep.s21.count == s.points else {
            throw VNAError.io("The scan returned \(sweep.count) of \(s.points) points")
        }
        // The firmware spaces its points as the app does: anything else is someone else's scan.
        if let first = freqs.first, let last = freqs.last, Int(first) != s.start || Int(last) != s.stop {
            throw VNAError.io("The analyser's points don't match the scan asked for")
        }
        return sweep
    }

    /// The H finishes every scan it starts (one is under a second).
    func stopScan() {}

    func screenshot() throws -> Screenshot {
        let (w, h, highFirst) = model.screen
        return Screenshot(width: w, height: h, highByteFirst: highFirst, rgb565: try shell.bytes("capture", count: w * h * 2, timeout: 15))
    }

    func setPointAveraging(_ n: Int) throws {
        throw VNAError.refused("The NanoVNA-H doesn't average points on the analyser")
    }

    func resetCalibration() throws {
        _ = try shell.command("cal reset", timeout: 3)
        correctionOn = false
        correctionOff = false
        unsaved = false
    }

    func takeStandard(_ standard: CalStandard) throws {
        guard let step = DeviceCal.step(standard) else { throw VNAError.refused("The analyser has no \(standard.rawValue) step") }
        // It copies the last scan (all of its 101 points): the calibration's range was just scanned.
        let reply = try shell.command("cal \(step)", timeout: 5)
        if let problem = reply.first { throw VNAError.refused(problem) }
    }

    func finishCalibration(_ range: SweepPlan.Segment) throws {
        guard range.points == model.maxScanPoints else {
            throw VNAError.refused("The NanoVNA-H's own calibration takes \(model.maxScanPoints) points")
        }
        // Its own sweep becomes the calibration's range (its correction is off since the reset,
        // so nothing is worked out again from a slot), then the calibration is worked out.
        _ = try shell.command("sweep \(range.start) \(range.stop)", timeout: 3)
        let reply = try shell.command("cal done", timeout: 10)
        if let problem = reply.first { throw VNAError.refused(problem) }
        correctionOn = true
        correctionOff = false
        unsaved = true
        home = (range.start, range.stop, home.points)
        // Left paused until it is saved: resuming works the calibration out again from the slot
        // saved or recalled last, which would replace this one.
        paused = true
    }

    func recall(slot: Int) throws -> (range: SweepPlan.Segment, changed: Bool) {
        guard model.slots.contains(slot) else { throw VNAError.refused(model.slotsText) }
        try restore()
        let before = (try sweepNow(), try deviceCalibration(), try shell.command("data 2", timeout: 5))
        // It pauses, loads the slot and sweeps again by itself.
        let reply = try shell.command("recall \(slot)", timeout: 5)
        if let problem = reply.first { throw VNAError.refused(problem) }
        let after = (try sweepNow(), try deviceCalibration(), try shell.command("data 2", timeout: 5))
        home = after.0
        correctionOn = try shell.command("cal", timeout: 3).joined(separator: " ").contains("cal'ed")
        correctionOff = false
        paused = false
        unsaved = false
        let changed = after.0 != before.0 || after.1 != before.1 || after.2 != before.2
        return (SweepPlan.Segment(start: home.start, stop: home.stop, points: home.points), changed)
    }

    func save(slot: Int) throws {
        guard model.slots.contains(slot) else { throw VNAError.refused(model.slotsText) }
        if unsaved {
            // As it is: resuming first would work the calibration out again from the slot saved
            // last. Its correction goes on, so the slot keeps it switched on.
            if correctionOff {
                _ = try shell.command("cal on", timeout: 3)
                correctionOff = false
            }
        } else {
            // Its own sweep and the calibration for it, not the last scan's points.
            try restore()
        }
        let reply = try shell.command("save \(slot)", timeout: 10)
        if let problem = reply.first { throw VNAError.refused(problem) }
        unsaved = false
        try restore()
    }

    /// Its own sweeping again between the app's sweeps, so its screen doesn't stand still.
    func idle() throws {
        // A calibration just made stays paused until it is saved (finishCalibration).
        if !unsaved { try restore() }
    }

    private func sweepNow() throws -> (start: Int, stop: Int, points: Int) {
        let words = (try shell.command("sweep", timeout: 3).first ?? "").split(separator: " ").compactMap { Int($0) }
        guard words.count == 3 else { throw VNAError.io("Unexpected reply to sweep") }
        return (words[0], words[1], words[2])
    }

    func restore() throws {
        if correctionOff {
            _ = try shell.command("cal on", timeout: 3)
            correctionOff = false
        }
        if paused {
            // Its own sweep again, and its calibration worked out for it from its slot.
            _ = try shell.command("resume", timeout: 3)
            paused = false
        }
    }
}
