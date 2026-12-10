// Limit lines: what a sweep has to stay under or over across a band, and whether it does.
// Foundation only.

import Foundation

/// A limit: "SWR below 2 from 863 to 870 MHz".
struct Limit: Codable, Equatable, Identifiable {
    enum Quantity: String, Codable, CaseIterable, Identifiable {
        case swr, s11dB, s21dB

        var id: String { rawValue }

        var title: String {
            switch self {
            case .swr: return "SWR"
            case .s11dB: return "S11"
            case .s21dB: return "S21"
            }
        }

        /// The chart quantity it is judged on, and drawn over.
        var kind: TraceKind {
            switch self {
            case .swr: return .swr
            case .s11dB: return .s11dB
            case .s21dB: return .s21dB
            }
        }

        /// The values a limit of this kind can have.
        var range: ClosedRange<Double> { self == .swr ? 1.01...50 : -120...40 }

        /// What a new limit of this kind starts at.
        var usual: (side: Side, value: Double) {
            switch self {
            case .swr: return (.below, 2)
            case .s11dB: return (.below, -10)
            case .s21dB: return (.above, -3)
            }
        }
    }

    enum Side: String, Codable, CaseIterable, Identifiable {
        case below, above

        var id: String { rawValue }
    }

    var id = UUID()
    var quantity = Quantity.swr
    var side = Side.below
    var value = 2.0
    var start: Double
    var stop: Double
    var enabled = true

    /// "SWR below 2", "S21 above −3 dB".
    var rule: String {
        let v = quantity == .swr ? Fmt.field(value, maxDecimals: 2)
                                 : Fmt.field(value, maxDecimals: 1).replacingOccurrences(of: "-", with: "−") + " dB"
        return "\(quantity.title) \(side.rawValue) \(v)"
    }

    /// "SWR below 2 from 863 MHz to 870 MHz".
    var sentence: String { "\(rule) from \(Fmt.hz(start, maxDecimals: 3)) to \(Fmt.hz(stop, maxDecimals: 3))" }
}

/// What a sweep says about one limit.
struct LimitResult: Equatable {
    enum State: Equatable {
        case pass, fail
        /// Can't be judged, and why.
        case unknown(String)
    }

    var state: State
    /// The reading nearest the limit, or furthest past it, and where it is.
    var worst: Double?
    var worstFreq: Double?
    /// How far the worst reading is inside the limit; negative when it is past it.
    var margin: Double?
}

/// All the limits together.
enum Verdict: Equatable {
    /// No limit is switched on.
    case none
    case pass, fail
    /// Nothing fails, but not every limit could be judged.
    case incomplete
}

enum LimitCheck {
    /// Judges one limit on a sweep. The readings between the limit's edges count, and the
    /// values at the edges themselves, taken between the two points around each. It passes
    /// only when the sweep covers the whole of it.
    static func check(_ limit: Limit, _ sweep: Sweep) -> LimitResult {
        if sweep.isEmpty || sweep.allZero { return LimitResult(state: .unknown("No sweep to judge")) }
        if limit.quantity.kind.needsS21, !sweep.hasS21 { return LimitResult(state: .unknown("This sweep has no S21")) }
        let (lower, upper) = (min(limit.start, limit.stop), max(limit.start, limit.stop))
        let kind = limit.quantity.kind

        var worst: Double?
        var worstFreq: Double?
        func take(_ v: Double, at f: Double) {
            guard !v.isNaN else { return }
            if let w = worst, limit.side == .below ? v <= w : v >= w { return }
            worst = v
            worstFreq = f
        }

        var values: [Double] = []
        values.reserveCapacity(sweep.count)
        for i in 0..<sweep.count {
            let v = kind.value(sweep, i)
            values.append(v)
            if sweep.freqs[i] >= lower, sweep.freqs[i] <= upper { take(v, at: sweep.freqs[i]) }
        }
        for edge in [lower, upper] where edge > sweep.start && edge < sweep.stop {
            if let v = Analysis.value(freqs: sweep.freqs, values: values, at: edge) { take(v, at: edge) }
        }

        guard let worst, let worstFreq else { return LimitResult(state: .unknown("Outside the sweep")) }
        let margin = limit.side == .below ? limit.value - worst : worst - limit.value
        let covered = sweep.start <= lower && upper <= sweep.stop
        let state: LimitResult.State = margin < 0 ? .fail : (covered ? .pass : .unknown("The sweep covers only part of it"))
        return LimitResult(state: state, worst: worst, worstFreq: worstFreq, margin: margin)
    }

    /// The limits that are switched on, taken together.
    static func verdict(_ results: [LimitResult]) -> Verdict {
        if results.isEmpty { return .none }
        if results.contains(where: { $0.state == .fail }) { return .fail }
        return results.allSatisfy { $0.state == .pass } ? .pass : .incomplete
    }

    // Kept as text in the settings, so it can be read and written by hand.

    static func encode(_ limits: [Limit]) -> String {
        (try? JSONEncoder().encode(limits)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func decode(_ text: String?) -> [Limit] {
        guard let data = text?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Limit].self, from: data)) ?? []
    }
}
