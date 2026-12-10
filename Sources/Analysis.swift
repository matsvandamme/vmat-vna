// What a sweep says as a whole: where the match is best and how wide it is, and for a
// transmission the peak and its width. Foundation only.

import Foundation

/// A stretch of frequencies. An edge is nil when the stretch runs on past that end of the
/// sweep: the real edge is somewhere outside what was measured.
struct Stretch: Equatable {
    var lower: Double?
    var upper: Double?

    var width: Double? {
        guard let lower, let upper else { return nil }
        return upper - lower
    }
}

/// A sweep read against the band an antenna is being tuned for.
struct TuneReading: Equatable {
    /// The highest SWR inside the band, and where. nil when the sweep has no point in the band.
    var worstSWR: Double?
    var worstFreq: Double?
    /// The sweep covers the whole band.
    var covered: Bool
    /// The lowest SWR in the sweep, and where the dip is: placed between points, so it moves
    /// smoothly as the antenna is trimmed.
    var dipSWR: Double
    var dipFreq: Double
    /// The lowest reading is the first or the last of the sweep: the real dip may be outside it.
    var dipAtEdge: Bool
    /// The dip's frequency less the band's centre: negative when it is below.
    var offset: Double
    var dipInBand: Bool
}

enum Analysis {
    /// The stretch around point `i` where `inside` holds, with its edges placed between
    /// points, where the values cross `threshold`. nil when point `i` itself is outside.
    static func stretch(freqs: [Double], values: [Double], around i: Int, threshold: Double,
                        inside: (Double) -> Bool) -> Stretch? {
        guard values.indices.contains(i), freqs.count == values.count, inside(values[i]) else { return nil }

        /// Where the value crosses the threshold between a point inside and its neighbour outside.
        func crossing(_ a: Int, _ b: Int) -> Double {
            let (va, vb) = (values[a], values[b])
            guard va.isFinite, vb.isFinite, va != vb else { return (freqs[a] + freqs[b]) / 2 }
            return freqs[a] + (threshold - va) / (vb - va) * (freqs[b] - freqs[a])
        }

        var lo = i
        while lo > 0, inside(values[lo - 1]) { lo -= 1 }
        var hi = i
        while hi < values.count - 1, inside(values[hi + 1]) { hi += 1 }
        return Stretch(lower: lo > 0 ? crossing(lo, lo - 1) : nil, upper: hi < values.count - 1 ? crossing(hi, hi + 1) : nil)
    }

    /// The value at a frequency, on the straight line between the two points around it.
    /// nil outside the sweep, or where a neighbour isn't a number.
    static func value(freqs: [Double], values: [Double], at f: Double) -> Double? {
        guard let first = freqs.first, let last = freqs.last, freqs.count == values.count, f >= first, f <= last else { return nil }
        var lo = 0, hi = freqs.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if freqs[mid] <= f { lo = mid } else { hi = mid }
        }
        if freqs[lo] == f || lo == hi { return values[lo].isNaN ? nil : values[lo] }
        let (a, b) = (values[lo], values[hi])
        if a.isNaN || b.isNaN { return nil }
        // Beside a reading without end (the SWR of a full reflection) there is no line to draw.
        if !a.isFinite { return a }
        if !b.isFinite { return b }
        return a + (b - a) * (f - freqs[lo]) / (freqs[hi] - freqs[lo])
    }

    /// What a sweep says about the band an antenna is being tuned for. nil for a sweep with
    /// nothing in it.
    static func tune(_ sweep: Sweep, start: Double, stop: Double) -> TuneReading? {
        guard !sweep.allZero, let best = sweep.bestMatch else { return nil }
        let (lower, upper) = (min(start, stop), max(start, stop))
        let swr = sweep.s11.map(RF.swr)

        // The highest SWR in the band: its points, and its two edges.
        var worst: (swr: Double, freq: Double)?
        func take(_ v: Double, at f: Double) {
            if !v.isNaN, v > (worst?.swr ?? -.infinity) { worst = (v, f) }
        }
        for i in swr.indices where sweep.freqs[i] >= lower && sweep.freqs[i] <= upper { take(swr[i], at: sweep.freqs[i]) }
        for edge in [lower, upper] where edge > sweep.start && edge < sweep.stop {
            if let v = value(freqs: sweep.freqs, values: swr, at: edge) { take(v, at: edge) }
        }

        // The dip, placed between points: the lowest point of the parabola through the
        // lowest reading and its two neighbours.
        var dip = sweep.freqs[best]
        let atEdge = best == 0 || best == sweep.count - 1
        if !atEdge {
            let (a, b, c) = (sweep.s11[best - 1].magnitude, sweep.s11[best].magnitude, sweep.s11[best + 1].magnitude)
            let bend = a - 2 * b + c
            if bend > 0 {
                let shift = min(max(0.5 * (a - c) / bend, -0.5), 0.5)
                dip += shift * (shift < 0 ? sweep.freqs[best] - sweep.freqs[best - 1] : sweep.freqs[best + 1] - sweep.freqs[best])
            }
        }
        return TuneReading(worstSWR: worst?.swr, worstFreq: worst?.freq,
                           covered: sweep.start <= lower && upper <= sweep.stop,
                           dipSWR: swr[best], dipFreq: dip, dipAtEdge: atEdge,
                           offset: dip - (lower + upper) / 2, dipInBand: dip >= lower && dip <= upper)
    }

    /// The stretch around the best match where the SWR stays below `limit`.
    static func matchBand(_ sweep: Sweep, below limit: Double) -> Stretch? {
        guard let best = sweep.bestMatch else { return nil }
        return stretch(freqs: sweep.freqs, values: sweep.s11.map(RF.swr), around: best, threshold: limit) { $0 < limit }
    }

    /// The point with the highest S21.
    static func peakGain(_ sweep: Sweep) -> Int? {
        guard sweep.hasS21, !sweep.isEmpty else { return nil }
        return sweep.s21.indices.max { sweep.s21[$0].magnitude < sweep.s21[$1].magnitude }
    }

    /// The stretch around the S21 peak that stays within `drop` dB of it.
    static func passband(_ sweep: Sweep, drop: Double = 3) -> Stretch? {
        guard let peak = peakGain(sweep) else { return nil }
        let gains = sweep.s21.map(RF.db)
        let threshold = gains[peak] - drop
        return stretch(freqs: sweep.freqs, values: gains, around: peak, threshold: threshold) { $0 > threshold }
    }
}
