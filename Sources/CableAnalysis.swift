// What a reflection sweep says about a cable: its electrical length, its loss, and where
// along it something reflects (time domain). Foundation only.

import Foundation

enum FFT {
    /// The inverse discrete Fourier transform of `x`, whose length must be a power of two,
    /// scaled by 1/n.
    static func inverse(_ x: [Complex]) -> [Complex] {
        let n = x.count
        guard n > 1, n & (n - 1) == 0 else { return x }
        var re = x.map(\.re), im = x.map(\.im)
        // Bit-reversed order.
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let angle = 2 * Double.pi / Double(len)  // positive: the inverse transform
            let (wr, wi) = (cos(angle), sin(angle))
            var start = 0
            while start < n {
                var (cr, ci) = (1.0, 0.0)
                for k in 0..<(len / 2) {
                    let a = start + k, b = a + len / 2
                    let tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                    (cr, ci) = (cr * wr - ci * wi, cr * wi + ci * wr)
                }
                start += len
            }
            len <<= 1
        }
        let scale = 1 / Double(n)
        return (0..<n).map { Complex(re[$0] * scale, im[$0] * scale) }
    }

    /// The Kaiser window of length n, shape beta.
    static func kaiser(_ n: Int, beta: Double) -> [Double] {
        func i0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > 1e-12 * sum { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; k += 1 }
            return sum
        }
        guard n > 1 else { return [1] }
        let d = i0(beta)
        return (0..<n).map { i in
            let r = 2 * Double(i) / Double(n - 1) - 1
            return i0(beta * (1 - r * r).squareRoot()) / d
        }
    }
}

/// One place along the cable that reflects.
struct Reflection: Equatable {
    var distance: Double
    /// The time there and back, in seconds.
    var time: Double
    /// How strong it is: the impulse response there, in dB (0 dB would be a full reflection).
    var level: Double
}

/// A reflection sweep in the time domain.
struct TimeDomain: Equatable {
    /// Distance along the cable of each sample, in metres, and the response there in dB.
    var distances: [Double]
    var levels: [Double]
    /// The distance between samples, and how far the sweep can see before it repeats.
    var resolution: Double
    var range: Double
    /// The strongest reflections, strongest first.
    var peaks: [Reflection]

    static let c = 299_792_458.0

    /// Band-pass impulse response of S11: windowed, zero-padded, transformed. nil when the
    /// sweep's points aren't evenly spaced or there are too few.
    static func from(_ sweep: Sweep, velocityFactor vf: Double, beta: Double = 6, size: Int = 8192) -> TimeDomain? {
        let n = sweep.count
        guard n >= 16, vf > 0, sweep.stop > sweep.start, !sweep.allZero else { return nil }
        let df = (sweep.stop - sweep.start) / Double(n - 1)
        // Evenly spaced, to a part in a thousand (the analyser rounds to whole hertz).
        for i in 1..<n where abs(sweep.freqs[i] - sweep.freqs[i - 1] - df) > df * 1e-3 + 1 { return nil }
        let window = FFT.kaiser(n, beta: beta)
        var padded = [Complex](repeating: .zero, count: max(size, n.nextPowerOfTwo))
        for i in 0..<n { padded[i] = sweep.s11[i] * window[i] }
        let response = FFT.inverse(padded)
        // The window's own gain, so a full reflection at one place reads about 0 dB.
        let gain = window.reduce(0, +) / Double(padded.count)
        let dt = 1 / (Double(padded.count) * df)
        let metresPerSecond = c * vf / 2
        let count = padded.count
        let distances = (0..<count).map { Double($0) * dt * metresPerSecond }
        let levels = response.map { 20 * log10(max($0.magnitude / gain, 1e-12)) }
        // Only out to where the response starts to repeat.
        let seen = Int((1 / df) / dt)
        return TimeDomain(distances: distances, levels: levels, resolution: dt * metresPerSecond,
                          range: metresPerSecond / df,
                          peaks: peaks(Array(distances.prefix(seen)), Array(levels.prefix(seen)), dt: dt, apart: 4 / (Double(n) * df)))
    }

    /// Local maxima at least 6 dB above the floor and within 40 dB of the strongest (the
    /// window's side lobes are about 44 dB down), at least `apart` seconds from a stronger
    /// one; strongest first, at most five.
    private static func peaks(_ d: [Double], _ v: [Double], dt: Double, apart: Double) -> [Reflection] {
        guard v.count > 2 else { return [] }
        let floor = v.sorted()[v.count / 2]
        let strongest = v.max() ?? floor
        var found: [Reflection] = []
        // At the reference plane itself (distance 0) a reflection has nothing before it to rise from.
        if v[0] > v[1], v[0] > floor + 6, v[0] > strongest - 40 { found.append(Reflection(distance: d[0], time: 0, level: v[0])) }
        for i in 1..<(v.count - 1) where v[i] >= v[i - 1] && v[i] > v[i + 1] && v[i] > floor + 6 && v[i] > strongest - 40 {
            found.append(Reflection(distance: d[i], time: Double(i) * dt, level: v[i]))
        }
        var kept: [Reflection] = []
        for p in found.sorted(by: { $0.level > $1.level }) where !kept.contains(where: { abs($0.time - p.time) < apart }) {
            kept.append(p)
            if kept.count == 5 { break }
        }
        return kept
    }
}

/// A cable open or shorted at its far end, read from S11.
struct CableReading: Equatable {
    /// The time there and back, from the slope of the phase.
    var roundTrip: Double
    /// Its length for a velocity factor, and the one-way loss at the sweep's middle.
    var length: Double
    var loss: Double
    var lossAt: Double

