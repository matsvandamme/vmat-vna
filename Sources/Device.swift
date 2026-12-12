// What the app asks of an analyser, and the NanoVNA-F V2 behind its shell. Foundation only.

import Foundation

struct DeviceIdentity: Equatable {
    var model: String
    var firmware: String
    var build: String
    var serial: String

    /// For the toolbar: "NanoVNA-F V2 · 0.6.0".
    var title: String { model.replacingOccurrences(of: "_", with: " ") + " · " + firmware }

    var kind: FirmwareKind { FirmwareKind(version: firmware) }
}

/// What the analyser's firmware can do, read from its version: the stock firmware ("0.6.0"), or the
/// open firmware ("open-0.4.0-i4", image 4), whose images add abilities one by one.
struct FirmwareKind: Equatable {
    /// The open firmware's image number, or nil for the stock firmware.
    let openImage: Int?
    /// The open firmware's version numbers, e.g. [0, 4, 1]; empty for the stock firmware.
    let openVersion: [Int]

    init(version: String) {
        if version.hasPrefix("open-"), let i = version.range(of: "-i", options: .backwards),
           let n = Int(version[i.upperBound...]) {
            openImage = n
            openVersion = version[version.index(version.startIndex, offsetBy: 5)..<i.lowerBound].split(separator: ".").compactMap { Int($0) }
        } else {
            openImage = nil
            openVersion = []
        }
    }

    var isOpen: Bool { openImage != nil }
    /// The analyser's own calibration: the stock firmware, and the open firmware from image 3.
    var hasOwnCalibration: Bool { openImage.map { $0 >= 3 } ?? true }
    /// Save slots for it: the stock firmware, and the open firmware from image 4.
    var hasSlots: Bool { openImage.map { $0 >= 4 } ?? true }
    /// Each point measured several times and averaged on the analyser (`avg`): the open firmware
    /// from image 3.
    var hasPointAveraging: Bool { (openImage ?? 0) >= 3 }
    static let pointAveragingChoices = [1, 2, 4, 8, 16]
    /// A scan stops part-way on a Ctrl-C: the open firmware from 0.4.1. The stock firmware
    /// finishes every scan it starts.
    var canStopScan: Bool { isOpen && !openVersion.lexicographicallyPrecedes([0, 4, 1]) }

    /// Why this firmware can't make the analyser's own calibration, or keep it in a slot; nil
    /// when it can. The open firmware's image 2 has no calibration, image 3 no slots.
    func deviceCalibrationProblem(slot: Int?) -> String? {
        if !hasOwnCalibration {
            return "This firmware (open image \(openImage ?? 0)) has no calibration of its own: choose “Kept on this Mac”."
        }
        if slot != nil, !hasSlots {
            return "This firmware (open image \(openImage ?? 0)) has no save slots: choose “No slot”. Its calibration stays until the analyser is switched off."
        }
        return nil
    }
}

/// The analyser's own screen: 16-bit pixels (5 bits red, 6 green, 5 blue, low byte first), row by row.
struct Screenshot {
    static let size = (width: 800, height: 480)

    var width = Screenshot.size.width
    var height = Screenshot.size.height
    var rgb565: [UInt8]

    /// Three bytes a pixel: red, green, blue.
    var rgb: [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(width * height * 3)
        for i in stride(from: 0, to: rgb565.count - 1, by: 2) {
            let v = Int(rgb565[i]) | Int(rgb565[i + 1]) << 8
            out.append(UInt8((v >> 11) * 255 / 31))
            out.append(UInt8(((v >> 5) & 63) * 255 / 63))
            out.append(UInt8((v & 31) * 255 / 31))
        }
        return out
    }
}

/// The analyser's own calibration and its seven save slots (docs/device-protocol.md).
enum DeviceCal {
    static let slots = 0...6
    /// Its arrays hold one scan: at most this many points.
    static let maxPoints = SweepPlan.maxScanPoints

    /// The word the analyser's `cal` command takes for a standard; nil for one it has no step for.
    static func step(_ standard: CalStandard) -> String? {
        switch standard {
        case .open: return "open"
        case .short: return "short"
        case .load: return "load"
        case .through: return "thru"
        case .isolation: return nil
        }
    }
}

/// The real analyser over its serial port, or the simulated one of demo mode (Simulator.swift).
/// Called on the serial queue only.
protocol VNADevice: AnyObject {
    var identity: DeviceIdentity { get }
    func batteryVolts() throws -> Double
    /// What the analyser has measured for its own calibration, e.g. ["load", "open", "short"].
    func deviceCalibration() throws -> [String]
    /// One scan of 11 to 301 points. raw: without the analyser's own correction. Throws
    /// VNAError.stopped when `stopScan` stopped it.
    func scan(_ segment: SweepPlan.Segment, raw: Bool) throws -> Sweep
    /// Asks the scan in progress to stop, from any thread; from open firmware 0.4.2 a calibration
    /// step too, which then throws VNAError.stopped. Where the firmware can't, it runs to its end.
    func stopScan()
    /// Leaves the analyser as it was found: its own sweep range, its correction on.
    func restore() throws
    /// What the analyser's screen shows.
    func screenshot() throws -> Screenshot

