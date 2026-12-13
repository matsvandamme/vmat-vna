// What is done to a sweep after calibration: moving the reference plane out along a cable
// (port extension), and averaging over sweeps. Foundation only.

import Foundation

/// The reference plane moved out to the end of a cable that sits after the calibration
/// plane: the cable's delay and loss taken out of every reading.
struct PortExtension: Codable, Equatable {
    /// The cable's one-way delay, in seconds.
    var delay = 0.0
    /// Its one-way loss at 1 GHz, in dB; elsewhere it scales with the root of the frequency,
    /// as a coaxial cable's does.
    var lossAt1GHz = 0.0

    var isOn: Bool { delay != 0 || lossAt1GHz != 0 }

    /// The one-way delay of a cable of a given length.
    static func delay(length: Double, velocityFactor vf: Double) -> Double { length / (vf * 299_792_458) }

    func length(velocityFactor vf: Double) -> Double { delay * vf * 299_792_458 }

    /// One way through the cable, undone: its phase turned back and its loss made up.
    private func undo(_ f: Double) -> Complex {
        Complex.polar(pow(10, lossAt1GHz * (max(f, 0) / 1e9).squareRoot() / 20), 2 * .pi * f * delay)
    }

    /// S11 has been through the cable twice, S21 once.
    func apply(_ sweep: Sweep) -> Sweep {
        guard isOn else { return sweep }
        var s = sweep
        for i in s.freqs.indices {
            let once = undo(s.freqs[i])
            s.s11[i] = s.s11[i] * once * once
            s.s21[i] = s.s21[i] * once
        }
        return s
    }
}

/// The mean of the last few sweeps over the same points: noise down by the root of how
/// many. A sweep over other points, or other settings, starts it over.
struct SweepAverager {
    static let choices = [1, 2, 4, 8, 16]

    var count = 1 { didSet { if count < recent.count { recent.removeFirst(recent.count - count) } } }
    private(set) var recent: [Sweep] = []

    var depth: Int { recent.count }

    mutating func reset() { recent = [] }

    /// Adds a sweep, and gives the mean of the ones kept.
    mutating func add(_ sweep: Sweep) -> Sweep {
        guard count > 1, !sweep.allZero else { recent = []; return sweep }
        if let last = recent.last, last.freqs != sweep.freqs || last.hasS21 != sweep.hasS21 || last.raw != sweep.raw || Self.changed(from: last, to: sweep) {
            recent = []
        }
        recent.append(sweep)
        if recent.count > count { recent.removeFirst(recent.count - count) }
        guard recent.count > 1 else { return sweep }
        var mean = sweep
        let k = 1 / Double(recent.count)
        for i in mean.freqs.indices {
            mean.s11[i] = recent.reduce(Complex.zero) { $0 + $1.s11[i] } * k
            mean.s21[i] = recent.reduce(Complex.zero) { $0 + $1.s21[i] } * k
        }
        return mean
    }

    /// Something else is on the port: the readings moved far more than noise moves them, so the
    /// sweeps before aren't averaged into it. Corrected, by 0.05 (the median over the points);
    /// raw, by 30 % of the reading, as raw scales differ (the H's open reads about 0.07).
    static func changed(from a: Sweep, to b: Sweep) -> Bool {
        func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        func moved(_ x: [Complex], _ y: [Complex]) -> Bool {
            let step = median(zip(x, y).map { ($1 - $0).magnitude })
            return step > (b.raw ? 0.3 * median(x.map(\.magnitude)) : 0.05)
        }
        return moved(a.s11, b.s11) || (b.hasS21 && moved(a.s21, b.s21))
    }
}
