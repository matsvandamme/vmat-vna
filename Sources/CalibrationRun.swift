// Making a calibration set, one standard at a time: what to connect, what was measured, and
// whether a measurement looks like the standard it is supposed to be. Foundation only.

import Foundation

/// A calibration standard, in the order they are measured.
enum CalStandard: String, CaseIterable, Identifiable {
    case open, short, load, isolation, through

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: return "Open"
        case .short: return "Short"
        case .load: return "Load"
        case .isolation: return "Isolation"
        case .through: return "Through"
        }
    }

    /// What to do before measuring it.
    var instruction: String {
        switch self {
        case .open: return "Screw the OPEN onto port 1, finger-tight."
        case .short: return "Replace it with the SHORT on port 1."
        case .load: return "Replace it with the 50 Ω LOAD on port 1."
        case .isolation: return "Leave the LOAD on port 1 and leave port 2 empty."
        case .through: return "Connect port 1 to port 2 with the through cable."
        }
    }

    /// The reading this standard is about: S21 for the last two, S11 for the others.
    var usesS21: Bool { self == .isolation || self == .through }

    /// Whether its sweeps are compared relative to the reading: the through's raw level is the
    /// analyser's own scale (the F V2's 3 to 20, the H's about 0.26), and it drifts with it.
    var relativeSpread: Bool { self == .through }
}

/// One standard, measured: the raw sweeps averaged, and how far they were apart.
struct CalMeasurement: Equatable {
    var sweep: Sweep
    /// The largest difference between two of the sweeps that were averaged, for a through as a
    /// fraction of the reading; nil for a single sweep.
    var spread: Double?

    /// The average of several raw sweeps over the same points.
    static func average(_ sweeps: [Sweep], of standard: CalStandard) -> CalMeasurement? {
        guard var mean = sweeps.first, sweeps.allSatisfy({ $0.freqs == mean.freqs }) else { return nil }
        let n = Double(sweeps.count)
        for i in mean.freqs.indices {
            mean.s11[i] = sweeps.reduce(Complex.zero) { $0 + $1.s11[i] } * (1 / n)
            mean.s21[i] = sweeps.reduce(Complex.zero) { $0 + $1.s21[i] } * (1 / n)
        }
        var spread: Double?
        if sweeps.count > 1 {
            var worst = 0.0
            for (a, b) in zip(sweeps, sweeps.dropFirst()) {
                for i in a.freqs.indices {
                    let (x, y) = standard.usesS21 ? (a.s21[i], b.s21[i]) : (a.s11[i], b.s11[i])
                    let level = standard.relativeSpread ? max(x.magnitude, y.magnitude) : 1
                    if level > 0 { worst = max(worst, (x - y).magnitude / level) }
                }
            }
            spread = worst
        }
        return CalMeasurement(sweep: mean, spread: spread)
    }
}

struct CalibrationRun {
    var name = ""
    var start = SweepPlan.minHz
    var stop = SweepPlan.maxHz
    var points = 1001
    var withThrough = false
    /// The analyser the standards are measured on (the connected one when the run begins).
    var analyser = SweepPlan.analyser
    /// Whose firmware measured it, where that matters (DeviceIdentity.rawFamily).
    var firmware: String?
    /// Made in the analyser, as its own calibration, rather than kept on this Mac. The
    /// analyser has no isolation step.
    var onDevice = false
    private(set) var measurements: [CalStandard: CalMeasurement] = [:]

    /// Made in the analyser, whose firmware has an isolation step (DeviceIdentity.hasDeviceIsolation).
    var deviceIsolation = false

    var steps: [CalStandard] {
        guard withThrough else { return [.open, .short, .load] }
        return onDevice && !deviceIsolation ? [.open, .short, .load, .through] : CalStandard.allCases
    }
    /// The standard to measure now: the first one not measured yet.
    var next: CalStandard? { steps.first { measurements[$0] == nil } }
    var complete: Bool { next == nil }

    mutating func record(_ measurement: CalMeasurement, for standard: CalStandard) {
        measurements[standard] = measurement
    }