    /// Empties the analyser's own calibration: its scans are raw until `finishCalibration`.
    func resetCalibration() throws
    /// Takes a standard into the analyser's own calibration. The analyser measures nothing for
    /// it: it copies its last scan, so scan the calibration's range with the standard on first.
    func takeStandard(_ standard: CalStandard) throws
    /// Works out the analyser's own calibration from the standards taken, and switches it on.
    /// From then on the analyser is left on this range when the app lets it go.
    func finishCalibration(_ range: SweepPlan.Segment) throws
    /// Loads a save slot: its calibration and its sweep. Returns the analyser's sweep after it,
    /// and whether anything changed: an empty slot loads nothing (nor does one holding what is
    /// loaded already; the two can't be told apart).
    func recall(slot: Int) throws -> (range: SweepPlan.Segment, changed: Bool)
    /// Keeps the analyser's own calibration and sweep in a save slot, replacing what it held.
    func save(slot: Int) throws
    /// How many times the analyser measures each point and averages it (1 to 16), where the
    /// firmware can (the open firmware from image 3); refused elsewhere.
    func setPointAveraging(_ n: Int) throws
}

final class NanoVNAF2: VNADevice {
    static let model = "NanoVNA-F_V2"

    let identity: DeviceIdentity
    private let shell: Shell
    /// The analyser's own sweep when the app connected, put back on restore: scans leave it changed.
    private var home: (start: Int, stop: Int, points: Int)
    private var moved = false
    private var correctionOff = false

