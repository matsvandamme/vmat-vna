// What the app asks of an analyser, and the two it drives behind their shells: the SYSJOINT
// NanoVNA-F V2 and the NanoVNA-H. Foundation only.

import Foundation

struct DeviceIdentity: Equatable {
    var model: String
    var firmware: String
    var build: String
    var serial: String
    /// Whose firmware, where that changes the raw readings a calibration set is made of: on the
    /// NanoVNA-H, hugen79's and DiSlord's scale them differently. nil on the F V2, whose stock and
    /// open firmwares read the same raw values (to about 1 %).
    var rawFamily: String? = nil

    var analyser: AnalyserModel { AnalyserModel(rawValue: model) ?? .f2 }

    /// For the toolbar: "NanoVNA-F V2 · 0.6.0".
    var title: String { analyser.title + " · " + firmware }

    var kind: FirmwareKind { FirmwareKind(version: firmware) }

    /// Why the analyser can't make its own calibration, or keep it in a slot; nil when it can.
    func deviceCalibrationProblem(slot: Int?) -> String? {
        if analyser == .h, kind.hOpenImage == nil, slot == nil {
            return "On the NanoVNA-H the analyser's own calibration goes in a slot: its firmware works the calibration out again from the slot whenever the range changes."
        }
        return kind.deviceCalibrationProblem(slot: slot)
    }

    /// The analyser's own calibration has an isolation step (`cal isoln`): the open firmware from
    /// image 3 and both of the H's firmwares do; SYSJOINT's stock firmware has none.
    var hasDeviceIsolation: Bool { analyser == .h || (kind.isOpen && kind.hasOwnCalibration) }

    /// The points the analyser's own calibration takes for a sweep of this many: the H's always
    /// covers its 101.
    func deviceCalibrationPoints(_ points: Int) -> Int {
        analyser == .h ? analyser.maxScanPoints : min(points, analyser.maxScanPoints)
    }
}

/// What the analyser's firmware can do, read from its version: the stock firmware ("0.6.0"), or the
/// open firmware ("open-0.4.0-i4", image 4), whose images add abilities one by one. The NanoVNA-H's
/// open firmware ("open-h-0.1.0-i3", firmware/src/h) is a firmware of its own: none of the F V2's
/// open-firmware abilities, its calibration from image 3, its slots from image 4.
struct FirmwareKind: Equatable {
    /// The open firmware's image number, or nil for the stock firmware (and the H's).
    let openImage: Int?
    /// The open firmware's version numbers, e.g. [0, 4, 1]; empty for the stock firmware.
    let openVersion: [Int]
    /// The H's open firmware's image number, or nil.
    let hOpenImage: Int?

    init(version: String) {
        if version.hasPrefix("open-h-") {
            openImage = nil
            openVersion = []
            hOpenImage = version.range(of: "-i", options: .backwards).flatMap { Int(version[$0.upperBound...]) }
        } else if version.hasPrefix("open-"), let i = version.range(of: "-i", options: .backwards),
           let n = Int(version[i.upperBound...]) {
            openImage = n
            openVersion = version[version.index(version.startIndex, offsetBy: 5)..<i.lowerBound].split(separator: ".").compactMap { Int($0) }
            hOpenImage = nil
        } else {
            openImage = nil
            openVersion = []
            hOpenImage = nil
        }
    }

