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
