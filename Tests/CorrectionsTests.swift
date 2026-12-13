// sources: Sources/RFMath.swift Sources/Format.swift Sources/Sweep.swift Sources/Corrections.swift Sources/Analysis.swift Sources/FilterAnalysis.swift Sources/CableAnalysis.swift

import Foundation

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

@main enum CorrectionsTests {
    static func main() {
        // A load at the end of 50 cm of lossy cable (velocity factor 0.66): seen through the
        // cable it turns and shrinks; the port extension turns and grows it back.
        let freqs = (0...200).map { 100e6 + Double($0) * 10e6 }
        let tau = PortExtension.delay(length: 0.5, velocityFactor: 0.66)
        near(tau, 0.5 / (0.66 * 299_792_458), 1e-18)
        let truth = Complex(0.2, -0.1)
        let loss = 0.3  // dB one way at 1 GHz
        let seen = freqs.map { f -> Complex in
            let through = Complex.polar(pow(10, -loss * (f / 1e9).squareRoot() / 20), -2 * .pi * f * tau)
            return truth * through * through
        }
        let s21seen = freqs.map { f in Complex.polar(pow(10, -loss * (f / 1e9).squareRoot() / 20), -2 * .pi * f * tau) }
        let sweep = Sweep(freqs: freqs, s11: seen, s21: s21seen)
        let ext = PortExtension(delay: tau, lossAt1GHz: loss)
        check(ext.isOn && !PortExtension().isOn, "on and off")
        let fixed = ext.apply(sweep)
        var worst = 0.0, worst21 = 0.0
        for i in freqs.indices {
            worst = max(worst, (fixed.s11[i] - truth).magnitude)
            worst21 = max(worst21, (fixed.s21[i] - .one).magnitude)
        }
        check(worst < 1e-12, "the load as it is: \(worst)")
        check(worst21 < 1e-12, "S21 through one length: \(worst21)")
        near(ext.length(velocityFactor: 0.66), 0.5, 1e-12)
        equal(PortExtension().apply(sweep), sweep, "off leaves the sweep alone:")
        // The delay found from a short at the cable's end is what the extension needs.
        let shorted = Sweep(freqs: freqs, s11: freqs.map { f in Complex(-1) * Complex.polar(1, -4 * .pi * f * tau) }, s21: freqs.map { _ in .zero })
        near(CableReading.from(shorted, velocityFactor: 0.66).map { $0.roundTrip / 2 }, tau, tau * 1e-6)

        // Averaging: the mean of the last n, started over by other points.
        var avg = SweepAverager()
        let a = Sweep(freqs: [1, 2], s11: [Complex(0.10), Complex(0.20)], s21: [.zero, .zero])
        let b = Sweep(freqs: [1, 2], s11: [Complex(0.12), Complex(0.22)], s21: [.zero, .zero])
        equal(avg.add(a), a, "off: the sweep itself:")
        avg.count = 4
        equal(avg.add(a), a)
        near(avg.add(b).s11[0].re, 0.11, 1e-12)
        equal(avg.depth, 2)
        _ = avg.add(a); _ = avg.add(a); let five = avg.add(a)
        equal(avg.depth, 4, "never more than the count:")
        near(five.s11[0].re, 0.105, 1e-12, "three a's and one b in the last four:")
        // Something else on the port: the sweeps before aren't mixed into it.
        let open = Sweep(freqs: [1, 2], s11: [Complex(0.95), Complex(0.9)], s21: [.zero, .zero])
        equal(avg.add(open), open, "another standard starts over:")
        equal(avg.depth, 1)
        let through = Sweep(freqs: [1, 2], s11: [Complex(0.95), Complex(0.9)], s21: [Complex(0.99), Complex(0.98)])
        equal(avg.add(through), through, "a cable put on starts over too:")
        // Raw, by its own scale: the H's raw open (0.07) then its load (0.008).
        let rawOpen = Sweep(freqs: [1, 2], s11: [Complex(0.070), Complex(0.068)], s21: [.zero, .zero], raw: true)
        let rawOpen2 = Sweep(freqs: [1, 2], s11: [Complex(0.071), Complex(0.069)], s21: [.zero, .zero], raw: true)
        let rawLoad = Sweep(freqs: [1, 2], s11: [Complex(0.008), Complex(0.009)], s21: [.zero, .zero], raw: true)
        _ = avg.add(rawOpen)
        _ = avg.add(rawOpen2)
        equal(avg.depth, 2, "raw noise is averaged")
        equal(avg.add(rawLoad), rawLoad, "the raw load starts over")
        let other = Sweep(freqs: [1, 3], s11: [Complex(0.3), Complex(0.3)], s21: [.zero, .zero])
        equal(avg.add(other), other, "other points start over:")
        equal(avg.depth, 1)
        avg.count = 1
        equal(avg.depth, 1)
        avg.reset()
        equal(avg.depth, 0)
        avg.count = 4
        equal(avg.add(Sweep(freqs: [1, 2], s11: [.zero, .zero], s21: [.zero, .zero])).allZero, true, "zeros pass through, unaveraged")
        equal(avg.depth, 0)

        finish("CorrectionsTests")
    }
}