    /// Forgets a standard and the ones after it, to measure them again.
    mutating func redo(from standard: CalStandard) {
        guard let i = steps.firstIndex(of: standard) else { return }
        for s in steps[i...] { measurements[s] = nil }
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// How far a standard's sweeps may differ, raw, and still be taken as settled. The H's raw
    /// readings are about a tenth of the F V2's: an open about 0.07, a through about 0.26. A
    /// through's is a fraction of its reading: the F V2's sweeps of one differ by 2 to 5 % from one
    /// to the next (firmware/bench/2026-12-12-compare), the H's by under 2 %.
    func spreadLimit(for standard: CalStandard) -> Double {
        if standard.relativeSpread { return analyser == .h ? 0.04 : 0.08 }
        return analyser == .h ? (standard.usesS21 ? 0.01 : 0.005) : (standard.usesS21 ? 0.05 : 0.1)
    }

    /// A measurement's spread as the person reads it: a through's in per cent.
    static func spreadText(_ spread: Double, of standard: CalStandard) -> String {
        standard.relativeSpread ? String(format: "%.1f %%", spread * 100) : String(format: "%.3f", spread)
    }

    /// A reason to doubt the measurement of a standard, or nil. These are questions, not
    /// refusals: an unusual setup can give unusual raw readings.
    func doubt(about standard: CalStandard) -> String? {
        guard let m = measurements[standard] else { return nil }
        if let spread = m.spread, spread > spreadLimit(for: standard) {
            return "The sweeps of this standard differ by up to \(Self.spreadText(spread, of: standard)). Check that the connector is tight, then measure again."
        }
        let s = m.sweep
        switch standard {
        case .open:
            // Raw, the F V2's open reflects most of what it sends; the H's about 0.06 to 0.08,
            // against 0.01 for a load.
            if Self.median(s.s11.map(\.magnitude)) < (analyser == .h ? 0.03 : 0.3) {
                return "Very little is reflected. Is the OPEN on port 1, with nothing else connected?"
            }
        case .short:
            guard let open = measurements[.open]?.sweep, open.count == s.count else { return nil }
            // A short reflects like an open with the sign turned round.
            let ratios = s.s11.indices.compactMap { open.s11[$0].isZero ? nil : s.s11[$0] / open.s11[$0] }
            if Self.median(ratios.map { abs($0.phase) }) < 2 * .pi / 3 { return "This reads much like the open did. Is the SHORT on port 1?" }
        case .load:
            guard let open = measurements[.open]?.sweep else { return nil }
            if Self.median(s.s11.map(\.magnitude)) > 0.3 * Self.median(open.s11.map(\.magnitude)) {
                return "This reflects a lot for a load. Is the LOAD on port 1?"
            }
        case .isolation:
            if Self.median(s.s21.map(\.magnitude)) > 0.05 { return "A lot arrives at port 2 for nothing being connected to it. Is port 2 empty?" }
        case .through:
            let floor = measurements[.isolation].map { Self.median($0.sweep.s21.map(\.magnitude)) } ?? 0
            if Self.median(s.s21.map(\.magnitude)) < max(10 * floor, 0.05) {
                return "Hardly more arrives at port 2 than with nothing connected. Is the cable between port 1 and port 2?"
            }
        }
        return nil
    }

    /// The finished set.
    func build(created: String) throws -> CalibrationSet {
        guard let open = measurements[.open]?.sweep, let short = measurements[.short]?.sweep, let load = measurements[.load]?.sweep,
              open.freqs == short.freqs, open.freqs == load.freqs else {
            throw CalError.file("The open, the short and the load have to be measured over the same points")
        }
        var set = CalibrationSet(name: name.trimmingCharacters(in: .whitespaces), created: created, freqs: open.freqs,
                                 open: open.s11, short: short.s11, load: load.s11)
        set.analyser = analyser
        set.firmware = firmware
        if withThrough {
            guard let through = measurements[.through]?.sweep, through.freqs == open.freqs else {
                throw CalError.file("The through has to be measured over the same points")
            }
            set.through = through.s21
            set.isolation = measurements[.isolation]?.sweep.s21
        }
        _ = try set.terms()  // fails here, not at the first sweep, if the standards can't be told apart
        return set
    }

    /// Why a name can't be used, or nil.
    static func nameProblem(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Give the calibration a name" }
        if n.hasPrefix(".") || n.contains("/") || n.contains(":") { return "A name can't start with a dot or contain a slash or a colon" }
        if n.count > 60 { return "That name is too long" }
        return nil
    }
}
