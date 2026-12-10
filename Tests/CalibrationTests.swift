// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/Calibration.swift Sources/CalibrationRun.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift

import Foundation

// The same cases as Tests/test_calibration.py: both implementations must agree.

func near(_ got: Complex, _ want: Complex, _ tolerance: Double = 1e-12, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check((got - want).magnitude <= tolerance, "\(what()) got \(got), want \(want)", file: file, line: line)
}

/// What an analyser with these error terms reads for a true reflection g.
func distort(_ g: Complex, _ t: (Complex, Complex, Complex)) -> Complex {
    t.0 + t.2 * g / (Complex.one - t.1 * g)
}

let terms = (Complex(0.05, -0.02), Complex(0.1, 0.07), Complex.polar(0.9, -1.1))
let duts = [Complex(0.3, 0.2), Complex(0, -0.6), Complex.polar(0.95, 2), Complex(0.01), Complex(-0.4, 0.5)]

func termsAt(_ f: Double) -> (Complex, Complex, Complex) {
    let x = f / 1e9
    return (Complex.polar(0.05, x), Complex.polar(0.1, -2 * x), Complex.polar(0.9 - 0.1 * x, -3 * x))
}

func measured(_ g: Complex, _ freqs: [Double]) -> [Complex] { freqs.map { distort(g, termsAt($0)) } }

