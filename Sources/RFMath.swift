// Complex numbers and what a reflection coefficient says: SWR, return loss, impedance.
// Foundation only, so the tests can use it without the app.

import Foundation

struct Complex: Equatable {
    var re: Double
    var im: Double

    init(_ re: Double, _ im: Double = 0) {
        self.re = re
        self.im = im
    }

    static let zero = Complex(0)
    static let one = Complex(1)

    var magnitude: Double { hypot(re, im) }
    /// Radians, -π to π.
    var phase: Double { atan2(im, re) }
    var isZero: Bool { re == 0 && im == 0 }

    static func polar(_ magnitude: Double, _ phase: Double) -> Complex {
        Complex(magnitude * cos(phase), magnitude * sin(phase))
    }

    static func + (a: Complex, b: Complex) -> Complex { Complex(a.re + b.re, a.im + b.im) }
    static func - (a: Complex, b: Complex) -> Complex { Complex(a.re - b.re, a.im - b.im) }
    static func * (a: Complex, b: Complex) -> Complex { Complex(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re) }
    static func * (a: Complex, b: Double) -> Complex { Complex(a.re * b, a.im * b) }
    static func / (a: Complex, b: Complex) -> Complex {
        let d = b.re * b.re + b.im * b.im
        return Complex((a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d)
    }
    static prefix func - (a: Complex) -> Complex { Complex(-a.re, -a.im) }
}

enum RF {
    static let z0 = 50.0

    /// Standing wave ratio; infinite for a full reflection or more.
    static func swr(_ g: Complex) -> Double {
        let m = g.magnitude
        return m < 1 ? (1 + m) / (1 - m) : .infinity
    }

    /// The reflection's level in dB: 0 for a full reflection, negative for a weaker one.
    static func db(_ g: Complex) -> Double {
        let m = g.magnitude
        return m > 0 ? 20 * log10(m) : -.infinity
    }

    /// Positive for a reflection weaker than the incident wave.
    static func returnLoss(_ g: Complex) -> Double { -db(g) }

    static func impedance(_ g: Complex) -> Complex {
        let d = Complex.one - g
        if d.isZero { return Complex(.infinity, 0) }
        return (Complex.one + g) / d * z0
    }

    /// The inductance or capacitance that gives a series reactance x at f: ("L", henry) or ("C", farad).
    /// None below half an ohm: at resonance the reactance is noise, and its element means nothing.
    static func seriesElement(reactance x: Double, at f: Double) -> (kind: String, value: Double)? {
        guard f > 0, x.isFinite, abs(x) >= 0.5 else { return nil }
        let w = 2 * Double.pi * f
        return x > 0 ? ("L", x / w) : ("C", -1 / (w * x))
    }
}
