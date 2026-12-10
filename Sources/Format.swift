// How frequencies and readings are written and read. Foundation only.

import Foundation

enum Fmt {
    /// "868 MHz", "2.4 GHz", "433.92 MHz", "50 kHz": the shortest form that is exact to 1 Hz,
    /// or to `maxDecimals` of the unit when that is given.
    static func hz(_ hz: Double, maxDecimals: Int? = nil) -> String {
        let (scale, unit) = unit(for: hz)
        return field(hz / scale, maxDecimals: maxDecimals ?? Int(log10(scale).rounded())) + " " + unit
    }

    /// A frequency with a fixed number of decimals, for columns and read-outs that mustn't jump.
    static func hz(_ hz: Double, decimals: Int) -> String {
        let (scale, unit) = unit(for: hz)
        return String(format: "%.\(decimals)f", hz / scale) + " " + unit
    }

    static func unit(for hz: Double) -> (scale: Double, unit: String) {
        let a = abs(hz)
        if a >= 1e9 { return (1e9, "GHz") }
        if a >= 1e6 { return (1e6, "MHz") }
        if a >= 1e3 { return (1e3, "kHz") }
        return (1, "Hz")
    }

    /// "868M", "2.4 GHz", "50k", "433,92" → hertz. A number without a unit is megahertz, the
    /// unit this analyser is mostly used in. nil if it can't be read.
    static func parseHz(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        if s.hasSuffix("hz") { s.removeLast(2) }
        s = s.trimmingCharacters(in: .whitespaces)
        var scale = 1e6
        if let last = s.last, let unit = ["k": 1e3, "m": 1e6, "g": 1e9][last] {
            scale = unit
            s.removeLast()
        } else if text.lowercased().contains("hz") {
            scale = 1  // "868000000 Hz"
        }
        guard let v = Double(s.trimmingCharacters(in: .whitespaces)), v.isFinite else { return nil }
        return (v * scale).rounded()
    }

    /// A number for a text field: up to `maxDecimals` decimals, trailing zeros dropped.
    static func field(_ v: Double, maxDecimals: Int) -> String {
        var s = String(format: "%.\(maxDecimals)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    /// A number as typed, with a decimal comma or point.
    static func parse(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    static func swr(_ v: Double) -> String {
        guard v.isFinite else { return "∞" }
        return v >= 100 ? String(format: "%.0f", v) : String(format: v >= 10 ? "%.1f" : "%.2f", v)
    }

    static func db(_ v: Double, decimals: Int = 1) -> String {
        guard v.isFinite else { return v > 0 ? "∞" : "−∞" }
        let s = String(format: "%.\(decimals)f", v)
        // A value that rounds to zero has no sign: "0.0", not "-0.0".
        if s.allSatisfy({ "-0.".contains($0) }) { return s.replacingOccurrences(of: "-", with: "") }
        return s.replacingOccurrences(of: "-", with: "−")
    }

    /// "50.2 +j3.1" (ohms). Large values lose their decimals.
    static func impedance(_ z: Complex) -> String {
        guard z.re.isFinite, z.im.isFinite else { return "∞" }
        func part(_ v: Double) -> String { String(format: abs(v) >= 1000 ? "%.0f" : "%.1f", abs(v)) }
        return (z.re < 0 ? "−" : "") + part(z.re) + (z.im < 0 ? " −j" : " +j") + part(z.im)
    }

    /// A stretch of the sweep in words, with a note for a second line: its width, or how it
    /// runs off the measured range. ("852.3 – 884.1 MHz", "31.8 MHz wide")
    static func stretch(_ s: Stretch?) -> (text: String, note: String?) {
        guard let s else { return ("nowhere in this sweep", nil) }
        switch (s.lower, s.upper) {
        case let (lower?, upper?):
            // Both ends in the unit of the upper one, so it is written once.
            let (scale, unit) = unit(for: upper)
            return ("\(field(lower / scale, maxDecimals: 3)) – \(field(upper / scale, maxDecimals: 3)) \(unit)",
                    "\(hz(upper - lower, maxDecimals: 3)) wide")
        case let (lower?, nil): return ("from \(hz(lower, maxDecimals: 3))", "on past the end of the sweep")
        case let (nil, upper?): return ("up to \(hz(upper, maxDecimals: 3))", "from before the start of the sweep")
        case (nil, nil): return ("the whole sweep", nil)
        }
    }

    /// "2.31 nH", "4.7 pF": an inductance or capacitance with an SI prefix.
    static func element(_ kind: String, _ value: Double) -> String {
        let unit = kind == "L" ? "H" : "F"
        let prefixes: [(Double, String)] = [(1, ""), (1e-3, "m"), (1e-6, "µ"), (1e-9, "n"), (1e-12, "p"), (1e-15, "f")]
        let (scale, prefix) = prefixes.first { abs(value) >= $0.0 } ?? prefixes[prefixes.count - 1]
        return String(format: "%.3g %@%@", value / scale, prefix, unit)
    }
}
