// Calibration on the Mac: the raw readings of an open, a short and a load (and a through), and
// the correction they give. The same maths and the same files as vnacal.py, so a set made by
// the command-line tool works here and the other way round. Foundation only.
//
// One-port correction uses the three-term error model: directivity (e00), source match (e11)
// and reflection tracking. With a through, S21 gets an enhanced-response correction. The
// analyser has no reverse sweep, so the match of port 2 is not corrected.

import Foundation

/// What the standards of a kit really reflect. Coefficient units follow the usual kit tables:
/// open C(f) = c[0]·1e-15 + c[1]·1e-27·f + c[2]·1e-36·f² + c[3]·1e-45·f³ farad,
/// short L(f) = l[0]·1e-12 + l[1]·1e-24·f + l[2]·1e-33·f² + l[3]·1e-42·f³ henry.
/// Delays are one-way, in picoseconds.
struct CalKit: Codable, Equatable {
    struct Open: Codable, Equatable {
        var delay_ps = 0.0
        var c: [Double]? = [0, 0, 0, 0]
    }
    struct Short: Codable, Equatable {
        var delay_ps = 0.0
        var l: [Double]? = [0, 0, 0, 0]
    }
    struct Load: Codable, Equatable {
        var ohms = 50.0
    }
    struct Through: Codable, Equatable {
        var delay_ps = 0.0
    }

    var name = "Ideal"
    var open = Open()
    var short = Short()
    var load = Load()
    var through: Through? = Through()

    static let ideal = CalKit()

    private static let cScale = [1e-15, 1e-27, 1e-36, 1e-45]
    private static let lScale = [1e-12, 1e-24, 1e-33, 1e-42]

    private static func poly(_ coefficients: [Double]?, _ scale: [Double], _ f: Double) -> Double {
        zip(coefficients ?? [], scale).enumerated().reduce(0) { $0 + $1.element.0 * $1.element.1 * pow(f, Double($1.offset)) }
    }

    /// The phase factor of an offset line travelled `trips` times.
    private static func offset(_ delayPs: Double, _ f: Double, trips: Double) -> Complex {
        .polar(1, -2 * .pi * f * delayPs * 1e-12 * trips)
    }

    func openReflection(_ f: Double) -> Complex {
        let y = Complex(0, 2 * .pi * f * Self.poly(open.c, Self.cScale, f) * RF.z0)  // normalised admittance
        return (Complex.one - y) / (Complex.one + y) * Self.offset(open.delay_ps, f, trips: 2)
    }

    func shortReflection(_ f: Double) -> Complex {
        let z = Complex(0, 2 * .pi * f * Self.poly(short.l, Self.lScale, f) / RF.z0)  // normalised impedance
        return (z - Complex.one) / (z + Complex.one) * Self.offset(short.delay_ps, f, trips: 2)
    }

    func loadReflection(_ f: Double) -> Complex {
        Complex((load.ohms - RF.z0) / (load.ohms + RF.z0))
    }

    func throughTransmission(_ f: Double) -> Complex {
        Self.offset(through?.delay_ps ?? 0, f, trips: 1)
    }
}

enum CalError: LocalizedError {
    case unsolvable
    case range(String)
    case file(String)

    var errorDescription: String? {
        switch self {
        case .unsolvable: return "The calibration standards are not distinct enough to solve"
        case let .range(text), let .file(text): return text
        }
    }
}

