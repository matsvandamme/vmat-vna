// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/ChartMath.swift Sources/FilterAnalysis.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift Sources/CalibrationRun.swift Sources/Calibration.swift

import Foundation

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

/// A sweep of S21 values given in dB, with a phase that falls linearly (a constant delay).
func transmission(_ freqs: [Double], db: (Double) -> Double, delay: Double = 0, s11: Complex = Complex(0.05)) -> Sweep {
    Sweep(freqs: freqs, s11: freqs.map { _ in s11 },
          s21: freqs.map { f in Complex.polar(pow(10, db(f) / 20), -2 * .pi * f * delay) })
}

@main enum FilterTests {
    static func main() {
        // Group delay: a pure delay of 10 ns reads 10 ns everywhere, through phase wraps.
        let freqs = (0...200).map { 400e6 + Double($0) * 0.5e6 }
        let delayed = transmission(freqs, db: { _ in -1 }, delay: 10e-9)
        for i in [0, 1, 100, 199, 200] {
            near(Delay.group(freqs, delayed.s21, at: i), 10e-9, 1e-15, "point \(i):")
            near(Delay.group(freqs, delayed.s21, at: i, aperture: 2), 10e-9, 1e-15, "point \(i), wider:")
        }
        near(TraceKind.groupDelay.value(delayed, 50), 10, 1e-6, "the chart is in ns:")
        check(Delay.group(freqs, delayed.s21.map { _ in .zero }, at: 5).isNaN, "no phase, no delay")
        check(Delay.group([1], [Complex.one], at: 0).isNaN, "one point has no slope")
        near(Delay.wrap(3 * .pi), .pi, 1e-12)
        near(Delay.wrap(-3 * .pi / 2), .pi / 2, 1e-12)

        // A band-pass filter: the demo's three resonators at 433.9 MHz, 1.2 dB loss.
        let bp = (0...400).map { 383e6 + Double($0) * 0.25e6 }
        let filter = Sweep(freqs: bp, s11: bp.map { DemoDUT.filter.response($0).s11 }, s21: bp.map { DemoDUT.filter.response($0).s21 })
        guard let r = FilterReading.from(filter) else { check(false, "a reading"); finish("FilterTests") }
        equal(r.kind, .bandPass)
        near(r.peakFreq, 433.9e6, 0.3e6)
        near(r.insertionLoss, 1.2, 0.01)
        // Three coupled resonators with x = 22(f/f0 − f0/f) ≈ 44Δ/f0: |S21|² = 1/(1+x²)³ is
        // 3 dB down where (1+x²)³ = 2, x = 0.5098, so the width is 433.9 MHz·0.5098/22 ≈ 10.05 MHz.
        near(r.band3?.width, 433.9e6 * 0.50980 / 22, 0.05e6)
        near(r.centre, 433.9e6, 0.1e6)
        near(r.q, 22 / 0.50980, 0.2)
        check((r.band20?.width ?? 0) > (r.band6?.width ?? .infinity), "wider further down")
        equal(r.shapeOver, 40, "60 dB isn't reached inside 383 – 483 MHz:")
        check((r.shapeFactor ?? 0) > 1, "a shape factor above 1")
        near(r.ripple, 0, 1e-9, "one hump, no ripple:")
        check((r.passbandReturnLoss ?? 0) > 6, "fairly matched within 1 dB of its peak: \(r.passbandReturnLoss ?? 0)")
        check((r.delayAtPeak ?? 0) > 0, "a positive delay at the peak")
        near(FilterReading.rejection(filter, at: 383e6), -RF.db(DemoDUT.filter.response(383e6).s21) - 1.2, 0.05)

        // A passband with two humps 1 dB above the valley between them: 1 dB of ripple.
        let humps = transmission(freqs, db: { f in
            let x = (f - 450e6) / 10e6
            return abs(x) > 1.5 ? -40 : -1 - 0.5 * cos(2 * .pi * x) - (abs(x) > 1 ? 20 * (abs(x) - 1) : 0)
        })
        near(FilterReading.from(humps)?.ripple, 1.0, 0.05, "humps at −0.5, valleys at −1.5 dB:")

        // Low-pass and high-pass: one edge inside the sweep.
        let lp = transmission(freqs, db: { f in f < 450e6 ? -0.5 : -0.5 - 60 * (f - 450e6) / 50e6 })
        equal(FilterReading.from(lp)?.kind, .lowPass)
        check(FilterReading.from(lp)?.band3?.lower == nil && FilterReading.from(lp)?.band3?.upper != nil, "only the upper edge")
        check(FilterReading.from(lp)?.centre == nil && FilterReading.from(lp)?.q == nil, "no centre or Q without both edges")
        // A low-pass whose stopband ends on the noise floor: the lowest reading is somewhere in
        // the noise, far below the last one, and it is still a low-pass, not a notch.
        let noisy = transmission(freqs, db: { f in f < 420e6 ? -0.5 : max(-0.5 - 80 * (f - 420e6) / 20e6, -85 + 15 * sin(f / 1.3e6)) })
        equal(FilterReading.from(noisy)?.kind, .lowPass)
        let hp = transmission(freqs, db: { f in f > 450e6 ? -0.5 : -0.5 - 60 * (450e6 - f) / 50e6 })
        equal(FilterReading.from(hp)?.kind, .highPass)

        // Band-stop: a deep notch in the middle, both ends through.
        let notch = transmission(freqs, db: { f in -0.3 - 45 * exp(-pow((f - 450e6) / 3e6, 2)) })
        let n = FilterReading.from(notch)
        equal(n?.kind, .bandStop)
        near(n?.notchFreq, 450e6, 0.6e6)
        near(n?.notchDepth, 45, 0.5)

        // Flat: a cable, within 3 dB everywhere.
        equal(FilterReading.from(transmission(freqs, db: { _ in -2 }, delay: 5e-9))?.kind, .flat)

        // Nothing without S21, or with zeros.
        var onePort = filter
        onePort.hasS21 = false
        check(FilterReading.from(onePort) == nil, "no S21")
        check(FilterReading.from(Sweep(freqs: freqs, s11: freqs.map { _ in .zero }, s21: freqs.map { _ in .zero })) == nil, "zeros")

        // Nothing through: the analyser's leakage isn't a filter.
        let leak = transmission(freqs, db: { f in -82 + 3 * sin(f / 7e6) })
        check(FilterReading.from(leak) == nil, "leakage")
        check(FilterReading.problem(leak)?.contains("connected") == true, "and why")
        equal(FilterReading.problem(filter), nil)

        // Words for times.
        equal(Fmt.seconds(12.3e-9), "12.3 ns")
        equal(Fmt.seconds(1.45e-6), "1.45 µs")
        equal(Fmt.seconds(-2e-9), "−2.00 ns")
        equal(Fmt.seconds(.nan), "–")

        // The charts: S21 phase and delay need S21; the delay's scale ignores the noisy tail.
        check(TraceKind.groupDelay.needsS21 && TraceKind.s21Phase.needsS21, "need S21")
        let axis = ChartMath.axis(.groupDelay, values: Array(repeating: 10, count: 90) + [5000, -3000] + Array(repeating: 12, count: 8))
        check(axis.upper < 100 && axis.lower <= 0, "outliers don't set the scale: \(axis)")

        finish("FilterTests")
    }
}
