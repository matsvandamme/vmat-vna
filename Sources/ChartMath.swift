// What each chart plots, and the arithmetic of its axes. Foundation only.

import Foundation

/// A quantity a chart can show against frequency.
enum TraceKind: String, CaseIterable, Identifiable {
    case s11dB, swr, s21dB, phase, resistance, reactance, s21Phase, groupDelay
    /// The impedance as magnitude and angle, its Q (|X| / R), and the series inductance or
    /// capacitance its reactance is at each frequency.
    case impedance, impedancePhase, q, inductance, capacitance
    /// The admittance (Y = 1 / Z) for parts in shunt, and how much of the power gets in.
    case conductance, susceptance, mismatchLoss, powerDelivered

    var id: String { rawValue }

    /// The chart menus' groups, in order, each with its quantities.
    static let groups: [(title: String, kinds: [TraceKind])] = [
        ("Reflection", [.s11dB, .swr, .phase, .mismatchLoss, .powerDelivered]),
        ("Impedance", [.resistance, .reactance, .impedance, .impedancePhase, .q, .inductance, .capacitance]),
        ("Admittance", [.conductance, .susceptance]),
        ("Transmission", [.s21dB, .s21Phase, .groupDelay]),
    ]

    var title: String {
        switch self {
        case .s11dB: return "S11 return loss"
        case .swr: return "SWR"
        case .s21dB: return "S21 gain"
        case .phase: return "S11 phase"
        case .resistance: return "Resistance"
        case .reactance: return "Reactance"
        case .s21Phase: return "S21 phase"
        case .groupDelay: return "S21 group delay"
        case .impedance: return "Impedance |Z|"
        case .impedancePhase: return "Impedance phase"
        case .q: return "Q"
        case .inductance: return "Series inductance"
        case .capacitance: return "Series capacitance"
        case .conductance: return "Conductance"
        case .susceptance: return "Susceptance"
        case .mismatchLoss: return "Mismatch loss"
        case .powerDelivered: return "Power delivered"
        }
    }

    var unit: String {
        switch self {
        case .s11dB, .s21dB, .mismatchLoss: return "dB"
        case .swr, .q: return ""
        case .phase, .s21Phase, .impedancePhase: return "°"
        case .resistance, .reactance, .impedance: return "Ω"
        case .groupDelay: return "ns"
        case .inductance: return "nH"
        case .capacitance: return "pF"
        case .conductance, .susceptance: return "mS"
        case .powerDelivered: return "%"
        }
    }

    /// True for the charts that need S21, which a calibration without a through can't give.
    var needsS21: Bool { self == .s21dB || self == .s21Phase || self == .groupDelay }

    func value(_ sweep: Sweep, _ i: Int) -> Double {
        switch self {
        case .s11dB: return RF.db(sweep.s11[i])
        case .swr: return RF.swr(sweep.s11[i])
        case .s21dB: return RF.db(sweep.s21[i])
        case .phase: return sweep.s11[i].phase * 180 / .pi
        case .resistance: return RF.impedance(sweep.s11[i]).re
        case .reactance: return RF.impedance(sweep.s11[i]).im
        case .s21Phase: return sweep.s21[i].isZero ? .nan : sweep.s21[i].phase * 180 / .pi
        // In nanoseconds, over two points each side: one is too noisy to read.
        case .groupDelay: return Delay.group(sweep.freqs, sweep.s21, at: i, aperture: 2) * 1e9
        case .impedance: return RF.impedance(sweep.s11[i]).magnitude
        case .impedancePhase:
            let z = RF.impedance(sweep.s11[i])
            return atan2(z.im, z.re) * 180 / .pi
        case .q:
            let z = RF.impedance(sweep.s11[i])
            return z.re > 0 ? abs(z.im) / z.re : .nan
        // Where the reactance is of the other sign, nothing: a gap in the line.
        case .inductance:
            let x = RF.impedance(sweep.s11[i]).im
            return x > 0 ? x / (2 * .pi * sweep.freqs[i]) * 1e9 : .nan
        case .capacitance:
            let x = RF.impedance(sweep.s11[i]).im
            return x < 0 ? -1 / (2 * .pi * sweep.freqs[i] * x) * 1e12 : .nan
        case .conductance: return Self.admittance(sweep.s11[i]).re * 1000
        case .susceptance: return Self.admittance(sweep.s11[i]).im * 1000
        case .mismatchLoss:
            let m2 = sweep.s11[i].magnitude * sweep.s11[i].magnitude
            return m2 < 1 ? -10 * log10(1 - m2) : .nan
        case .powerDelivered:
            let m = sweep.s11[i].magnitude
            return max(0, 1 - m * m) * 100
        }
    }

