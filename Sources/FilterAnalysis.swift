// What a transmission sweep says about a filter: its kind, loss, bandwidths, shape, ripple
// and delay. Foundation only.

import Foundation

enum Delay {
    /// The angle `a` brought into −π…π.
    static func wrap(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 2 * .pi)
        if x > .pi { x -= 2 * .pi }
        if x <= -.pi { x += 2 * .pi }
        return x
    }

    /// The group delay at point `i`, in seconds: minus the phase's slope against angular
    /// frequency, over `aperture` points on each side (one-sided at the ends). The phase step
    /// between neighbours has to stay under half a turn, which holds when the points are
    /// close enough to follow the phase.
    static func group(_ freqs: [Double], _ values: [Complex], at i: Int, aperture: Int = 1) -> Double {
        guard values.count > 1, freqs.count == values.count, values.indices.contains(i) else { return .nan }
        let a = max(i - aperture, 0), b = min(i + aperture, values.count - 1)
        guard b > a, freqs[b] > freqs[a] else { return .nan }
        var turned = 0.0
        for k in a..<b {
            if values[k].isZero || values[k + 1].isZero { return .nan }
            turned += wrap(values[k + 1].phase - values[k].phase)
        }
        return -turned / (2 * .pi * (freqs[b] - freqs[a]))
    }
}

/// A filter, read from S21.
struct FilterReading: Equatable {
    enum Kind: String { case bandPass = "band-pass", lowPass = "low-pass", highPass = "high-pass", bandStop = "band-stop", flat }

    var kind: Kind
    /// The highest S21, where it is, and the loss there (positive dB).
    var peakFreq: Double
    var insertionLoss: Double
    /// The stretch within 3 dB of the peak, and within 6, 20, 40 and 60 dB.
    var band3: Stretch?
    var band6: Stretch?
    var band20: Stretch?
    var band40: Stretch?
    var band60: Stretch?
    /// The middle of the 3 dB band (geometric mean of its edges), and the loaded Q.
    var centre: Double?
    var q: Double?
    /// The 60 dB width over the 3 dB width, or the 40 dB one when 60 dB isn't reached.
    var shapeFactor: Double?
    var shapeOver: Int?
    /// How far S21 sags between humps inside the 3 dB band: the peak less the deepest valley
    /// that has higher readings on both sides. 0 for a passband with a single hump.
    var ripple: Double?
    /// The worst return loss within 1 dB of the peak (positive dB). (Within 3 dB it would be
    /// about 3 dB for any low-loss filter: what isn't passed at the edges is reflected.)
    var passbandReturnLoss: Double?
    /// The group delay at the peak, and its range inside the 3 dB band, in seconds.
    var delayAtPeak: Double?
    var delaySpread: Double?
    /// For a band-stop filter: the deepest S21 and where.
    var notchFreq: Double?
    var notchDepth: Double?

    /// Below this, at its best, S21 is the analyser's own leakage: nothing is connected to port 2.
    static let floor = -50.0

    /// Why a sweep can't be read as a filter, or nil when it can.
    static func problem(_ sweep: Sweep?) -> String? {
        guard let sweep, !sweep.isEmpty else { return "No sweep yet" }
        if sweep.allZero { return "Every reading is zero: the sweep is outside the analyser's own calibration" }
        if !sweep.hasS21 { return "A filter is read from S21, and the calibration in use has no through. Use one with a through, or the analyser's own." }
        if let peak = Analysis.peakGain(sweep), RF.db(sweep.s21[peak]) < floor {
            return "Less than \(Fmt.db(floor, decimals: 0)) dB comes through anywhere in the sweep: is the filter connected between port 1 and port 2?"
        }
        return nil
    }