@main enum CalibrationTests {
    static func main() throws {
        // One port: the error terms come back, and any load is corrected.
        let t = try CalMath.onePortTerms(open: distort(.one, terms), short: distort(Complex(-1), terms), load: distort(.zero, terms))
        near(t.e00, terms.0)
        near(t.e11, terms.1)
        near(t.delta, terms.0 * terms.1 - terms.2)
        for g in duts {
            near(CalMath.correctReflection(distort(g, terms), e00: t.e00, e11: t.e11, delta: t.delta), g)
        }
        let none = try CalMath.onePortTerms(open: .one, short: Complex(-1), load: .zero)
        for g in duts { near(CalMath.correctReflection(g, e00: none.e00, e11: none.e11, delta: none.delta), g, 1e-12, "no error:") }
        do {
            _ = try CalMath.onePortTerms(open: Complex(0.5), short: Complex(0.5), load: Complex(0.5))
            check(false, "identical standards should be refused")
        } catch {}

        // Standards that are not exactly 1, -1 and 0, as a real kit's are.
        let gOpen = Complex.polar(1, -0.3), gShort = -Complex.polar(1, -0.2), gLoad = Complex(0.02, 0.01)
        let real = try CalMath.onePortTerms(open: distort(gOpen, terms), short: distort(gShort, terms), load: distort(gLoad, terms),
                                            gOpen: gOpen, gShort: gShort, gLoad: gLoad)
        for g in duts { near(CalMath.correctReflection(distort(g, terms), e00: real.e00, e11: real.e11, delta: real.delta), g) }

        // The kit.
        for f in [1e6, 1e9, 3e9] {
            equal(CalKit.ideal.openReflection(f), .one)
            equal(CalKit.ideal.shortReflection(f), Complex(-1))
            equal(CalKit.ideal.loadReflection(f), .zero)
        }
        var kit = CalKit.ideal
        kit.open.delay_ps = 50
        near(kit.openReflection(1e9), .polar(1, -2 * .pi * 1e9 * 50e-12 * 2), 1e-12, "offset delay, there and back:")
        kit = .ideal
        kit.open.c = [50, 0, 0, 0]  // 50 fF at 1 GHz: a small negative phase, full magnitude
        let g = kit.openReflection(1e9)
        check(abs(g.magnitude - 1) < 1e-12, "open capacitance keeps the magnitude")
        check(abs(g.phase + 2 * atan(2 * .pi * 1e9 * 50e-15 * 50)) < 1e-12, "open capacitance phase")
        kit = .ideal
        kit.short.l = [100, 0, 0, 0]
        let z = Complex(0, 2 * .pi * 1e9 * 100e-12)
        near(kit.shortReflection(1e9), (z - Complex(50)) / (z + Complex(50)))
        kit = .ideal
        kit.load.ohms = 75
        near(kit.loadReflection(1e9), Complex(0.2))

        // A set over 100 MHz to 1 GHz.
        let freqs = (0...90).map { 1e8 + Double($0) * 1e7 }
        let set = CalibrationSet(name: "test", created: "2026-12-10T12:00:00", freqs: freqs, open: measured(.one, freqs),
                                 short: measured(Complex(-1), freqs), load: measured(.zero, freqs))
        let setTerms = try set.terms()
        for g in duts {
            let fixed = try set.apply(Sweep(freqs: freqs, s11: measured(g, freqs), s21: freqs.map { _ in .zero }, raw: true), terms: setTerms)
            check(!fixed.raw, "a corrected sweep is no longer raw")
            check(!fixed.hasS21, "no through: S21 means nothing")
            check(fixed.s11.allSatisfy { ($0 - g).magnitude < 1e-12 }, "corrects \(g) at the calibration points")
        }
        let between = (0..<90).map { 1.05e8 + Double($0) * 1e7 }
        check(set.interpolates(between), "between the points is interpolation")
        check(!set.interpolates(Array(freqs[10..<20])), "on the points is not")
        let dut = Complex(0.3, 0.2)
        let fixed = try set.apply(Sweep(freqs: between, s11: measured(dut, between), s21: between.map { _ in .zero }, raw: true), terms: setTerms)
        check(fixed.s11.allSatisfy { ($0 - dut).magnitude < 2e-3 }, "interpolated correction is close")
        for f in [5e7, 1.1e9] {
            do {
                _ = try set.apply(Sweep(freqs: [f], s11: [.zero], s21: [.zero], raw: true), terms: setTerms)
                check(false, "\(f) Hz is outside the calibrated range")
            } catch {}
        }
        check(set.covers(2e8, 9e8) && !set.covers(2e8, 1.1e9), "covers")

        // A through corrects S21, source match included.
        func et(_ f: Double) -> Complex { .polar(0.8, -4 * f / 1e9) }
        func read21(_ t: Complex, _ g: Complex, _ f: Double) -> Complex {
            Complex(1e-4) + et(f) * t / (Complex.one - termsAt(f).1 * g)
        }
        var two = set
        two.isolation = freqs.map { read21(.zero, .zero, $0) }
        two.through = freqs.map { read21(.one, .zero, $0) }
        let g2 = Complex(0.4, -0.3), t2 = Complex.polar(0.5, 1)
        let both = try two.apply(Sweep(freqs: freqs, s11: measured(g2, freqs), s21: freqs.map { read21(t2, g2, $0) }, raw: true),
                                 terms: try two.terms())
        check(both.hasS21, "a through gives S21")
        check(both.s11.allSatisfy { ($0 - g2).magnitude < 1e-12 }, "S11 with a through")
        check(both.s21.allSatisfy { ($0 - t2).magnitude < 1e-12 }, "S21 with a through")

        // Files: its own, and one as vnacal.py writes it.
        let again = try CalibrationSet(json: try two.json())
        equal(again, two)
        let python = """
            {"format": "vmat-vna-calibration", "version": 1, "name": "bench", "created": "2026-12-10T19:54:50",
             "kit": {"name": "Ideal", "open": {"delay_ps": 0.0, "c": [0.0, 0.0, 0.0, 0.0]},
                     "short": {"delay_ps": 0.0, "l": [0.0, 0.0, 0.0, 0.0]}, "load": {"ohms": 50.0}, "through": {"delay_ps": 0.0}},
             "freqs": [50000, 3049950.0], "open": [[0.9, 0.1], [0.8, 0.2]], "short": [[-0.9, 0.0], [-0.8, -0.1]],
             "load": [[0.01, 0.0], [0.02, 0.01]], "through": null, "isolation": null}
            """
        let bench = try CalibrationSet(json: Data(python.utf8))
        equal(bench.name, "bench")
        equal(bench.freqs, [50_000, 3_049_950])
        equal(bench.open[1], Complex(0.8, 0.2))
        check(bench.through == nil && bench.kit == .ideal, "a set from vna.py")
        for bad in ["{\"format\": \"something else\"}", "not json",
                    "{\"format\": \"vmat-vna-calibration\", \"version\": 1, \"name\": \"x\", \"created\": \"\", \"freqs\": [2, 1], \"open\": [[1,0],[1,0]], \"short\": [[1,0],[1,0]], \"load\": [[1,0],[1,0]]}"] {
            do {
                _ = try CalibrationSet(json: Data(bad.utf8))
                check(false, "should refuse \(bad.prefix(30))")
            } catch {}
        }

        finish("CalibrationTests")
    }
}