    /// Y = 1 / Z in siemens, from the reflection: (1 − Γ) / (Z0 (1 + Γ)).
    static func admittance(_ g: Complex) -> Complex {
        (Complex(1) - g) / ((Complex(1) + g) * Complex(RF.z0))
    }

    /// The value as the chart's header and the pointer's read-out write it.
    func text(_ v: Double) -> String {
        switch self {
        case .s11dB, .s21dB: return Fmt.db(v, decimals: 2) + " dB"
        case .swr: return Fmt.swr(v)
        case .phase, .s21Phase: return v.isFinite ? String(format: "%.1f°", v).replacingOccurrences(of: "-", with: "−") : "–"
        case .groupDelay: return Fmt.seconds(v * 1e-9)
        case .resistance, .reactance, .impedance:
            return v.isFinite ? String(format: abs(v) >= 1000 ? "%.0f Ω" : "%.1f Ω", v).replacingOccurrences(of: "-", with: "−") : "∞"
        case .impedancePhase: return v.isFinite ? String(format: "%.1f°", v).replacingOccurrences(of: "-", with: "−") : "–"
        case .q: return v.isFinite ? String(format: v >= 100 ? "%.0f" : "%.1f", v) : "–"
        case .inductance: return v.isFinite ? String(format: v >= 100 ? "%.0f nH" : "%.2f nH", v) : "– (capacitive)"
        case .capacitance: return v.isFinite ? String(format: v >= 100 ? "%.0f pF" : "%.2f pF", v) : "– (inductive)"
        case .conductance, .susceptance:
            return v.isFinite ? String(format: abs(v) >= 100 ? "%.0f mS" : "%.2f mS", v).replacingOccurrences(of: "-", with: "−") : "–"
        case .mismatchLoss: return v.isFinite ? Fmt.db(v, decimals: 2) + " dB" : "all of it"
        case .powerDelivered: return String(format: "%.1f %%", v)
        }
    }
}

struct ChartAxis: Equatable {
    var lower: Double
    var upper: Double
    var step: Double

    var ticks: [Double] {
        guard step > 0, upper > lower else { return [] }
        let first = (lower / step).rounded(.up) * step
        return stride(from: first, through: upper + step * 1e-9, by: step).map { abs($0) < step * 1e-9 ? 0 : $0 }
    }
}

extension TraceKind {
    /// Fixed scales to choose from on a chart's menu, as (lower, upper).
    var scalePresets: [(Double, Double)] {
        switch self {
        case .s11dB: return [(-10, 0), (-20, 0), (-30, 0), (-40, 0), (-60, 0)]
        case .s21dB: return [(-3, 0), (-10, 0), (-40, 0), (-80, 0), (-100, 10)]
        case .swr: return [(1, 1.5), (1, 2), (1, 3), (1, 5), (1, 10)]
        case .phase, .s21Phase: return [(-180, 180)]
        case .resistance: return [(0, 100), (0, 200), (0, 500), (0, 1000)]
        case .reactance: return [(-50, 50), (-100, 100), (-250, 250), (-500, 500)]
        case .groupDelay: return [(0, 5), (0, 20), (0, 50), (0, 100), (0, 500)]
        case .impedance: return [(0, 100), (0, 200), (0, 500), (0, 1000)]
        case .impedancePhase: return [(-90, 90)]
        case .q: return [(0, 1), (0, 5), (0, 20), (0, 100)]
        case .inductance: return [(0, 10), (0, 50), (0, 200), (0, 1000)]
        case .capacitance: return [(0, 10), (0, 50), (0, 200), (0, 1000)]
        case .conductance: return [(0, 20), (0, 50), (0, 100), (0, 500)]
        case .susceptance: return [(-20, 20), (-50, 50), (-100, 100), (-500, 500)]
        case .mismatchLoss: return [(0, 1), (0, 3), (0, 10), (0, 20)]
        case .powerDelivered: return [(0, 100), (50, 100), (90, 100)]
        }
    }
}

enum ChartMath {
    /// A fixed scale with round steps.
    static func fixedAxis(_ lower: Double, _ upper: Double) -> ChartAxis {
        ChartAxis(lower: lower, upper: upper, step: niceStep(upper - lower, target: 5))
    }