    /// nil when the sweep has no reflection to read.
    static func from(_ sweep: Sweep, velocityFactor vf: Double) -> CableReading? {
        guard sweep.count >= 8, !sweep.allZero, vf > 0 else { return nil }
        // The median of the point-by-point delays: one bad step doesn't move it.
        let delays = sweep.freqs.indices.map { Delay.group(sweep.freqs, sweep.s11, at: $0, aperture: 2) }.filter(\.isFinite).sorted()
        guard delays.count >= 4 else { return nil }
        let tau = delays[delays.count / 2]
        let mid = sweep.count / 2
        return CableReading(roundTrip: tau, length: tau * TimeDomain.c * vf / 2,
                            loss: RF.returnLoss(sweep.s11[mid]) / 2, lossAt: sweep.freqs[mid])
    }

    /// The velocity factor a known length gives.
    static func velocityFactor(roundTrip: Double, length: Double) -> Double? {
        guard roundTrip > 0, length > 0 else { return nil }
        return 2 * length / (roundTrip * TimeDomain.c)
    }
}

extension Int {
    var nextPowerOfTwo: Int {
        var p = 1
        while p < self { p <<= 1 }
        return p
    }
}

/// The line's impedance against distance: the low-pass step response of S11 (time-domain
/// reflectometry in ohms). A good 50 Ω cable reads a flat 50; a 75 Ω piece steps up to 75; a
/// connector shows as a short bump, up if inductive, down if capacitive; an open end climbs, a short
/// falls to zero. Unlike the reflections (band-pass), it needs the sweep to start near 0 Hz: the
/// spectrum is taken on whole multiples of one frequency step, from DC (worked out from the lowest
/// points) up.
struct ImpedanceProfile: Equatable {
    var distances: [Double]
    var ohms: [Double]
    /// How far along it sees, and the distance between its samples, in metres.
    var range: Double
    var resolution: Double

    /// Why a sweep can't give a profile; nil when it can.
    static func problem(_ sweep: Sweep) -> String? {
        let n = sweep.count
        guard n >= 16, let first = sweep.freqs.first, let last = sweep.freqs.last, last > first else {
            return "It needs a sweep of at least 16 points."
        }
        let step = (last - first) / Double(n - 1)
        if first > 2 * step {
            return "It needs a sweep that starts near 0 Hz: from \(Fmt.hz(SweepPlan.minHz)), with steps of at least \(Fmt.hz(first / 2, maxDecimals: 3))."
        }
        return nil
    }

    static func from(_ sweep: Sweep, velocityFactor vf: Double, beta: Double = 6, size: Int = 8192) -> ImpedanceProfile? {
        guard problem(sweep) == nil, let last = sweep.freqs.last, let first = sweep.freqs.first else { return nil }
        let step = (last - first) / Double(sweep.count - 1)
        // The harmonic grid: k Δf for k = 1 … M, the top at the sweep's last frequency.
        let m = max(Int((last / step).rounded(.down)), 2)
        let df = last / Double(m)
        var h = [Complex](repeating: Complex(0), count: m + 1)
        var j = 0
        for k in 1...m {
            let f = Double(k) * df
            while j + 1 < sweep.count - 1 && sweep.freqs[j + 1] < f { j += 1 }
            let (f0, f1) = (sweep.freqs[j], sweep.freqs[min(j + 1, sweep.count - 1)])
            let t = f1 > f0 ? min(max((f - f0) / (f1 - f0), 0), 1) : 0
            h[k] = sweep.s11[j] + (sweep.s11[min(j + 1, sweep.count - 1)] - sweep.s11[j]) * t
        }
        // DC: real, from the two lowest points (a line at DC is a resistance), within ±1.
        h[0] = Complex(min(max(2 * h[1].re - h[2].re, -1), 1))
        // Half a Kaiser window: 1 at DC, falling to the top.
        let window = Array(FFT.kaiser(2 * m + 1, beta: beta)[m...])
        var size = size
        while size < 4 * (m + 1) { size *= 2 }
        var spectrum = [Complex](repeating: Complex(0), count: size)
        for k in 0...m {
            let v = h[k] * window[k]
            spectrum[k] = v
            if k > 0 { spectrum[size - k] = Complex(v.re, -v.im) }
        }
        let impulse = FFT.inverse(spectrum).map(\.re)
        // The step: the impulse response summed up; Σ over a period is the DC reflection.
        let dt = 1 / (Double(size) * df)
        let metresPerSecond = TimeDomain.c * vf / 2
        let shown = size / 2  // the second half is the first half's mirror (times before zero)
        var rho = 0.0
        var distances: [Double] = [], ohms: [Double] = []
        distances.reserveCapacity(shown)
        ohms.reserveCapacity(shown)
        for i in 0..<shown {
            rho += impulse[i]
            let r = min(max(rho, -0.999), 0.999)
            distances.append(Double(i) * dt * metresPerSecond)
            ohms.append(RF.z0 * (1 + r) / (1 - r))
        }
        return ImpedanceProfile(distances: distances, ohms: ohms, range: metresPerSecond / df / 2, resolution: metresPerSecond / last)
    }

    /// The impedance at a distance along the line (the nearest sample).
    func ohms(at d: Double) -> Double {
        guard let i = distances.firstIndex(where: { $0 >= d }) else { return ohms.last ?? .nan }
        return ohms[i]
    }
}
