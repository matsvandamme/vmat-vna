// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift

import Foundation

func near(_ got: Double, _ want: Double, _ tolerance: Double = 1e-9, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check(abs(got - want) <= tolerance, "\(what()) got \(got), want \(want)", file: file, line: line)
}

func near(_ got: Complex, _ want: Complex, _ tolerance: Double = 1e-9, _ what: @autoclosure () -> String = "",
          file: StaticString = #file, line: UInt = #line) {
    check((got - want).magnitude <= tolerance, "\(what()) got \(got), want \(want)", file: file, line: line)
}

@main enum FormatTests {
    static func main() {
        // Frequencies: the shortest exact form, in the unit a person would say.
        equal(Fmt.hz(868e6), "868 MHz")
        equal(Fmt.hz(2.4e9), "2.4 GHz")
        equal(Fmt.hz(433.92e6), "433.92 MHz")
        equal(Fmt.hz(50e3), "50 kHz")
        equal(Fmt.hz(3e9), "3 GHz")
        equal(Fmt.hz(999), "999 Hz")
        equal(Fmt.hz(1_234_567_890), "1.23456789 GHz", "exact to 1 Hz:")
        equal(Fmt.hz(1_234_567_891), "1.234567891 GHz")
        equal(Fmt.hz(1_234_567_890, maxDecimals: 3), "1.235 GHz")
        equal(Fmt.hz(50_001), "50.001 kHz")
        equal(Fmt.hz(868.3e6, decimals: 3), "868.300 MHz")

        // Typed frequencies: unit letters, a decimal comma, and megahertz when no unit is given.
        equal(Fmt.parseHz("868M"), 868e6)
        equal(Fmt.parseHz("868 MHz"), 868e6)
        equal(Fmt.parseHz("2.4G"), 2.4e9)
        equal(Fmt.parseHz("2,4 ghz"), 2.4e9)
        equal(Fmt.parseHz("50k"), 50e3)
        equal(Fmt.parseHz("433,92"), 433.92e6)
        equal(Fmt.parseHz("868"), 868e6)
        equal(Fmt.parseHz("868000000 Hz"), 868e6)
        equal(Fmt.parseHz(" 100 khz "), 100e3)
        equal(Fmt.parseHz(""), nil)
        equal(Fmt.parseHz("fast"), nil)
        equal(Fmt.parseHz("12 parsecs"), nil)

        // Read-outs.
        equal(Fmt.swr(1.0742), "1.07")
        equal(Fmt.swr(12.34), "12.3")
        equal(Fmt.swr(320.9), "321")
        equal(Fmt.swr(.infinity), "∞")
        equal(Fmt.db(29.44), "29.4")
        equal(Fmt.db(.infinity), "∞")
        equal(Fmt.impedance(Complex(50.23, 3.14)), "50.2 +j3.1")
        equal(Fmt.impedance(Complex(12, -40.06)), "12.0 −j40.1")
        equal(Fmt.impedance(Complex(11188, -7373)), "11188 −j7373")
        equal(Fmt.impedance(Complex(.infinity, 0)), "∞")
        equal(Fmt.element("L", 2.31e-9), "2.31 nH")
        equal(Fmt.element("C", 4.7e-12), "4.7 pF")
        equal(Fmt.element("L", 1.5e-6), "1.5 µH")

        // Complex arithmetic.
        let a = Complex(1, 2), b = Complex(3, -1)
        equal(a + b, Complex(4, 1))
        equal(a - b, Complex(-2, 3))
        equal(a * b, Complex(5, 5))
        near(a / b * b, a)
        near(Complex.polar(2, .pi / 2), Complex(0, 2))
        near(Complex(0, -1).phase, -.pi / 2)

        // What a reflection says.
        near(RF.swr(Complex(0.2)), 1.5)
        near(RF.swr(Complex(0, 0.5)), 3)
        equal(RF.swr(Complex(1)), .infinity)
        equal(RF.swr(Complex(1.02)), .infinity, "a reflection above 1 has no SWR:")
        near(RF.returnLoss(Complex(0.1)), 20)
        near(RF.db(Complex(0.1)), -20)
        equal(RF.returnLoss(.zero), .infinity)
        near(RF.impedance(.zero), Complex(50))
        near(RF.impedance(Complex(1.0 / 3)), Complex(100))
        near(RF.impedance(Complex(-1.0 / 3)), Complex(25))
        equal(RF.impedance(Complex(1)).re, .infinity)
        // +j50 ohm at 100 MHz is 79.6 nH; -j50 ohm is 31.8 pF.
        let l = RF.seriesElement(reactance: 50, at: 100e6)
        equal(l?.kind, "L")
        near(l?.value ?? 0, 50 / (2 * .pi * 100e6))
        let c = RF.seriesElement(reactance: -50, at: 100e6)
        equal(c?.kind, "C")
        near(c?.value ?? 0, 1 / (2 * .pi * 100e6 * 50))
        check(RF.seriesElement(reactance: 0, at: 100e6) == nil, "no element for a pure resistance")
        check(RF.seriesElement(reactance: -0.02, at: 868e6) == nil, "nor for the noise around zero at resonance")
        check(RF.seriesElement(reactance: 0.5, at: 868e6) != nil, "half an ohm is enough")
        equal(Fmt.db(-27.84, decimals: 2), "−27.84", "a real minus sign:")
        equal(Fmt.db(-.infinity), "−∞")
        equal(Fmt.db(-0.03), "0.0", "no minus on a zero:")
        equal(Fmt.db(-0.06), "−0.1")
        equal(Fmt.db(0), "0.0")

        finish("FormatTests")
    }
}
