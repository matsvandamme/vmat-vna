// What the app asks of an analyser, and the NanoVNA-F V2 behind its shell. Foundation only.

import Foundation

struct DeviceIdentity: Equatable {
    var model: String
    var firmware: String
    var build: String
    var serial: String

    /// For the toolbar: "NanoVNA-F V2 · 0.6.0".
    var title: String { model.replacingOccurrences(of: "_", with: " ") + " · " + firmware }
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

/// The real analyser over its serial port, or the simulated one of demo mode (Simulator.swift).
/// Called on the serial queue only.
protocol VNADevice: AnyObject {
    var identity: DeviceIdentity { get }
    func batteryVolts() throws -> Double
    /// What the analyser has measured for its own calibration, e.g. ["load", "open", "short"].
    func deviceCalibration() throws -> [String]
    /// One scan of 11 to 301 points. raw: without the analyser's own correction.
    func scan(_ segment: SweepPlan.Segment, raw: Bool) throws -> Sweep
    /// Leaves the analyser as it was found: its own sweep range, its correction on.
    func restore() throws
    /// What the analyser's screen shows.
    func screenshot() throws -> Screenshot
}

final class NanoVNAF2: VNADevice {
    static let model = "NanoVNA-F_V2"

    let identity: DeviceIdentity
    private let shell: Shell
    /// The analyser's own sweep when the app connected, put back on restore: scans leave it changed.
    private let home: (start: Int, stop: Int, points: Int)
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
        let lines = try shell.command("scan \(s.start) \(s.stop) \(s.points) 7", timeout: 3 + Double(s.points) * 0.05)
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

    func screenshot() throws -> Screenshot {
        let (w, h) = Screenshot.size
        return Screenshot(rgb565: try shell.bytes("capture", count: w * h * 2, timeout: 30))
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
