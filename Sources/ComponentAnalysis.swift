// What a reflection says about a component on port 1: its impedance as series and as
// parallel equivalents, its Q, and where it resonates. Foundation only.

import Foundation

struct ComponentReading: Equatable {
    enum Kind: String { case resistor, capacitor, inductor, shortCircuit = "short circuit", openCircuit = "open circuit" }

    var freq: Double
    var z: Complex
    /// The series equivalent: R, and L or C ("L"/"C", henry/farad); nil below half an ohm.
    var seriesElement: (kind: String, value: Double)?
    /// The parallel equivalent: Rp, and L or C across it.
    var parallelR: Double
    var parallelElement: (kind: String, value: Double)?
    /// |X| / R; infinite for a pure reactance.
    var q: Double
    var kind: Kind

    var magnitude: Double { z.magnitude }
    /// Degrees.
    var phase: Double { atan2(z.im, z.re) * 180 / .pi }

    static func == (a: ComponentReading, b: ComponentReading) -> Bool {
        a.freq == b.freq && a.z == b.z && a.parallelR == b.parallelR && a.q == b.q && a.kind == b.kind
            && a.seriesElement?.kind == b.seriesElement?.kind && a.seriesElement?.value == b.seriesElement?.value
            && a.parallelElement?.kind == b.parallelElement?.kind && a.parallelElement?.value == b.parallelElement?.value
    }

    static let openAbove = 2000.0

    static func from(_ s11: Complex, at f: Double) -> ComponentReading {
        let z = RF.impedance(s11)
        let series = RF.seriesElement(reactance: z.im, at: f)
        var rp = Double.infinity
        var parallel: (kind: String, value: Double)?
        if z.re.isFinite, z.im.isFinite, !(z.re == 0 && z.im == 0) {
            let y = Complex.one / z
            rp = y.re > 0 ? 1 / y.re : .infinity
            if y.im != 0 { parallel = RF.seriesElement(reactance: -1 / y.im, at: f) }
        }
        let q = z.re > 0 ? abs(z.im) / z.re : .infinity
        let kind: Kind
        // Above 2 kΩ (40 × 50 Ω) a 50 Ω analyser can't tell an open from a large impedance.
        if !z.re.isFinite || z.magnitude > openAbove { kind = .openCircuit }
        else if z.magnitude < 0.5 { kind = .shortCircuit }
        else if abs(z.im) < 0.1 * max(z.re, 0) { kind = .resistor }
        else { kind = z.im < 0 ? .capacitor : .inductor }
        return ComponentReading(freq: f, z: z, seriesElement: series, parallelR: rp, parallelElement: parallel, q: q, kind: kind)
    }

    /// Where the reactance crosses zero in a sweep: self-resonances, placed between points.
    /// `series` is true where X goes from negative to positive (|Z| has a minimum there).
    static func resonances(_ sweep: Sweep) -> [(freq: Double, series: Bool, ohms: Double)] {
        guard sweep.count > 1, !sweep.allZero else { return [] }
        let z = sweep.s11.map(RF.impedance)
        var out: [(freq: Double, series: Bool, ohms: Double)] = []
        for i in 1..<sweep.count {
            let (a, b) = (z[i - 1].im, z[i].im)
            guard a.isFinite, b.isFinite, a != b, (a < 0) != (b < 0) || a == 0 else { continue }
            // Through infinity (a parallel resonance seen as +j∞ to −j∞) the sign change has
            // huge values on both sides; through zero it has small ones.
            let t = a / (a - b)
            let f = sweep.freqs[i - 1] + t * (sweep.freqs[i] - sweep.freqs[i - 1])
            // At a series resonance R is about where X crosses; at a parallel one |Z| peaks
            // between the points, and the larger R of the two is the nearer guess.
            let r = a < 0 ? z[i - 1].re + t * (z[i].re - z[i - 1].re) : max(z[i - 1].re, z[i].re)
            out.append((f, a < 0, r))
        }
        return out
    }
}
