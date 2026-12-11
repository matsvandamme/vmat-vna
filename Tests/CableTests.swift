// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/FilterAnalysis.swift Sources/CableAnalysis.swift Sources/ChartMath.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift Sources/CalibrationRun.swift Sources/Calibration.swift

import Foundation

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

@main enum CableTests {
    static func main() {
        // The inverse transform: a single tone comes out as a single bin.
        var x = [Complex](repeating: .zero, count: 16)
        x[0] = Complex(16)
        let flat = FFT.inverse(x)
        check(flat.allSatisfy { ($0 - Complex(1)).magnitude < 1e-12 }, "a constant from bin 0")
        let tone = (0..<16).map { k in Complex.polar(1, 2 * .pi * 3 * Double(k) / 16) }
        // The forward transform of a tone at bin 3, by hand: its inverse brings back the tone.
        var spectrum = [Complex](repeating: .zero, count: 16)
        spectrum[3] = Complex(16)
        let back = FFT.inverse(spectrum)
        check(zip(back, tone).allSatisfy { ($0 - $1).magnitude < 1e-12 }, "bin 3 is the tone")
        // Kaiser: symmetric, 1 in the middle, small at the ends.
        let w = FFT.kaiser(101, beta: 6)
        near(w[50], 1, 1e-12)
        near(w[0], w[100], 1e-12)
        check(w[0] < 0.02, "small at the ends: \(w[0])")
        equal(100.nextPowerOfTwo, 128)
        equal(128.nextPowerOfTwo, 128)

        // The demo's 1 m cable, open at its end, velocity factor 0.66.
        let freqs = SweepPlan.frequencies(start: 50e3, stop: 3e9, points: 1601).map(Double.init)
        let cable = Sweep(freqs: freqs, s11: freqs.map { DemoDUT.cable.response($0).s11 }, s21: freqs.map { _ in .zero })
        let r = CableReading.from(cable, velocityFactor: 0.66)
        let tau = 2 * 1.0 / (0.66 * TimeDomain.c)
        near(r?.roundTrip, tau, tau * 1e-3, "there and back:")
        near(r?.length, 1.0, 1e-3)
        near(r?.loss, 0.35 * (1.5e9 / 1e9).squareRoot(), 0.01, "the demo's loss at the middle, one way:")
        near(CableReading.velocityFactor(roundTrip: tau, length: 1), 0.66, 1e-9)
        check(CableReading.velocityFactor(roundTrip: 0, length: 1) == nil, "no delay, no factor")

        // In the time domain the open end shows at 1 m, near 0 dB less the cable's loss.
        guard let td = TimeDomain.from(cable, velocityFactor: 0.66) else { check(false, "a time-domain response"); finish("CableTests") }
        let first = td.peaks.first
        near(first?.distance, 1.0, td.resolution * 1.5, "the open end:")
        equal(td.peaks.count, 1, "one reflection, not the window's side lobes:")
        check((first?.level ?? -99) > -6 && (first?.level ?? 0) < 1, "a strong reflection: \(first?.level ?? 0)")
        near(td.range, 0.66 * TimeDomain.c / 2 / ((3e9 - 50e3) / 1600), 1e-6, "how far it sees:")
        check(td.resolution < 0.01, "fine steps after padding: \(td.resolution)")
        // Twice as far at velocity factor 1.32: the distance scales with it.
        near(TimeDomain.from(cable, velocityFactor: 1.32)?.peaks.first?.distance, 2.0, 0.02)

        // A mismatch right at the reference plane (an SWR 3 load on the port) is found at 0 m.
        let plane = Sweep(freqs: freqs, s11: freqs.map { _ in Complex(0.5) }, s21: freqs.map { _ in .zero })
        near(TimeDomain.from(plane, velocityFactor: 0.66)?.peaks.first?.distance, 0, 1e-9, "at the plane:")

        // A matched load: nothing stands out.
        let load = Sweep(freqs: freqs, s11: freqs.map { _ in Complex(0.001) }, s21: freqs.map { _ in .zero })
        check((TimeDomain.from(load, velocityFactor: 0.66)?.peaks.first?.level ?? -99) < -40, "a load reflects next to nothing")

        // Uneven points (two kept sweeps glued together) can't be transformed.
        var uneven = cable
        uneven.freqs[800] += 1e6
        check(TimeDomain.from(uneven, velocityFactor: 0.66) == nil, "uneven steps")
        check(TimeDomain.from(Sweep(freqs: Array(freqs.prefix(8)), s11: Array(cable.s11.prefix(8)), s21: []), velocityFactor: 0.66) == nil, "too few points")

        finish("CableTests")
    }
}