enum CalMath {
    /// Error terms (e00, e11, delta) from three measured standards. m are the raw readings, g
    /// what the standards really reflect; delta = e00·e11 − tracking. Each standard gives one
    /// linear equation: e00 + g·m·e11 − g·delta = m.
    static func onePortTerms(open m1: Complex, short m2: Complex, load m3: Complex,
                             gOpen g1: Complex = .one, gShort g2: Complex = Complex(-1),
                             gLoad g3: Complex = .zero) throws -> (e00: Complex, e11: Complex, delta: Complex) {
        let rows = [(g1, m1), (g2, m2), (g3, m3)].map { g, m in [Complex.one, g * m, -g, m] }

        func det(_ a: [Complex], _ b: [Complex], _ c: [Complex]) -> Complex {
            a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0])
        }

        /// The determinant with column `n` replaced by the right-hand side (nil: the plain one).
        func replaced(_ n: Int?) -> Complex {
            let m = rows.map { row -> [Complex] in
                var r = Array(row[0..<3])
                if let n { r[n] = row[3] }
                return r
            }
            return det(m[0], m[1], m[2])
        }

        let d = replaced(nil)
        guard d.magnitude > 1e-18 else { throw CalError.unsolvable }
        return (replaced(0) / d, replaced(1) / d, replaced(2) / d)
    }

    /// The reflection behind a raw reading.
    static func correctReflection(_ m: Complex, e00: Complex, e11: Complex, delta: Complex) -> Complex {
        (m - e00) / (m * e11 - delta)
    }

    /// The transmission behind a raw reading; s11 is the corrected reflection of the same point.
    static func correctTransmission(_ m: Complex, s11: Complex, e11: Complex, et: Complex, ex: Complex = .zero) -> Complex {
        (m - ex) * (Complex.one - e11 * s11) / et
    }

    /// Linear interpolation of ys over increasing xs; x must lie inside.
    static func interpolate(_ xs: [Double], _ ys: [Complex], _ x: Double) -> Complex {
        var lo = 0, hi = xs.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if xs[mid] < x { lo = mid + 1 } else { hi = mid }
        }
        if xs[lo] == x || lo == 0 { return ys[lo] }
        let t = (x - xs[lo - 1]) / (xs[lo] - xs[lo - 1])
        return ys[lo - 1] + (ys[lo] - ys[lo - 1]) * t
    }
}

/// Raw readings of the standards over a frequency range.
struct CalibrationSet: Equatable {
    var name: String
    var created: String
    var kit = CalKit.ideal
    var freqs: [Double]
    var open: [Complex]
    var short: [Complex]
    var load: [Complex]
    var through: [Complex]?
    var isolation: [Complex]?
    /// The analyser it was measured on: its raw readings are that analyser's alone. Sets from
    /// before the NanoVNA-H was driven name none and were made on an F V2.
    var analyser = AnalyserModel.f2
    /// On the NanoVNA-H, whose firmware it was measured with (DeviceIdentity.rawFamily): hugen79's
    /// and DiSlord's raw readings differ. An H set from before this was kept names none, and was
    /// hugen79's: DiSlord's firmware wasn't driven yet.
    var firmware: String?

    var start: Double { freqs.first ?? 0 }

    /// Why this set can't correct this analyser's sweeps, or nil: it was measured on another
    /// analyser, or on the same one with another firmware's raw readings.
    func problem(on identity: DeviceIdentity) -> String? {
        if analyser != identity.analyser {
            return "Calibration “\(name)” was made on a \(analyser.title): its corrections don't fit this \(identity.analyser.title). "
                + "Make one on this analyser, or use the analyser's own."
        }
        if let made = firmware ?? (analyser == .h ? "hugen79" : nil), let now = identity.rawFamily, made != now {
            return "Calibration “\(name)” was measured with \(made)'s firmware, and this \(analyser.title) runs \(now)'s, "
                + "whose raw readings differ. Measure it again, or use the analyser's own."
        }
        return nil
    }
    var stop: Double { freqs.last ?? 0 }
    var hasThrough: Bool { through != nil }

    func covers(_ start: Double, _ stop: Double) -> Bool { self.start <= start && stop <= self.stop }

    struct Terms {
        var e00: [Complex], e11: [Complex], delta: [Complex]
        var et: [Complex]?, ex: [Complex]?
    }

    func terms() throws -> Terms {
        var t = Terms(e00: [], e11: [], delta: [], et: nil, ex: nil)
        for i in freqs.indices {
            let f = freqs[i]
            let r = try CalMath.onePortTerms(open: open[i], short: short[i], load: load[i], gOpen: kit.openReflection(f),
                                             gShort: kit.shortReflection(f), gLoad: kit.loadReflection(f))
            t.e00.append(r.e00)
            t.e11.append(r.e11)
            t.delta.append(r.delta)
        }
        if let through {
            let ex = isolation ?? [Complex](repeating: .zero, count: freqs.count)
            // The through is assumed matched, so its own reflection term drops out.
            t.et = freqs.indices.map { (through[$0] - ex[$0]) / kit.throughTransmission(freqs[$0]) }
            t.ex = ex
        }
        return t
    }