    var isOpen: Bool { openImage != nil }
    /// The analyser's own calibration: the stock firmware, and the open firmware from image 3 (the
    /// H's too).
    var hasOwnCalibration: Bool { (hOpenImage ?? openImage).map { $0 >= 3 } ?? true }
    /// Save slots for it: the stock firmware, and the open firmware from image 4 (the H's too).
    var hasSlots: Bool { (hOpenImage ?? openImage).map { $0 >= 4 } ?? true }
    /// Each point measured several times and averaged on the analyser (`avg`): the open firmware
    /// from image 3, the H's from image 2.
    var hasPointAveraging: Bool { (openImage ?? 0) >= 3 || (hOpenImage ?? 0) >= 2 }
    static let pointAveragingChoices = [1, 2, 4, 8, 16]
    /// A scan stops part-way on a Ctrl-C: the open firmware from 0.4.1. The stock firmware
    /// finishes every scan it starts.
    var canStopScan: Bool { isOpen && !openVersion.lexicographicallyPrecedes([0, 4, 1]) }
    /// A new firmware over USB, no button (`update` and `restart`): the open firmware from 0.5.1,
    /// image 5. The others take one from the analyser's drive in update mode.
    var canUpdateOverUSB: Bool { (openImage ?? 0) >= 5 && !openVersion.lexicographicallyPrecedes([0, 5, 1]) }
    /// Sweeps saved as files on the analyser's drive, listed, fetched and deleted over USB
    /// (`files`, `file read`, `file delete`): the open firmware from 0.5.3.
    var hasFiles: Bool { (openImage ?? 0) >= 5 && !openVersion.lexicographicallyPrecedes([0, 5, 3]) }

    /// Why this firmware can't make the analyser's own calibration, or keep it in a slot; nil
    /// when it can. The open firmware's image 2 has no calibration, image 3 no slots.
    func deviceCalibrationProblem(slot: Int?) -> String? {
        let image = hOpenImage.map { "the H's open image \($0)" } ?? "open image \(openImage ?? 0)"
        if !hasOwnCalibration {
            return "This firmware (\(image)) has no calibration of its own: choose “Kept on this Mac”."
        }
        if slot != nil, !hasSlots {
            return "This firmware (\(image)) has no save slots: choose “No slot”. Its calibration stays until the analyser is switched off."
        }
        return nil
    }
}

/// A firmware for the analyser (an update.bin), checked as the open firmware and vna.py check it
/// before anything is written: the size the bootloader takes, the stack pointer in RAM, the start
/// inside the image.
enum FirmwareFile {
    /// The largest update.bin the bootloader takes.
    static let maxSize = 229_376
    /// What the analyser acknowledges at a time: its receive buffer holds 512 bytes.
    static let piece = 256

    static func problem(_ data: [UInt8]) -> String? {
        guard (1024...maxSize).contains(data.count) else {
            return "\(data.count) bytes: a firmware for this analyser is 1 KB to \(maxSize) bytes"
        }
        func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(data[at + $1]) << (8 * $1) } }
        let sp = word(0), pc = word(4)
        if !(0x2000_0400...0x2001_0000).contains(sp) { return "Not a firmware for this analyser: its stack isn't in RAM" }
        if pc & 1 == 0 || pc < 0x0801_0000 || pc >= 0x0801_0000 + UInt32(data.count) {
            return "Not a firmware for this analyser: its start isn't inside it"
        }
        return nil
    }

    /// The open firmware's version inside the file ("open-0.5.1-i5"), or nil (the stock firmware's
    /// doesn't carry one this can find).
    static func version(in data: [UInt8]) -> String? {
        let head = Array("open-".utf8)
        var i = 0
        while i + head.count < data.count {
            if data[i] == head[0], Array(data[i..<(i + head.count)]) == head {
                var j = i + head.count
                while j < data.count, j - i < 24, data[j] >= 0x2D, data[j] <= 0x7A, data[j] != 0x2F { j += 1 }
                let text = String(decoding: data[i..<j], as: UTF8.self)
                if FirmwareKind(version: text).isOpen { return text }
            }
            i += 1
        }
        return nil
    }
}

/// A file on the analyser's drive: a sweep it saved (SWEEP001.S1P), or anything else in its root.
struct AnalyserFile: Equatable, Identifiable {
    var name: String
    var size: Int
    var id: String { name }
    var isSweep: Bool { name.hasSuffix(".S1P") || name.hasSuffix(".S2P") }
}

