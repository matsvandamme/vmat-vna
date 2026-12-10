// sources: Sources/RFMath.swift Sources/Format.swift Sources/Sweep.swift Sources/Analysis.swift Sources/ComponentAnalysis.swift

import Foundation

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

func gamma(_ z: Complex) -> Complex { (z - Complex(50)) / (z + Complex(50)) }

@main enum ComponentTests {
    static func main() {
        // A 10 pF capacitor with 0.5 ohm ESR at 100 MHz.
        let f = 100e6, w = 2 * Double.pi * f
        let cap = ComponentReading.from(gamma(Complex(0.5, -1 / (w * 10e-12))), at: f)
        equal(cap.kind, .capacitor)
        equal(cap.seriesElement?.kind, "C")
        near(cap.seriesElement?.value, 10e-12, 1e-15)
        near(cap.q, (1 / (w * 10e-12)) / 0.5, 1e-3)
        near(cap.phase, -90, 0.2)
        // Its parallel equivalent: Cp ≈ C for a high Q, Rp = R(1 + Q²).
        equal(cap.parallelElement?.kind, "C")
        near(cap.parallelElement?.value, 10e-12, 1e-14)
        near(cap.parallelR, 0.5 * (1 + cap.q * cap.q), 1)

        // A 100 nH inductor with 2 ohm at 50 MHz.
        let f2 = 50e6, w2 = 2 * Double.pi * f2
        let ind = ComponentReading.from(gamma(Complex(2, w2 * 100e-9)), at: f2)
        equal(ind.kind, .inductor)
        equal(ind.seriesElement?.kind, "L")
        near(ind.seriesElement?.value, 100e-9, 1e-12)
        near(ind.magnitude, (4 + w2 * 100e-9 * w2 * 100e-9).squareRoot(), 1e-6)

        // A resistor, a short and an open.
        equal(ComponentReading.from(gamma(Complex(47, 1)), at: f).kind, .resistor)
        equal(ComponentReading.from(Complex(-1), at: f).kind, .shortCircuit)
        equal(ComponentReading.from(Complex(1), at: f).kind, .openCircuit)
        equal(ComponentReading.from(gamma(Complex(5000, 16000)), at: f).kind, .openCircuit, "an open with noise on it:")
        check(ComponentReading.from(gamma(Complex(47, 1)), at: f).seriesElement != nil, "1 ohm of reactance is an element")
        check(ComponentReading.from(gamma(Complex(47, 0.2)), at: f).seriesElement == nil, "0.2 ohm isn't")

        // 10 pF in series with 1 µH resonates at 1/(2π√(LC)) = 50.3 MHz.
        let freqs = (0...200).map { 10e6 + Double($0) * 0.5e6 }
        let s11 = freqs.map { f -> Complex in
            let w = 2 * Double.pi * f
            return gamma(Complex(0.3, w * 1e-6 - 1 / (w * 10e-12)))
        }
        let srf = ComponentReading.resonances(Sweep(freqs: freqs, s11: s11, s21: freqs.map { _ in .zero }))
        equal(srf.count, 1)
        near(srf.first?.freq, 1 / (2 * .pi * (1e-6 * 10e-12).squareRoot()), 0.05e6)
        equal(srf.first?.series, true)
        near(srf.first?.ohms, 0.3, 0.01)
        check(ComponentReading.resonances(Sweep(freqs: [], s11: [], s21: [])).isEmpty, "nothing to find")

        finish("ComponentTests")
    }
}