    /// A round step that divides `span` into about `target` parts: 1, 2 or 5 times a power of ten.
    static func niceStep(_ span: Double, target: Int = 5) -> Double {
        guard span > 0, span.isFinite else { return 1 }
        let rough = span / Double(max(target, 1))
        let power = pow(10, floor(log10(rough)))
        let fraction = rough / power
        return (fraction < 1.5 ? 1 : fraction < 3.5 ? 2 : fraction < 7.5 ? 5 : 10) * power
    }

    /// The vertical axis for a chart: fixed where a fixed range reads best, fitted where it doesn't.
    static func axis(_ kind: TraceKind, values: [Double]) -> ChartAxis {
        let finite = values.filter(\.isFinite)
        let lo = finite.min() ?? 0, hi = finite.max() ?? 0
        switch kind {
        case .s11dB, .s21dB:
            // Whole tens, zero at least at the top, and room below the deepest dip.
            // Half a decibel above zero is noise on a full reflection, not a reason for more axis.
            let upper = max(0, ((hi - 0.5) / 10).rounded(.up) * 10)
            let floorAt = kind == .s11dB ? -30.0 : -60.0
            let lower = max(-120, min(floorAt, (lo / 10).rounded(.down) * 10))
            return ChartAxis(lower: lower, upper: upper, step: (upper - lower) > 60 ? 20 : 10)
        case .swr:
            // The part that matters is near 1; a mismatch runs off the top.
            if finite.isEmpty || hi <= 2 { return ChartAxis(lower: 1, upper: 2, step: 0.25) }
            if hi <= 3 { return ChartAxis(lower: 1, upper: 3, step: 0.5) }
            return ChartAxis(lower: 1, upper: 5, step: 1)
        case .phase, .s21Phase:
            return ChartAxis(lower: -180, upper: 180, step: 90)
        case .groupDelay:
            // Where S21 is tiny the delay is noise and huge: the scale follows the middle 80 %.
            let sorted = finite.sorted()
            guard sorted.count >= 2 else { return ChartAxis(lower: 0, upper: 10, step: 2) }
            let a = sorted[sorted.count / 10], b = sorted[sorted.count * 9 / 10]
            let lower = min(0, a), top = max(b + (b - lower) * 0.2, lower + 1)
            let step = niceStep(top - lower, target: 4)
            return ChartAxis(lower: (lower / step).rounded(.down) * step, upper: (top / step).rounded(.up) * step, step: step)
        case .resistance, .impedance:
            let top = min(max(hi, 100), 1000)
            let step = niceStep(top, target: 4)
            return ChartAxis(lower: 0, upper: (top / step).rounded(.up) * step, step: step)
        case .impedancePhase:
            return ChartAxis(lower: -90, upper: 90, step: 45)
        case .powerDelivered:
            return ChartAxis(lower: 0, upper: 100, step: 25)
        case .q, .inductance, .capacitance, .mismatchLoss:
            // From zero, to the top of the middle 80 %: near a resonance (R or X towards zero) these
            // run off to huge values that would flatten the rest.
            let sorted = finite.sorted()
            guard sorted.count >= 2 else { return ChartAxis(lower: 0, upper: 1, step: 0.25) }
            let b = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
            let top = max(b * 1.2, 1)
            let step = niceStep(top, target: 4)
            return ChartAxis(lower: 0, upper: (top / step).rounded(.up) * step, step: step)
        case .conductance:
            let top = min(max(hi, 20), 1000)
            let step = niceStep(top, target: 4)
            return ChartAxis(lower: 0, upper: (top / step).rounded(.up) * step, step: step)
        case .susceptance:
            let top = min(max(abs(lo), abs(hi), 20), 1000)
            let step = niceStep(2 * top, target: 4)
            let edge = (top / step).rounded(.up) * step
            return ChartAxis(lower: -edge, upper: edge, step: step)
        case .reactance:
            let top = min(max(abs(lo), abs(hi), 100), 1000)
            let step = niceStep(2 * top, target: 4)
            let edge = (top / step).rounded(.up) * step
            return ChartAxis(lower: -edge, upper: edge, step: step)
        }
    }

    /// Frequency grid lines for a plot `width` points wide: a round step, about one per 90 points.
    static func frequencyTicks(start: Double, stop: Double, width: Double) -> [Double] {
        guard stop > start else { return [] }
        let step = niceStep(stop - start, target: max(2, Int(width / 90)))
        return ChartAxis(lower: start, upper: stop, step: step).ticks
    }
}