/// The analyser's own screen: 16-bit pixels (5 bits red, 6 green, 5 blue), row by row; the low
/// byte first from the F V2, the high byte first from the H.
struct Screenshot {
    /// The connected analyser's (the last one's when none is).
    static var size: (width: Int, height: Int) { (SweepPlan.analyser.screen.width, SweepPlan.analyser.screen.height) }

    var width = Screenshot.size.width
    var height = Screenshot.size.height
    var highByteFirst = false
    var rgb565: [UInt8]

    /// Three bytes a pixel: red, green, blue.
    var rgb: [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(width * height * 3)
        let (lo, hi) = highByteFirst ? (1, 0) : (0, 1)
        for i in stride(from: 0, to: rgb565.count - 1, by: 2) {
            let v = Int(rgb565[i + lo]) | Int(rgb565[i + hi]) << 8
            out.append(UInt8((v >> 11) * 255 / 31))
            out.append(UInt8(((v >> 5) & 63) * 255 / 63))
            out.append(UInt8((v & 31) * 255 / 31))
        }
        return out
    }
}

/// The analyser's own calibration and its save slots (docs/device-protocol.md): seven on the F V2,
/// five on the H.
enum DeviceCal {
    static var slots: ClosedRange<Int> { SweepPlan.analyser.slots }
    /// Its arrays hold one scan: at most this many points.
    static var maxPoints: Int { SweepPlan.maxScanPoints }

