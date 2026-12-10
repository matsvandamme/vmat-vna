// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/ChartMath.swift Sources/FilterAnalysis.swift Sources/Logging.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift Sources/CalibrationRun.swift Sources/Calibration.swift

import Foundation

/// A reflection with a given SWR.
func reflection(swr: Double) -> Complex { Complex((swr - 1) / (swr + 1)) }

func near(_ got: Double?, _ want: Double, _ tolerance: Double, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(got.map { abs($0 - want) <= tolerance } ?? false, "\(what()) got \(got.map { "\($0)" } ?? "nil"), want \(want)", file: file, line: line)
}

@main enum LoggingTests {
    static func main() {
        let freqs = (0...6).map { 100e6 + Double($0) * 10e6 }
        let dip = Sweep(freqs: freqs, s11: [3, 2.5, 1.5, 1.1, 1.5, 2.5, 3].map(reflection(swr:)),
                        s21: freqs.map { _ in Complex(0.5) })
        let t = Date(timeIntervalSince1970: 1_800_000_000)

        // The dip: the lowest SWR, wherever it is.
        let atDip = LogSample.from(dip, target: .dip, at: t)
        equal(atDip?.freq, 130e6)
        near(atDip.map { RF.swr($0.s11) }, 1.1, 1e-9)
        equal(atDip?.dipFreq, 130e6)
        near(atDip?.dipSWR, 1.1, 1e-9)
        equal(atDip?.time, t)

        // One frequency: the nearest point, and the dip recorded beside it.
        let at112 = LogSample.from(dip, target: .frequency(112e6))
        equal(at112?.freq, 110e6)
        near(at112.map { RF.swr($0.s11) }, 2.5, 1e-9)
        equal(at112?.dipFreq, 130e6)
        // Half a step past either end still counts; further out doesn't.
        check(LogSample.from(dip, target: .frequency(104e6)) != nil, "half a step before the start")
        check(LogSample.from(dip, target: .frequency(94e6)) == nil, "outside the sweep")
        check(LogSample.from(dip, target: .frequency(166e6)) == nil, "outside the sweep, above")
        // Nothing from an empty sweep or one of zeros.
        check(LogSample.from(Sweep(freqs: [], s11: [], s21: []), target: .dip) == nil, "empty")
        check(LogSample.from(Sweep(freqs: freqs, s11: freqs.map { _ in .zero }, s21: freqs.map { _ in .zero }), target: .dip) == nil, "zeros")

        // Quantities.
        let s = at112!
        near(LogQuantity.swr.value(s), 2.5, 1e-9)
        near(LogQuantity.returnLoss.value(s), -RF.db(reflection(swr: 2.5)), 1e-9)
        near(LogQuantity.resistance.value(s), 125, 1e-6, "SWR 2.5 on the real axis above 50 ohm:")
        near(LogQuantity.reactance.value(s), 0, 1e-9)
        near(LogQuantity.s21dB.value(s), -6.0206, 1e-3)
        equal(LogQuantity.dipFreq.value(s), 130e6)
        var onePort = s
        onePort.hasS21 = false
        check(LogQuantity.s21dB.value(onePort).isNaN, "no S21 without a through")
        equal(LogQuantity.swr.text(.infinity), "∞")
        equal(LogQuantity.swr.text(.nan), "–")
        equal(LogQuantity.dipFreq.text(868.5e6), "868.5 MHz")

        // Statistics, over the finite values only.
        var samples: [LogSample] = []
        for (k, swr) in [1.2, 1.5, 1.1, 2.0].enumerated() {
            var x = s
            x.s11 = reflection(swr: swr)
            x.time = t.addingTimeInterval(Double(k))
            samples.append(x)
        }
        var open = s
        open.s11 = .one
        samples.append(open)
        let stats = LogStats.of(samples, .swr)
        equal(stats?.count, 4, "the full reflection has no finite SWR:")
        near(stats?.min, 1.1, 1e-9)
        near(stats?.max, 2.0, 1e-9)
        near(stats?.mean, 1.45, 1e-9)
        near(stats?.first, 1.2, 1e-9)
        near(stats?.last, 2.0, 1e-9)
        check(LogStats.of([onePort], .s21dB) == nil, "nothing finite")

        // A line of the file: as many cells as the header, a gap where there is no value.
        equal(LogFile.line(s).split(separator: ",", omittingEmptySubsequences: false).count, LogFile.header.split(separator: ",").count)
        let openLine = LogFile.line(open).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        equal(openLine[3], "", "no SWR for a full reflection:")
        check(LogFile.line(onePort).split(separator: ",", omittingEmptySubsequences: false)[7].isEmpty, "no S21 cell")
        check(LogFile.line(s).contains(",110000000,"), "the frequency in whole hertz")
        check(LogFile.name(for: t).hasPrefix("log ") && LogFile.name(for: t).hasSuffix(".csv"), "a file name")

        // Thinning: at most the limit, in time order, and the spike kept.
        var long: [LogSample] = []
        for k in 0..<10_000 {
            var x = s
            x.time = t.addingTimeInterval(Double(k))
            x.s11 = reflection(swr: k == 4321 ? 9 : 1.5)
            long.append(x)
        }
        let thin = LogThinning.thin(long, to: 200, by: .swr)
        check(thin.count <= 200 && thin.count >= 100, "about the limit: \(thin.count)")
        check(zip(thin, thin.dropFirst()).allSatisfy { $0.time <= $1.time }, "in time order")
        check(thin.contains { abs(RF.swr($0.s11) - 9) < 1e-9 }, "the spike survives")
        equal(LogThinning.thin(Array(long.prefix(50)), to: 200, by: .swr).count, 50, "fewer than the limit: all of them")

        finish("LoggingTests")
    }
}