    init(shell: Shell) throws {
        self.shell = shell
        var info: [String: String] = [:]
        for line in try shell.command("info", timeout: 3) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            info[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard info["model"] == Self.model else { throw VNAError.wrongModel(info["model"] ?? "nothing") }
        identity = DeviceIdentity(model: Self.model, firmware: try shell.command("version", timeout: 3).joined(separator: " "),
                                  build: info["build time"] ?? "", serial: try shell.command("SN", timeout: 3).joined(separator: " "))
        let words = (try shell.command("sweep", timeout: 3).first ?? "").split(separator: " ").compactMap { Int($0) }
        guard words.count == 3 else { throw VNAError.io("Unexpected reply to sweep") }
        home = (words[0], words[1], words[2])
    }

    func batteryVolts() throws -> Double {
        let word = try shell.command("vbat", timeout: 3).first?.split(separator: " ").first.map(String.init) ?? ""
        guard let mv = Double(word) else { throw VNAError.io("Unexpected reply to vbat") }
        return mv / 1000
    }

    func deviceCalibration() throws -> [String] {
        try shell.command("cal", timeout: 3).joined(separator: " ").split(separator: " ").map(String.init)
            .filter { ["load", "open", "short", "thru", "isoln"].contains($0) }
    }

    func scan(_ s: SweepPlan.Segment, raw: Bool) throws -> Sweep {
        guard (SweepPlan.minPoints...SweepPlan.maxScanPoints).contains(s.points) else {
            throw VNAError.refused("A scan takes \(SweepPlan.minPoints) to \(SweepPlan.maxScanPoints) points")
        }
        moved = true
        if raw {
            // A change of range switches the analyser's correction back on, so the range goes
            // first, then the correction is switched off, then the scan.
            _ = try shell.command("sweep \(s.start) \(s.stop) \(s.points)", timeout: 3)
            _ = try shell.command("cal off", timeout: 3)
            correctionOff = true
        } else if correctionOff {
            // Left off by an earlier raw scan; a scan of the same range would not bring it back.
            _ = try shell.command("cal on", timeout: 3)
            correctionOff = false
        }
        // The stock firmware takes about 25 ms a point at most; the open firmware with `avg 16`
        // about 140 ms. A slow answer is waited for; only a dead one runs into this.
        let lines = try shell.command("scan \(s.start) \(s.stop) \(s.points) 7", timeout: 3 + Double(s.points) * 0.25)
        if lines.last == "scan: stopped" { throw VNAError.stopped }
        var sweep = Sweep(freqs: [], s11: [], s21: [], raw: raw)
        for line in lines {
            let n = line.split(separator: " ").compactMap { Double($0) }
            guard n.count == 5 else { throw VNAError.io("Unexpected reply to scan: \(line)") }
            sweep.freqs.append(n[0])
            sweep.s11.append(Complex(n[1], n[2]))
            sweep.s21.append(Complex(n[3], n[4]))
        }
        guard sweep.count == s.points else { throw VNAError.io("The scan returned \(sweep.count) of \(s.points) points") }
        return sweep
    }

    func stopScan() {
        if identity.kind.canStopScan { shell.interrupt() }
    }

    func screenshot() throws -> Screenshot {
        let (w, h) = Screenshot.size
        return Screenshot(rgb565: try shell.bytes("capture", count: w * h * 2, timeout: 30))
    }

    /// A command the stock firmware answers with nothing. The open firmware answers one it can't
    /// carry out with a line that starts with the command and a colon ("save: ...", "cal done: ...").
    @discardableResult
    private func checked(_ command: String, timeout: Double) throws -> [String] {
        let lines = try shell.command(command, timeout: timeout)
        let words = command.split(separator: " ")
        let heads = [String(words[0]) + ":", words.prefix(2).joined(separator: " ") + ":"]
        if let refusal = lines.first(where: { line in heads.contains { line.hasPrefix($0) } }) {
            // Stopped part-way by stopScan (a calibration step, from open firmware 0.4.2).
            if refusal.hasSuffix(": stopped") { throw VNAError.stopped }
            throw VNAError.refused(refusal)
        }
        return lines
    }

    func setPointAveraging(_ n: Int) throws {
        guard identity.kind.hasPointAveraging else { throw VNAError.refused("This firmware doesn't average points on the analyser") }
        guard (1...16).contains(n) else { throw VNAError.refused("Averaging on the analyser takes 1 to 16") }
        let reply = try checked("avg \(n)", timeout: 3)
        if reply.contains(where: { $0.hasPrefix("usage") }) { throw VNAError.refused(reply.joined(separator: " ")) }
    }

    func resetCalibration() throws {
        _ = try shell.command("cal reset", timeout: 3)
    }

    func takeStandard(_ standard: CalStandard) throws {
        guard let step = DeviceCal.step(standard) else { throw VNAError.refused("The analyser has no \(standard.rawValue) step") }
        // The open firmware measures the standard here (the stock one copies the last scan), up to
        // 301 points with up to 16 measurements each: about 45 s at the most.
        try checked("cal \(step)", timeout: 90)
    }

    func finishCalibration(_ range: SweepPlan.Segment) throws {
        // The analyser works the calibration out for its current sweep: make sure that is the one.
        _ = try shell.command("sweep \(range.start) \(range.stop) \(range.points)", timeout: 3)
        try checked("cal done", timeout: 10)
        _ = try shell.command("cal on", timeout: 3)
        correctionOff = false
        // The analyser's own calibration holds for this range: that is where it stays.
        home = (range.start, range.stop, range.points)
        if (range.start, range.stop, range.points) != current() { moved = true }
    }

    func recall(slot: Int) throws -> (range: SweepPlan.Segment, changed: Bool) {
        // A slot that isn't a number recalls slot 0 on this firmware: check it here.
        guard DeviceCal.slots.contains(slot) else { throw VNAError.refused("The analyser has slots 0 to 6") }
        // First the analyser's own state again (its range, its correction on), so "nothing
        // changed" means its own calibration, not a range the app happened to scan last.
        try restore()
        let before = (current(), try deviceCalibration(), try shell.command("data 2", timeout: 5))
        try checked("recall \(slot)", timeout: 5)
        let after = (current(), try deviceCalibration(), try shell.command("data 2", timeout: 5))
        let changed = after.0 != before.0 || after.1 != before.1 || after.2 != before.2
        // The analyser now holds this calibration and its range: that is where it stays.
        home = after.0
        moved = false
        return (SweepPlan.Segment(start: home.start, stop: home.stop, points: home.points), changed)
    }

    func save(slot: Int) throws {
        guard DeviceCal.slots.contains(slot) else { throw VNAError.refused("The analyser has slots 0 to 6") }
        // A slot keeps the sweep too: the analyser's own, with its correction on, not the last
        // range the app scanned.
        try restore()
        try checked("save \(slot)", timeout: 10)
    }

    /// The analyser's own sweep now.
    private func current() -> (start: Int, stop: Int, points: Int) {
        let words = ((try? shell.command("sweep", timeout: 3))?.first ?? "").split(separator: " ").compactMap { Int($0) }
        return words.count == 3 ? (words[0], words[1], words[2]) : home
    }

    func restore() throws {
        if moved {
            _ = try shell.command("sweep \(home.start) \(home.stop) \(home.points)", timeout: 3)
            moved = false
        }
        if correctionOff {
            _ = try shell.command("cal on", timeout: 3)
            correctionOff = false
        }
    }
}