    /// The word the analyser's `cal` command takes for a standard; nil for one it has no step for.
    static func step(_ standard: CalStandard) -> String? {
        switch standard {
        case .open: return "open"
        case .short: return "short"
        case .load: return "load"
        case .through: return "thru"
        case .isolation: return "isoln"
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
    /// Nothing more to scan for now: an analyser that a scan stopped sweeping by itself (the H)
    /// goes back to its own sweeping.
    func idle() throws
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

    /// Writes a new firmware as update.bin on the analyser's drive, where the firmware can
    /// (FirmwareKind.canUpdateOverUSB); progress from 0 to 1 as it goes. Nothing is installed yet.
    func updateFirmware(_ data: [UInt8], progress: (Double) -> Void) throws
    /// Starts the analyser again through its bootloader, which installs update.bin. The port goes
    /// away; the connection is finished.
    func restart() throws
    /// The NanoVNA-H: restarts into the chip's DFU loader (`reset dfu`), where dfu-util writes
    /// its flash (HFirmware.swift). The port goes away; the connection is finished.
    func enterDFU() throws

    /// The files in the root of the analyser's drive, and the bytes saved sweeps can still take
    /// (FirmwareKind.hasFiles); one's bytes; deleting one the analyser wrote.
    func listFiles() throws -> (files: [AnalyserFile], free: Int)
    func readFile(_ file: AnalyserFile) throws -> [UInt8]
    func deleteFile(_ name: String) throws
}

extension VNADevice {
    func idle() throws {}
    func updateFirmware(_ data: [UInt8], progress: (Double) -> Void) throws {
        throw VNAError.refused("This analyser can't take a firmware over USB")
    }
    func restart() throws { throw VNAError.refused("This analyser can't be restarted from here") }
    func enterDFU() throws { throw VNAError.refused("Only the NanoVNA-H goes into DFU mode from here") }
    func listFiles() throws -> (files: [AnalyserFile], free: Int) { throw VNAError.refused("This analyser keeps no files") }
    func readFile(_ file: AnalyserFile) throws -> [UInt8] { throw VNAError.refused("This analyser keeps no files") }
    func deleteFile(_ name: String) throws { throw VNAError.refused("This analyser keeps no files") }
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
        let most = AnalyserModel.f2.maxScanPoints
        guard (SweepPlan.minPoints...most).contains(s.points) else {
            throw VNAError.refused("A scan takes \(SweepPlan.minPoints) to \(most) points")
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
        let (w, h, _) = AnalyserModel.f2.screen
        return Screenshot(width: w, height: h, rgb565: try shell.bytes("capture", count: w * h * 2, timeout: 30))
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
        guard let step = DeviceCal.step(standard), standard != .isolation || identity.hasDeviceIsolation else {
            throw VNAError.refused("This firmware's own calibration has no \(standard.rawValue) step")
        }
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
        guard AnalyserModel.f2.slots.contains(slot) else { throw VNAError.refused(AnalyserModel.f2.slotsText) }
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
        guard AnalyserModel.f2.slots.contains(slot) else { throw VNAError.refused(AnalyserModel.f2.slotsText) }
        // A slot keeps the sweep too: the analyser's own, with its correction on, not the last
        // range the app scanned.
        try restore()
        try checked("save \(slot)", timeout: 10)
    }

    func updateFirmware(_ data: [UInt8], progress: (Double) -> Void) throws {
        if let problem = FirmwareFile.problem(data) { throw VNAError.refused(problem) }
        guard identity.kind.canUpdateOverUSB else {
            throw VNAError.refused("This firmware can't take an update over USB: use the analyser's drive (the middle button)")
        }
        try restore()  // before: afterwards the analyser restarts
        // docs/device-protocol.md: "ready", then each piece answered with "ok" before the next.
        let crc = String(CRC32.of(data), radix: 16)
        try shell.send(Array("update \(data.count) \(crc)\r".utf8))
        func refused(_ reply: String) throws -> Never {
            try? shell.skipToPrompt(timeout: 3)
            throw VNAError.refused(reply.hasPrefix("update: ") ? String(reply.dropFirst(8)) : reply)
        }
        do {
            _ = try shell.line(timeout: 3)  // the echo
            let ready = try shell.line(timeout: 5)
            if ready != "ready" { try refused(ready) }
            var done = 0
            while done < data.count {
                let n = min(FirmwareFile.piece, data.count - done)
                try shell.send(Array(data[done..<(done + n)]))
                // A piece can wait for a 4 KB block's erase and write.
                let reply = try shell.line(timeout: 10)
                if reply != "ok" { try refused(reply) }
                done += n
                progress(Double(done) / Double(data.count))
            }
            let end = try shell.line(timeout: 20)
            try? shell.skipToPrompt(timeout: 3)
            if !end.hasPrefix("update: written") { try refused(end) }
        } catch let error as VNAError {
            // A timeout leaves half a reply behind: the next command must start at a prompt.
            if case .timeout = error { try? shell.skipToPrompt(timeout: 4) }
            throw error
        }
    }

    func restart() throws {
        guard identity.kind.canUpdateOverUSB else { throw VNAError.refused("This firmware has no restart command") }
        try restore()
        try shell.send(Array("restart\r".utf8))
    }

    func listFiles() throws -> (files: [AnalyserFile], free: Int) {
        guard identity.kind.hasFiles else { throw VNAError.refused("This firmware keeps no files the app can reach (the open firmware does, from 0.5.3)") }
        var files: [AnalyserFile] = []
        var free = 0
        for line in try checked("files", timeout: 5) {
            let words = line.split(separator: " ")
            guard words.count == 2, let n = Int(words[1]) else { throw VNAError.io("Unexpected reply to files: \(line)") }
            if words[0] == "free" { free = n } else { files.append(AnalyserFile(name: String(words[0]), size: n)) }
        }
        return (files, free)
    }

    func readFile(_ file: AnalyserFile) throws -> [UInt8] {
        guard identity.kind.hasFiles else { throw VNAError.refused("This firmware keeps no files the app can reach") }
        // The bytes, exactly as many as `files` said, framed as `capture`: about 20 KB a second.
        return try shell.bytes("file read \(file.name)", count: file.size, timeout: 5 + Double(file.size) / 10_000)
    }

    func deleteFile(_ name: String) throws {
        guard identity.kind.hasFiles else { throw VNAError.refused("This firmware keeps no files the app can reach") }
        try checked("file delete \(name)", timeout: 10)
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

/// CRC-32 as zlib's (and the open firmware's storage_crc32).
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func of(_ data: [UInt8]) -> UInt32 {
        ~data.reduce(~UInt32(0)) { c, b in table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    }
}