    /// A raw sweep, corrected. Between calibration points the error terms are interpolated;
    /// outside the calibrated range there is nothing to interpolate, so that is an error.
    func apply(_ sweep: Sweep, terms t: Terms) throws -> Sweep {
        guard let lo = sweep.freqs.min(), let hi = sweep.freqs.max() else { return sweep }
        guard covers(lo, hi) else {
            throw CalError.range("Calibration “\(name)” covers \(Fmt.hz(start)) to \(Fmt.hz(stop)), not \(Fmt.hz(lo)) to \(Fmt.hz(hi))")
        }
        var out = sweep
        out.raw = false
        out.hasS21 = t.et != nil
        for i in sweep.freqs.indices {
            let f = sweep.freqs[i]
            let e11 = CalMath.interpolate(freqs, t.e11, f)
            let g = CalMath.correctReflection(sweep.s11[i], e00: CalMath.interpolate(freqs, t.e00, f), e11: e11,
                                              delta: CalMath.interpolate(freqs, t.delta, f))
            out.s11[i] = g
            if let et = t.et, let ex = t.ex {
                out.s21[i] = CalMath.correctTransmission(sweep.s21[i], s11: g, e11: e11, et: CalMath.interpolate(freqs, et, f),
                                                         ex: CalMath.interpolate(freqs, ex, f))
            } else {
                out.s21[i] = .zero
            }
        }
        return out
    }

    /// True when any of these frequencies falls between calibration points.
    func interpolates(_ freqs: [Double]) -> Bool {
        let known = Set(self.freqs)
        return freqs.contains { !known.contains($0) }
    }

    // MARK: Files (the format vnacal.py writes)

    private struct File: Codable {
        var format: String
        var version: Int
        var name: String
        var created: String
        var kit: CalKit?
        var freqs: [Double]
        var open: [[Double]]
        var short: [[Double]]
        var load: [[Double]]
        var through: [[Double]]?
        var isolation: [[Double]]?
        var analyser: String?
        var firmware: String?
    }

    private static func unpack(_ pairs: [[Double]]) -> [Complex] {
        pairs.map { Complex($0.first ?? 0, $0.count > 1 ? $0[1] : 0) }
    }

    private static func pack(_ values: [Complex]) -> [[Double]] { values.map { [$0.re, $0.im] } }

    init(name: String, created: String, kit: CalKit = .ideal, freqs: [Double], open: [Complex], short: [Complex],
         load: [Complex], through: [Complex]? = nil, isolation: [Complex]? = nil) {
        self.name = name
        self.created = created
        self.kit = kit
        self.freqs = freqs
        self.open = open
        self.short = short
        self.load = load
        self.through = through
        self.isolation = isolation
    }

    init(json: Data) throws {
        guard let f = try? JSONDecoder().decode(File.self, from: json), f.format == "vmat-vna-calibration" else {
            throw CalError.file("Not a VMAT VNA calibration file")
        }
        let n = f.freqs.count
        guard n >= 2, zip(f.freqs, f.freqs.dropFirst()).allSatisfy({ $0 < $1 }),
              f.open.count == n, f.short.count == n, f.load.count == n,
              f.through.map({ $0.count == n }) ?? true, f.isolation.map({ $0.count == n }) ?? true else {
            throw CalError.file("The calibration file “\(f.name)” is damaged")
        }
        self.init(name: f.name, created: f.created, kit: f.kit ?? .ideal, freqs: f.freqs, open: Self.unpack(f.open),
                  short: Self.unpack(f.short), load: Self.unpack(f.load), through: f.through.map(Self.unpack),
                  isolation: f.isolation.map(Self.unpack))
        if let named = f.analyser {
            guard let model = AnalyserModel(rawValue: named) else {
                throw CalError.file("The calibration “\(f.name)” was made on an analyser this app doesn't know (\(named))")
            }
            analyser = model
        }
        firmware = f.firmware
    }

    func json() throws -> Data {
        try JSONEncoder().encode(File(format: "vmat-vna-calibration", version: 1, name: name, created: created, kit: kit,
                                      freqs: freqs, open: Self.pack(open), short: Self.pack(short), load: Self.pack(load),
                                      through: through.map(Self.pack), isolation: isolation.map(Self.pack),
                                      // An F V2's set is written as before, so older versions still read it.
                                      analyser: analyser == .f2 ? nil : analyser.rawValue, firmware: firmware))
    }
}

/// The calibration sets on disk.
enum CalibrationStore {
    static var directory: URL { Prefs.supportDirectory.appendingPathComponent("calibrations", isDirectory: true) }

    static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    static func save(_ set: CalibrationSet) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try set.json().write(to: directory.appendingPathComponent(set.name + ".json"), options: .atomic)
    }

    static func delete(_ name: String) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name + ".json"))
    }

    static func load(_ name: String) throws -> CalibrationSet {
        let url = directory.appendingPathComponent(name + ".json")
        guard let data = try? Data(contentsOf: url) else { throw CalError.file("There is no calibration named “\(name)”") }
        return try CalibrationSet(json: data)
    }
}
