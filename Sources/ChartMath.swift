// What each chart plots, and the arithmetic of its axes. Foundation only.

import Foundation

/// A quantity a chart can show against frequency.
enum TraceKind: String, CaseIterable, Identifiable {
    case s11dB, swr, s21dB, phase, resistance, reactance, s21Phase, groupDelay

    var id: String { rawValue }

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
        }
    }

    var unit: String {
        switch self {
        case .s11dB, .s21dB: return "dB"
        case .swr: return ""
        case .phase, .s21Phase: return "°"
        case .resistance, .reactance: return "Ω"
        case .groupDelay: return "ns"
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
        }
    }

    /// The value as the chart's header and the pointer's read-out write it.
    func text(_ v: Double) -> String {
        switch self {
        case .s11dB, .s21dB: return Fmt.db(v, decimals: 2) + " dB"
        case .swr: return Fmt.swr(v)
        case .phase, .s21Phase: return v.isFinite ? String(format: "%.1f°", v).replacingOccurrences(of: "-", with: "−") : "–"
        case .groupDelay: return Fmt.seconds(v * 1e-9)
        case .resistance, .reactance:
            return v.isFinite ? String(format: abs(v) >= 1000 ? "%.0f Ω" : "%.1f Ω", v).replacingOccurrences(of: "-", with: "−") : "∞"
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
        case .resistance:
            let top = min(max(hi, 100), 1000)
            let step = niceStep(top, target: 4)
            return ChartAxis(lower: 0, upper: (top / step).rounded(.up) * step, step: step)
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
