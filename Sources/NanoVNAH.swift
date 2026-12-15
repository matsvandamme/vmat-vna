// The NanoVNA-H behind its shell (hugen79's firmware for nanovna.com's analyser). Foundation only.
//
// Its shell is the F V2's ancestor and differs where it matters (docs/device-protocol.md, "The
// NanoVNA-H"): `scan start stop points` measures one scan and answers nothing, and leaves the
// analyser paused; the scan is then read back with `frequencies`, `data 0` and `data 1`. A scan
// doesn't change the analyser's own sweep, so `resume` puts it back exactly as it was. Its
// calibration follows a save slot: whenever the range changes, the firmware works the
// calibration out again from the slot it saved or recalled last.
//
// DiSlord's firmware (NanoVNA-D, and hugen79's later releases, built from it) has a shell of its
// own, read from its source at v1.2.46 and then tried on an H: `scan start stop points mask`
// answers the readings at once, and a mask bit leaves its correction out, so a raw scan doesn't
// switch it off. A scan's point count becomes the analyser's own, so `sweep` puts that back before
// `resume`. A calibration step measures the standard itself, over the analyser's own sweep. The
// calibration stays in memory whatever the range, as on the F V2.
//
// The open firmware for the H (firmware/src/h, "open-h-0.1.0-i3") answers DiSlord's masked scan,
// measures each standard itself over its own sweep as DiSlord's does, keeps its calibration in RAM
// (image 3) and from image 4 in five save slots. A scan doesn't change its own sweep.

import Foundation

final class NanoVNAH: VNADevice {
    /// Whose firmware answers: the shells differ in `scan` and the calibration.
    enum Firmware { case hugen79, dislord, open }

    let identity: DeviceIdentity
    let firmware: Firmware
    private let shell: Shell
    private let model = AnalyserModel.h
    /// DiSlord's firmware: the last scan, the range a calibration step measures.
    private var lastScan: SweepPlan.Segment?
    /// DiSlord's firmware: a calibration step moved its own range off `home`.
    private var moved = false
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
        let lines = try shell.command("info", timeout: 3)
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            info[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // "Board: NanoVNA-H" (the H4 says "NanoVNA-H 4": a different board, not driven here).
        // DiSlord's says "Board: NanoVNA" and "Version: 1.2.46 [p:101, IF:12k, ADC:192k,
        // Lcd:320x240]"; hugen79's of 2019 has no such line. Its H4 build's screen is 480x320.
        let version = info["version"] ?? ""
        firmware = version.hasPrefix("open-h-") ? .open : version.contains("[p:") ? .dislord : .hugen79
        // DiSlord's before 1.0.38 (September 2020) has no bracket, nor the mask bit for a raw scan.
        if firmware == .hugen79, lines.contains(where: { $0.contains("DiSlord") }) {
            throw VNAError.refused("This NanoVNA-H runs a DiSlord firmware from before 1.0.38: update it to drive it from here")
        }
        let board = info["board"] ?? ""
        guard board == model.rawValue || (firmware == .dislord && board == "NanoVNA"),
              firmware != .dislord || version.contains("Lcd:320x240") else {
            throw VNAError.wrongModel(info["board"] ?? info["model"] ?? "nothing")
        }
        // It has no serial number command.
        identity = DeviceIdentity(model: model.rawValue, firmware: try shell.command("version", timeout: 3).joined(separator: " "),
                                  build: info["build time"] ?? "", serial: "",
                                  rawFamily: firmware == .open ? "open" : firmware == .dislord ? "DiSlord" : "hugen79")
        home = try Self.sweepNow(shell)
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
        if firmware != .hugen79 { return try scanDiSlord(s, raw: raw) }
        if raw, correctionOn, !correctionOff {
            _ = try shell.command("cal off", timeout: 3)
            correctionOff = true
        } else if !raw, correctionOff {
            _ = try shell.command("cal on", timeout: 3)
            correctionOff = false
        }
        // hugen79's firmware cuts a scan short at a touch or the jog switch, or what it takes for
        // one, and says nothing: past the first point its arrays still hold the scan before. Real
        // readings never repeat exactly, so a scan that does is taken again.
        for _ in 0..<4 {
            let sweep = try scanOnce(s, raw: raw)
            defer { last = (sweep.s11, sweep.s21) }
            if !repeatsLast(sweep) { return sweep }
        }
        throw VNAError.io("The NanoVNA-H keeps cutting its scans short: is something pressing its screen or its jog switch?")
    }

