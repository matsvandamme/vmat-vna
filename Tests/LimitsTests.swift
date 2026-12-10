// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/ChartMath.swift Sources/FilterAnalysis.swift Sources/Limits.swift

import Foundation

/// A reflection with a given SWR.
func reflection(swr: Double) -> Complex { Complex((swr - 1) / (swr + 1)) }

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

@main enum LimitsTests {
    static func main() {
        // A dip: SWR 3, 2.5, 1.5, 1.1, 1.5, 2.5, 3 at 100 … 160 MHz, with S21 at −1 dB in the
        // middle and −40 dB at the ends.
        let freqs = (0...6).map { 100e6 + Double($0) * 10e6 }
        let gains = [-40, -20, -3, -1, -3, -20, -40.0]
        let dip = Sweep(freqs: freqs, s11: [3, 2.5, 1.5, 1.1, 1.5, 2.5, 3].map(reflection(swr:)),
                        s21: gains.map { Complex(pow(10, $0 / 20)) })

        // SWR below 2 over the points that are below it.
        var limit = Limit(start: 120e6, stop: 140e6)
        equal(limit.rule, "SWR below 2")
        equal(limit.sentence, "SWR below 2 from 120 MHz to 140 MHz")
        var r = LimitCheck.check(limit, dip)
        equal(r.state, .pass)
        near(r.worst, 1.5, 1e-9, "the highest in the band:")
        near(r.margin, 0.5, 1e-9)

        // The edges count where they fall between points: 115 MHz is exactly at 2, which passes;
        // 114 MHz is over, at 2.1.
        limit.start = 115e6
        r = LimitCheck.check(limit, dip)
        equal(r.state, .pass, "at the limit is inside it:")
        near(r.worst, 2.0, 1e-9)
        near(r.worstFreq, 115e6, 1)
        limit.start = 114e6
        r = LimitCheck.check(limit, dip)
        equal(r.state, .fail)
        near(r.margin, -0.1, 1e-9)
        near(r.worstFreq, 114e6, 1)

        // A band with a point over the limit.
        limit.start = 110e6
        r = LimitCheck.check(limit, dip)
        equal(r.state, .fail)
        near(r.worst, 2.5, 1e-9)
        near(r.worstFreq, 110e6, 1)

        // The band given the other way round is the same band.
        equal(LimitCheck.check(Limit(start: 140e6, stop: 120e6), dip).state, .pass)

        // A band narrower than the spacing of the points is judged on its two edges.
        r = LimitCheck.check(Limit(start: 123e6, stop: 127e6), dip)
        equal(r.state, .pass)
        near(r.worst, 1.5 - 0.4 * 0.3, 1e-9, "1.38 at 123 MHz:")

        // A sweep that covers only part of the band: a failure inside it is still a failure,
        // but passing what there is doesn't pass the limit.
        r = LimitCheck.check(Limit(start: 130e6, stop: 200e6), dip)
        equal(r.state, .fail)
        r = LimitCheck.check(Limit(value: 5, start: 130e6, stop: 200e6), dip)
        equal(r.state, .unknown("The sweep covers only part of it"))
        near(r.worst, 3.0, 1e-9, "what was seen is still reported:")
        // A band the sweep doesn't reach.
        r = LimitCheck.check(Limit(start: 200e6, stop: 210e6), dip)
        equal(r.state, .unknown("Outside the sweep"))
        check(r.worst == nil && r.margin == nil, "nothing seen")

        // S21 above −3 dB over the passband, and below −30 dB outside it.
        let pass = Limit(quantity: .s21dB, side: .above, value: -3.5, start: 120e6, stop: 140e6)
        equal(pass.rule, "S21 above −3.5 dB")
        r = LimitCheck.check(pass, dip)
        equal(r.state, .pass)
        near(r.worst, -3, 1e-9, "the lowest in the band:")
        near(r.margin, 0.5, 1e-9)
        r = LimitCheck.check(Limit(quantity: .s21dB, side: .above, value: -3.5, start: 110e6, stop: 140e6), dip)
        equal(r.state, .fail)
        near(r.margin, -16.5, 1e-9)
        equal(LimitCheck.check(Limit(quantity: .s21dB, side: .below, value: -30, start: 150e6, stop: 160e6), dip).state, .fail,
              "−20 dB at 150 MHz isn't below −30:")
        equal(LimitCheck.check(Limit(quantity: .s21dB, side: .below, value: -30, start: 160e6, stop: 160e6), dip).state, .pass)
        // S11 below −10 dB: SWR 1.5 is −13.98 dB.
        r = LimitCheck.check(Limit(quantity: .s11dB, side: .below, value: -10, start: 120e6, stop: 140e6), dip)
        equal(r.state, .pass)
        near(r.worst, -13.979, 1e-3)

        // What can't be judged: no S21 in the sweep, a sweep of zeros, no sweep at all.
        var onePort = dip
        onePort.hasS21 = false
        equal(LimitCheck.check(pass, onePort).state, .unknown("This sweep has no S21"))
        equal(LimitCheck.check(limit, onePort).state, .fail, "the SWR is still judged:")
        let zeros = Sweep(freqs: freqs, s11: freqs.map { _ in .zero }, s21: freqs.map { _ in .zero })
        equal(LimitCheck.check(limit, zeros).state, .unknown("No sweep to judge"))
        equal(LimitCheck.check(limit, Sweep(freqs: [], s11: [], s21: [])).state, .unknown("No sweep to judge"))

        // A full reflection is over any SWR limit.
        let reflecting = Sweep(freqs: [100e6, 110e6], s11: [Complex(1), Complex(0.1)], s21: [.zero, .zero])
        r = LimitCheck.check(Limit(value: 10, start: 100e6, stop: 110e6), reflecting)
        equal(r.state, .fail)
        equal(r.worst, .infinity)

        // All of them together.
        let ok = LimitResult(state: .pass), bad = LimitResult(state: .fail), open = LimitResult(state: .unknown("Outside the sweep"))
        equal(LimitCheck.verdict([]), .none)
        equal(LimitCheck.verdict([ok, ok]), .pass)
        equal(LimitCheck.verdict([ok, bad, open]), .fail, "one failure fails the lot:")
        equal(LimitCheck.verdict([ok, open]), .incomplete)

        // Kept as text, and read back.
        let kept = [limit, pass]
        equal(LimitCheck.decode(LimitCheck.encode(kept)), kept)
        equal(LimitCheck.decode(nil), [])
        equal(LimitCheck.decode("not json"), [])

        // What a new limit of each kind starts at.
        check(Limit.Quantity.swr.usual == (.below, 2) && Limit.Quantity.s21dB.usual == (.above, -3), "usual limits")
        check(Limit.Quantity.allCases.allSatisfy { $0.range.contains($0.usual.value) }, "each inside its own range")

        finish("LimitsTests")
    }
}
