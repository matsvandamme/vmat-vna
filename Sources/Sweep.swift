// One sweep's data, how a long sweep is split into scans the analyser accepts, and
// Touchstone files. Foundation only.

import Foundation

struct Sweep: Equatable {
    var freqs: [Double]
    var s11: [Complex]
    var s21: [Complex]
    /// True while no correction has been applied.
    var raw = false
    /// False when S21 means nothing: corrected with a calibration that has no through.
    var hasS21 = true
    var taken = Date()

    var count: Int { freqs.count }
    var isEmpty: Bool { freqs.isEmpty }
    var start: Double { freqs.first ?? 0 }
    var stop: Double { freqs.last ?? 0 }

    /// The analyser answers exact zeros outside the range of its own calibration.
    var allZero: Bool { !isEmpty && s11.allSatisfy(\.isZero) && s21.allSatisfy(\.isZero) }

    /// The point nearest a frequency.
    func index(nearest f: Double) -> Int? {
        guard !freqs.isEmpty else { return nil }
        var lo = 0, hi = freqs.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if freqs[mid] < f { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(freqs[lo - 1] - f) <= abs(freqs[lo] - f) { return lo - 1 }
        return lo
    }

    /// The point with the lowest SWR.
    var bestMatch: Int? {
        guard !isEmpty else { return nil }
        return s11.indices.min { s11[$0].magnitude < s11[$1].magnitude }
    }
}

enum SweepPlan {
    static let minHz = 50_000.0
    static let maxHz = 3_000_000_000.0
    static let minPoints = 11
    static let maxScanPoints = 301
    /// One 301-point scan takes longer than two shorter ones, so longer sweeps are stitched from these.
    static let segmentPoints = 201

    struct Segment: Equatable {
        var start: Int
        var stop: Int
        var points: Int
    }

    /// The frequencies of a sweep, in whole hertz as the analyser takes them.
    static func frequencies(start: Double, stop: Double, points: Int) -> [Int] {
        guard points > 1 else { return [Int(start.rounded())] }
        return (0..<points).map { Int((start + Double($0) * (stop - start) / Double(points - 1)).rounded()) }
    }

    /// Scans that join without overlap or gap.
    static func segments(start: Double, stop: Double, points: Int) -> [Segment] {
        let freqs = frequencies(start: start, stop: stop, points: points)
        let count = (points + segmentPoints - 1) / segmentPoints
        var plan: [Segment] = []
        var first = 0
        for k in 0..<count {
            let size = points / count + (k < points % count ? 1 : 0)
            plan.append(Segment(start: freqs[first], stop: freqs[first + size - 1], points: size))
            first += size
        }
        return plan
    }

    /// Why a sweep can't be run, or nil.
    static func problem(start: Double, stop: Double, points: Int) -> String? {
        if start < minHz || stop > maxHz { return "The analyser covers \(Fmt.hz(minHz)) to \(Fmt.hz(maxHz))" }
        if start > stop { return "The start frequency is above the stop frequency" }
        if points < minPoints { return "A sweep needs at least \(minPoints) points" }
        return nil
    }
}

enum Touchstone {
    /// Real and imaginary parts, 50 ohm. Two ports writes zeros for S12 and S22, which this
    /// analyser doesn't measure.
    static func text(_ sweep: Sweep, ports: Int) -> String {
        var lines = ["! VMAT VNA, NanoVNA-F V2" + (sweep.raw ? ", raw (uncorrected)" : "")]
        if ports == 2 { lines.append("! S12 and S22 are not measured by this analyser and are written as 0") }
        lines.append("# HZ S RI R 50")
        for i in 0..<sweep.count {
            var row = String(format: "%.0f %.9g %.9g", sweep.freqs[i], sweep.s11[i].re, sweep.s11[i].im)
            if ports == 2 { row += String(format: " %.9g %.9g 0 0 0 0", sweep.s21[i].re, sweep.s21[i].im) }
            lines.append(row)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A sweep from .s1p or .s2p text (RI, MA or DB; any frequency unit). nil if no data lines.
    static func read(_ text: String) -> Sweep? {
        var unit = 1e9, format = "MA"  // the Touchstone defaults
        var freqs: [Double] = [], s11: [Complex] = [], s21: [Complex] = []
        var twoPort = false

        func value(_ a: Double, _ b: Double) -> Complex {
            switch format {
            case "RI": return Complex(a, b)
            case "DB": return .polar(pow(10, a / 20), b * .pi / 180)
            default: return .polar(a, b * .pi / 180)
            }
        }

        for line in text.split(whereSeparator: \.isNewline) {
            let content = line.split(separator: "!", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") {
                for word in trimmed.dropFirst().uppercased().split(separator: " ") {
                    switch word {
                    case "HZ": unit = 1
                    case "KHZ": unit = 1e3
                    case "MHZ": unit = 1e6
                    case "GHZ": unit = 1e9
                    case "RI", "MA", "DB": format = String(word)
                    default: break
                    }
                }
                continue
            }
            let n = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).compactMap { Double($0) }
            guard n.count >= 3 else { continue }
            freqs.append(n[0] * unit)
            s11.append(value(n[1], n[2]))
            if n.count >= 5 {
                twoPort = true
                s21.append(value(n[3], n[4]))
            } else {
                s21.append(.zero)
            }
        }
        return freqs.isEmpty ? nil : Sweep(freqs: freqs, s11: s11, s21: s21, hasS21: twoPort)
    }
}