    /// nil when `problem` gives a reason.
    static func from(_ sweep: Sweep) -> FilterReading? {
        guard problem(sweep) == nil, sweep.count >= 3, let peak = Analysis.peakGain(sweep) else { return nil }
        let gains = sweep.s21.map(RF.db)
        let top = gains[peak]
        guard top.isFinite else { return nil }

        func band(_ drop: Double) -> Stretch? {
            Analysis.stretch(freqs: sweep.freqs, values: gains, around: peak, threshold: top - drop) { $0 > top - drop }
        }
        let b3 = band(3)
        var r = FilterReading(kind: .flat, peakFreq: sweep.freqs[peak], insertionLoss: -top, band3: b3, band6: band(6),
                              band20: band(20), band40: band(40), band60: band(60))

        // The kind: which edges of the 3 dB band are inside the sweep, and for a notch, a
        // dip far below both ends.
        let low = gains.min() ?? top
        let deepest = gains.firstIndex(of: low) ?? 0
        let ends = min(gains.first ?? top, gains.last ?? top)
        switch (b3?.lower, b3?.upper) {
        case (_?, _?): r.kind = .bandPass
        case (nil, _?): r.kind = .lowPass
        case (_?, nil): r.kind = .highPass
        default: r.kind = .flat
        }
        // A notch: both ends of the sweep pass (within 3 dB of the peak) and something in
        // between is far below them. (A low- or high-pass ends in its stopband instead.)
        let bothPass = (gains.first ?? -.infinity) > top - 3 && (gains.last ?? -.infinity) > top - 3
        if r.kind != .bandPass, bothPass, ends - low > 10, deepest > 0, deepest < sweep.count - 1 {
            r.kind = .bandStop
            r.notchFreq = sweep.freqs[deepest]
            r.notchDepth = top - low
        }

        if let lower = b3?.lower, let upper = b3?.upper, lower > 0, upper > lower {
            let centre = (lower * upper).squareRoot()
            r.centre = centre
            r.q = centre / (upper - lower)
            if let w60 = r.band60?.width { r.shapeFactor = w60 / (upper - lower); r.shapeOver = 60 }
            else if let w40 = r.band40?.width { r.shapeFactor = w40 / (upper - lower); r.shapeOver = 40 }
        }

        // Inside the 3 dB band (or from the peak to the sweep's end where an edge is outside).
        let lo = b3?.lower ?? sweep.start, hi = b3?.upper ?? sweep.stop
        let inside = sweep.freqs.indices.filter { sweep.freqs[$0] >= lo && sweep.freqs[$0] <= hi }
        if inside.count >= 2 {
            let g = inside.map { gains[$0] }
            var deepest = top
            for k in 1..<max(g.count - 1, 1) where g[k] < g[k - 1] && g[k] <= g[k + 1] {
                // A valley counts when something higher lies on both sides of it.
                if (g[..<k].max() ?? -.infinity) > g[k], (g[(k + 1)...].max() ?? -.infinity) > g[k] { deepest = min(deepest, g[k]) }
            }
            r.ripple = top - deepest
            let b1 = band(1)
            let flat = inside.filter { sweep.freqs[$0] >= (b1?.lower ?? lo) && sweep.freqs[$0] <= (b1?.upper ?? hi) }
            r.passbandReturnLoss = flat.map { RF.returnLoss(sweep.s11[$0]) }.min()
            let delays = inside.map { Delay.group(sweep.freqs, sweep.s21, at: $0) }.filter(\.isFinite)
            if let dmin = delays.min(), let dmax = delays.max() { r.delaySpread = dmax - dmin }
        }
        let d = Delay.group(sweep.freqs, sweep.s21, at: peak)
        r.delayAtPeak = d.isFinite ? d : nil
        return r
    }

    /// The S21 at a frequency below the peak (positive dB: how far down it is), or nil outside the sweep.
    static func rejection(_ sweep: Sweep, at f: Double) -> Double? {
        guard let peak = Analysis.peakGain(sweep) else { return nil }
        let gains = sweep.s21.map(RF.db)
        guard let v = Analysis.value(freqs: sweep.freqs, values: gains, at: f), v.isFinite else { return nil }
        return gains[peak] - v
    }
}

extension Fmt {
    /// "12.3 ns", "1.45 µs".
    static func seconds(_ s: Double) -> String {
        guard s.isFinite else { return "–" }
        let a = abs(s)
        let (scale, unit): (Double, String) = a >= 1 ? (1, "s") : a >= 1e-3 ? (1e3, "ms") : a >= 1e-6 ? (1e6, "µs") : (1e9, "ns")
        return String(format: a * scale >= 100 ? "%.0f %@" : a * scale >= 10 ? "%.1f %@" : "%.2f %@", s * scale, unit)
            .replacingOccurrences(of: "-", with: "−")
    }
}
