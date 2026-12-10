// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/ChartMath.swift Sources/FilterAnalysis.swift

import Foundation

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

/// A reflection with a given SWR.
func reflection(swr: Double) -> Complex { Complex((swr - 1) / (swr + 1)) }

@main enum AnalysisTests {
    static func main() {
        // A dip with its lowest SWR in the middle: 3, 2.5, 1.5, 1.1, 1.5, 2.5, 3 at 100 … 160 MHz.
        let freqs = (0...6).map { 100e6 + Double($0) * 10e6 }
        let swrs = [3, 2.5, 1.5, 1.1, 1.5, 2.5, 3.0]
        let dip = Sweep(freqs: freqs, s11: swrs.map(reflection(swr:)), s21: freqs.map { _ in .zero }, hasS21: false)
        equal(dip.bestMatch, 3)

        // SWR below 2: the edges are between the points, where the line crosses 2.
        let two = Analysis.matchBand(dip, below: 2)
        near(two?.lower, 115e6, 1, "halfway between 2.5 at 110 and 1.5 at 120:")
        near(two?.upper, 145e6, 1)
        near(two?.width, 30e6, 1)
        // Below 1.2: only the middle point, with edges a quarter of the way to its neighbours.
        let tight = Analysis.matchBand(dip, below: 1.2)
        near(tight?.lower, 127.5e6, 1)
        near(tight?.upper, 132.5e6, 1)
        // Below 1.05: nowhere.
        check(Analysis.matchBand(dip, below: 1.05) == nil, "nowhere below 1.05")
        // Below 5: everywhere, so neither edge is inside the sweep.
        equal(Analysis.matchBand(dip, below: 5), Stretch(lower: nil, upper: nil))

        // A match at the start of the sweep: the lower edge is somewhere before it.
        let edge = Sweep(freqs: freqs, s11: [1.2, 1.4, 1.8, 2.4, 3, 4, 5].map(reflection(swr:)), s21: freqs.map { _ in .zero })
        let open = Analysis.matchBand(edge, below: 2)
        check(open?.lower == nil, "the band starts before the sweep")
        near(open?.upper, 120e6 + 10e6 * (2 - 1.8) / (2.4 - 1.8), 1)
        check(open?.width == nil, "so its width isn't known")

        // Only the stretch around the best match counts, not a second dip elsewhere.
        let twoDips = Sweep(freqs: freqs, s11: [1.6, 3, 3, 1.1, 3, 3, 1.6].map(reflection(swr:)), s21: freqs.map { _ in .zero })
        let middle = Analysis.matchBand(twoDips, below: 2)
        check((middle?.lower ?? 0) > 120e6 && (middle?.upper ?? 0) < 140e6, "the dip around the best match only")

        // Words for it: the stretch, and a note for the line under it.
        equal(Fmt.stretch(two).text, "115 – 145 MHz")
        equal(Fmt.stretch(two).note, "30 MHz wide")
        equal(Fmt.stretch(Stretch(lower: 431.913e6, upper: 435.886e6)).text, "431.913 – 435.886 MHz")
        equal(Fmt.stretch(Stretch(lower: 431.913e6, upper: 435.886e6)).note, "3.973 MHz wide")
        equal(Fmt.stretch(Stretch(lower: 950e6, upper: 1.2e9)).text, "0.95 – 1.2 GHz", "one unit for both ends:")
        equal(Fmt.stretch(nil).text, "nowhere in this sweep")
        equal(Fmt.stretch(nil).note, nil)
        equal(Fmt.stretch(Stretch(lower: nil, upper: nil)).text, "the whole sweep")
        equal(Fmt.stretch(Stretch(lower: 852.3e6, upper: nil)).text, "from 852.3 MHz")
        equal(Fmt.stretch(Stretch(lower: 852.3e6, upper: nil)).note, "on past the end of the sweep")
        equal(Fmt.stretch(Stretch(lower: nil, upper: 884.1e6)).text, "up to 884.1 MHz")
        equal(Fmt.stretch(Stretch(lower: nil, upper: 884.1e6)).note, "from before the start of the sweep")

        // A transmission: the peak and the stretch within 3 dB of it.
        let gains = [-30.0, -10, -5, -1, -5, -10, -30]
        let pass = Sweep(freqs: freqs, s11: freqs.map { _ in .zero }, s21: gains.map { Complex(pow(10, $0 / 20)) })
        equal(Analysis.peakGain(pass), 3)
        let band = Analysis.passband(pass)
        // 3 dB under the -1 dB peak is -4 dB: three quarters of the way from 130 MHz to the -5 dB points.
        near(band?.lower, 122.5e6, 1)
        near(band?.upper, 137.5e6, 1)
        near(band?.width, 15e6, 1)
        check(Analysis.peakGain(dip) == nil && Analysis.passband(dip) == nil, "no S21, no passband")
        check(Analysis.matchBand(Sweep(freqs: [], s11: [], s21: []), below: 2) == nil, "an empty sweep")

        // Axes. Decibels: whole tens, zero at the top, room below the deepest dip.
        equal(ChartMath.axis(.s11dB, values: [-0.4, -27.8, -3]), ChartAxis(lower: -30, upper: 0, step: 10))
        equal(ChartMath.axis(.s11dB, values: [-0.4, -43, -3]), ChartAxis(lower: -50, upper: 0, step: 10))
        equal(ChartMath.axis(.s11dB, values: [0.03, -12]), ChartAxis(lower: -30, upper: 0, step: 10), "noise just above 0 dB adds nothing:")
        equal(ChartMath.axis(.s11dB, values: [4.6, -12]), ChartAxis(lower: -30, upper: 10, step: 10), "a real reading above 0 dB does:")
        equal(ChartMath.axis(.s21dB, values: [-1.2, -84]), ChartAxis(lower: -90, upper: 0, step: 20))
        equal(ChartMath.axis(.s21dB, values: [-.infinity, -20]), ChartAxis(lower: -60, upper: 0, step: 10), "infinities are ignored:")
        equal(ChartMath.axis(.s21dB, values: [22, -5]), ChartAxis(lower: -60, upper: 30, step: 20), "an amplifier:")
        // SWR: the part near 1, whatever runs off the top.
        equal(ChartMath.axis(.swr, values: [1.08, 40, .infinity]), ChartAxis(lower: 1, upper: 5, step: 1))
        equal(ChartMath.axis(.swr, values: [1.08, 1.7]), ChartAxis(lower: 1, upper: 2, step: 0.25))
        equal(ChartMath.axis(.swr, values: [1.08, 2.6]), ChartAxis(lower: 1, upper: 3, step: 0.5))
        equal(ChartMath.axis(.swr, values: []), ChartAxis(lower: 1, upper: 2, step: 0.25))
        equal(ChartMath.axis(.phase, values: [12]), ChartAxis(lower: -180, upper: 180, step: 90))
        equal(ChartMath.axis(.resistance, values: [46, 310]).lower, 0)
        check(ChartMath.axis(.resistance, values: [46, 310]).upper >= 310, "resistance fits")
        let x = ChartMath.axis(.reactance, values: [-80, 240])
        check(x.lower == -x.upper && x.upper >= 240, "reactance is symmetric and fits")
        check(ChartMath.axis(.reactance, values: [-5e6, 4]).upper <= 1000, "a runaway reactance doesn't flatten the chart")

        // Round steps and grid lines.
        equal(ChartMath.niceStep(200e6, target: 5), 50e6)
        equal(ChartMath.niceStep(100e6, target: 5), 20e6)
        equal(ChartMath.niceStep(3e9, target: 6), 500e6)
        equal(ChartMath.niceStep(7, target: 5), 1)
        equal(ChartMath.niceStep(0), 1, "nothing to divide:")
        equal(ChartAxis(lower: -30, upper: 0, step: 10).ticks, [-30, -20, -10, 0])
        equal(ChartAxis(lower: 1, upper: 2, step: 0.25).ticks, [1, 1.25, 1.5, 1.75, 2])
        equal(ChartMath.frequencyTicks(start: 768e6, stop: 968e6, width: 440), [800e6, 850e6, 900e6, 950e6])
        equal(ChartMath.frequencyTicks(start: 50e3, stop: 3e9, width: 440), [500e6, 1000e6, 1500e6, 2000e6, 2500e6, 3000e6])
        equal(ChartMath.frequencyTicks(start: 868e6, stop: 868e6, width: 440), [])

        // What each chart plots.
        let one = Sweep(freqs: [868e6], s11: [Complex(0, 0.1)], s21: [Complex(0.5)])
        check(abs(TraceKind.s11dB.value(one, 0) + 20) < 1e-9, "S11 in dB")
        check(abs(TraceKind.swr.value(one, 0) - 1.1 / 0.9) < 1e-9, "SWR")
        check(abs(TraceKind.s21dB.value(one, 0) + 6.0206) < 1e-3, "S21 in dB")
        check(abs(TraceKind.phase.value(one, 0) - 90) < 1e-9, "phase in degrees")
        equal(TraceKind.s11dB.text(-27.84), "−27.84 dB")
        equal(TraceKind.swr.text(1.0812), "1.08")
        equal(TraceKind.phase.text(-90), "−90.0°")
        equal(TraceKind.reactance.text(-46.62), "−46.6 Ω")
        check(TraceKind.s21dB.needsS21 && !TraceKind.swr.needsS21, "which charts need S21")

        // A value between points: on the line between its neighbours, and nothing outside the sweep.
        near(Analysis.value(freqs: freqs, values: swrs, at: 115e6), 2.0, 1e-9)
        near(Analysis.value(freqs: freqs, values: swrs, at: 100e6), 3.0, 1e-9, "the first point:")
        near(Analysis.value(freqs: freqs, values: swrs, at: 160e6), 3.0, 1e-9, "the last point:")
        near(Analysis.value(freqs: freqs, values: swrs, at: 130e6), 1.1, 1e-9, "on a point:")
        check(Analysis.value(freqs: freqs, values: swrs, at: 99e6) == nil && Analysis.value(freqs: freqs, values: swrs, at: 161e6) == nil, "outside")
        equal(Analysis.value(freqs: [1, 2], values: [1.5, .infinity], at: 1.5), .infinity, "beside a full reflection:")
        check(Analysis.value(freqs: [1, 2], values: [1.5, .nan], at: 1.5) == nil, "beside no reading")
        check(Analysis.value(freqs: [], values: [], at: 1) == nil, "no points")

        // Tuning for 115 – 145 MHz: the highest SWR in the band is at its edges, 2 on both.
        let tuned = Analysis.tune(dip, start: 115e6, stop: 145e6)
        near(tuned?.worstSWR, 2.0, 1e-9)
        equal(tuned?.covered, true)
        near(tuned?.dipSWR, 1.1, 1e-9)
        near(tuned?.dipFreq, 130e6, 1, "a dip with equal neighbours is on its point:")
        near(tuned?.offset, 0, 1)
        equal(tuned?.dipInBand, true)
        equal(tuned?.dipAtEdge, false)
        // The band given the other way round reads the same.
        equal(Analysis.tune(dip, start: 145e6, stop: 115e6), tuned)
        // A band off to one side: the dip is below its centre, and the highest SWR is a point inside it.
        let off = Analysis.tune(dip, start: 140e6, stop: 160e6)
        near(off?.worstSWR, 3.0, 1e-9)
        near(off?.worstFreq, 160e6, 1)
        near(off?.offset, -20e6, 1)
        equal(off?.dipInBand, false)
        // A band the sweep only half covers, and one it doesn't reach.
        let half = Analysis.tune(dip, start: 150e6, stop: 200e6)
        equal(half?.covered, false)
        near(half?.worstSWR, 3.0, 1e-9, "judged on what is inside:")
        let beyond = Analysis.tune(dip, start: 200e6, stop: 210e6)
        check(beyond != nil && beyond?.worstSWR == nil && beyond?.covered == false, "no point in the band")
        // The dip sits between points when its neighbours differ: a parabola through |S11| at
        // 0.30, 0.10, 0.20 has its lowest point 1/6 of a step above the middle.
        let skew = Sweep(freqs: [100e6, 110e6, 120e6], s11: [Complex(0.3), Complex(0.1), Complex(0.2)], s21: [.zero, .zero, .zero])
        near(Analysis.tune(skew, start: 100e6, stop: 120e6)?.dipFreq, 110e6 + 10e6 / 6, 1)
        // A lowest reading at the end of the sweep: the real dip may be outside.
        equal(Analysis.tune(edge, start: 100e6, stop: 120e6)?.dipAtEdge, true)
        near(Analysis.tune(edge, start: 100e6, stop: 120e6)?.dipFreq, 100e6, 1)
        // Nothing to say about a sweep outside the analyser's calibration.
        check(Analysis.tune(Sweep(freqs: freqs, s11: freqs.map { _ in .zero }, s21: freqs.map { _ in .zero }), start: 115e6, stop: 145e6) == nil, "all zero")

        finish("AnalysisTests")
    }
}