    /// The readings of the last scan read back (hugen79's firmware).
    private var last: (s11: [Complex], s21: [Complex]) = ([], [])

    /// Past the first point, every reading the two scans share as the scan before left it.
    private func repeatsLast(_ sweep: Sweep) -> Bool {
        let n = min(sweep.count, last.s11.count, last.s21.count)
        guard n >= 3 else { return false }
        return (1..<n).allSatisfy { sweep.s11[$0] == last.s11[$0] && sweep.s21[$0] == last.s21[$0] }
    }

    private func scanOnce(_ s: SweepPlan.Segment, raw: Bool) throws -> Sweep {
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

    private func scanDiSlord(_ s: SweepPlan.Segment, raw: Bool) throws -> Sweep {
        paused = true
        lastScan = s
        // Frequency, S11 and S21 (1, 2, 4), without its electrical delay or S21 offset (16, 32),
        // and raw without its correction (8). Its bandwidth sets the time: up to about 0.3 s a point.
        let mask = 0b11_0111 | (raw ? 0b1000 : 0)
        let lines = try shell.command("scan \(s.start) \(s.stop) \(s.points) \(mask)", timeout: 5 + Double(s.points) * 0.3)
        var freqs: [Double] = [], s11: [Complex] = [], s21: [Complex] = []
        for line in lines {
            // Its numbers take a comma when the analyser is set to show one.
            let n = line.replacingOccurrences(of: ",", with: ".").split(separator: " ").compactMap { Double($0) }
            guard n.count == 5 else {
                if freqs.isEmpty { throw VNAError.refused("The analyser refused the scan: \(line)") }
                throw VNAError.io("Unexpected reply to scan: \(line)")
            }
            freqs.append(n[0])
            s11.append(Complex(n[1], n[2]))
            s21.append(Complex(n[3], n[4]))
        }
        guard freqs.count == s.points else { throw VNAError.io("The scan returned \(freqs.count) of \(s.points) points") }
        if let first = freqs.first, let last = freqs.last, Int(first) != s.start || Int(last) != s.stop {
            throw VNAError.io("The analyser's points don't match the scan asked for")
        }
        return Sweep(freqs: freqs, s11: s11, s21: s21, raw: raw)
    }

    /// The H finishes every scan it starts (one is under a second).
    func stopScan() {}

    func screenshot() throws -> Screenshot {
        let (w, h, highFirst) = model.screen
        return Screenshot(width: w, height: h, highByteFirst: highFirst, rgb565: try shell.bytes("capture", count: w * h * 2, timeout: 15))
    }

    func setPointAveraging(_ n: Int) throws {
        // The H's open firmware averages each reading over n blocks of its detector (`avg`).
        guard firmware == .open, identity.kind.hasPointAveraging else {
            throw VNAError.refused("The NanoVNA-H doesn't average points on the analyser (its open firmware does)")
        }
        guard FirmwareKind.pointAveragingChoices.contains(n) else { throw VNAError.refused("Averaging takes 1, 2, 4, 8 or 16") }
        let reply = try shell.command("avg \(n)", timeout: 3)
        if let problem = reply.first { throw VNAError.refused(problem) }
    }

    func resetCalibration() throws {
        _ = try shell.command("cal reset", timeout: 3)
        correctionOn = false
        correctionOff = false
        unsaved = false
    }

    func takeStandard(_ standard: CalStandard) throws {
        guard let step = DeviceCal.step(standard) else { throw VNAError.refused("The analyser has no \(standard.rawValue) step") }
        if firmware != .hugen79 {
            // It measures the standard itself, over its own sweep: that becomes the range just
            // scanned. At least 100 Hz of bandwidth, so a few seconds.
            guard let r = lastScan else { throw VNAError.refused("Scan the calibration's range before taking a standard") }
            _ = try shell.command("sweep \(r.start) \(r.stop) \(r.points)", timeout: 3)
            moved = true
            let reply = try shell.command("cal \(step)", timeout: 60)
            if let problem = reply.first { throw VNAError.refused(problem) }
            return
        }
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
        _ = try shell.command("sweep \(range.start) \(range.stop)" + (firmware != .hugen79 ? " \(range.points)" : ""), timeout: 3)
        let reply = try shell.command("cal done", timeout: 10)
        if let problem = reply.first { throw VNAError.refused(problem) }
        correctionOn = true
        correctionOff = false
        home = (range.start, range.stop, firmware != .hugen79 ? range.points : home.points)
        moved = false
        // hugen79's: left paused until it is saved, as resuming works the calibration out again
        // from the slot saved or recalled last, which would replace this one. DiSlord's keeps it.
        unsaved = firmware == .hugen79
        paused = true
    }

    func recall(slot: Int) throws -> (range: SweepPlan.Segment, changed: Bool) {
        guard model.slots.contains(slot) else { throw VNAError.refused(model.slotsText) }
        if firmware == .open, !identity.kind.hasSlots { throw VNAError.refused("The H's open firmware has save slots from image 4") }
        try restore()
        let before = (try sweepNow(), try deviceCalibration(), try shell.command("data 2", timeout: 5))
        // It pauses, loads the slot and sweeps again by itself. DiSlord's says "Err, default load"
        // for an empty slot, and loads nothing.
        let reply = try shell.command("recall \(slot)", timeout: 5)
        // The H's open firmware says "recall: the slot is empty", and loads nothing either.
        if let problem = reply.first, !(firmware == .dislord && problem.hasPrefix("Err")),
           !(firmware == .open && problem.hasSuffix("the slot is empty")) { throw VNAError.refused(problem) }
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
        if firmware == .open, !identity.kind.hasSlots { throw VNAError.refused("The H's open firmware has save slots from image 4") }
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

    private func sweepNow() throws -> (start: Int, stop: Int, points: Int) { try Self.sweepNow(shell) }

    /// Its own sweep. hugen79's firmware keeps one set by centre and span as the centre and
    /// the span made negative, and says so: `888000000 -200000000 101`.
    private static func sweepNow(_ shell: Shell) throws -> (start: Int, stop: Int, points: Int) {
        let words = (try shell.command("sweep", timeout: 3).first ?? "").split(separator: " ").compactMap { Int($0) }
        guard words.count == 3 else { throw VNAError.io("Unexpected reply to sweep") }
        guard words[1] < 0 else { return (words[0], words[1], words[2]) }
        let half = -words[1] / 2
        return (words[0] - half, words[0] + half, words[2])
    }

    func restore() throws {
        if correctionOff {
            _ = try shell.command("cal on", timeout: 3)
            correctionOff = false
        }
        if paused {
            // DiSlord's: a scan left its point count as its own. A start or stop sent would also
            // switch its screen from centre and span to start and stop, so only the count goes
            // back (`sweep` skips zeros), unless a calibration step moved its range.
            if firmware == .dislord {
                let range = moved ? "\(home.start) \(home.stop)" : "0 0"
                _ = try shell.command("sweep \(range) \(home.points)", timeout: 3)
                moved = false
            }
            // Its own sweep again, and (hugen79's) its calibration worked out for it from its slot.
            _ = try shell.command("resume", timeout: 3)
            paused = false
        }
    }

    /// `reset dfu`: the open firmware's, and hugen79's and DiSlord's before it. No answer to wait
    /// for: the analyser restarts into ST's loader at once, and its port goes away.
    func enterDFU() throws {
        try restore()
        try shell.send(Array("reset dfu\r".utf8))
    }
}
