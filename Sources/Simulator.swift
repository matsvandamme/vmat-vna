// Demo mode's analyser: a simulated device under test on the ports, so the app can be tried
// and tested without hardware. Foundation only.

import Foundation

/// What the simulated analyser is connected to.
enum DemoDUT: String, CaseIterable, Identifiable {
    case antenna, dualband, filter, cable, load, open

    var id: String { rawValue }

    var label: String {
        switch self {
        case .antenna: return "868 MHz Antenna"
        case .dualband: return "433 MHz and 2.4 GHz Antenna"
        case .filter: return "433 MHz Band-Pass Filter"
        case .cable: return "1 m Cable, Open at the End"
        case .load: return "50 Ω Load"
        case .open: return "Nothing (Open Port)"
        }
    }

    /// A band worth looking at for this device, for the first sweep in demo mode.
    var suggestedRange: ClosedRange<Double> {
        switch self {
        case .antenna: return 768e6...968e6
        case .dualband: return 300e6...2700e6
        case .filter: return 383e6...483e6
        case .cable, .load, .open: return 50e3...3e9
        }
    }

    /// The true S11 and S21 at a frequency.
    func response(_ f: Double) -> (s11: Complex, s21: Complex) {
        switch self {
        case .antenna:
            return (Self.resonator(f, f0: 868e6, q: 14, ohms: 46), .zero)
        case .dualband:
            // Two resonances in parallel: each takes over near its own frequency.
            let a = RF.impedance(Self.resonator(f, f0: 433.9e6, q: 18, ohms: 58))
            let b = RF.impedance(Self.resonator(f, f0: 2.44e9, q: 9, ohms: 42))
            let z = a * b / (a + b)
            return ((z - Complex(RF.z0)) / (z + Complex(RF.z0)), .zero)
        case .filter:
            // Three coupled resonators. What isn't passed is reflected; the 1.2 dB lost in the
            // passband is dissipated, so the filter is matched there, to about 30 dB.
            let x = 22 * (f / 433.9e6 - 433.9e6 / f)
            let one = Complex.one / Complex(1, x)
            let lossless = one * one * one
            let reflected = sqrt(max(0, 1 - lossless.magnitude * lossless.magnitude))
            let s11 = Complex.polar(reflected, (Complex(0, x) / Complex(1, x)).phase) * 0.97 + Complex(0.03)
            return (s11, lossless * pow(10, -1.2 / 20))
        case .cable:
            // 1 m of coax, velocity factor 0.66, loss rising with the root of the frequency.
            let delay = 1.0 / (0.66 * 299_792_458)
            let loss = pow(10, -0.35 * sqrt(f / 1e9) * 2 / 20)  // there and back
            return (.polar(loss, -2 * .pi * f * delay * 2), .zero)
        case .load:
            return (Complex(0.004, 0.002), .zero)
        case .open:
            // A little fringing capacitance, as a real open has.
            let y = Complex(0, 2 * .pi * f * 60e-15 * RF.z0)
            return ((Complex.one - y) / (Complex.one + y), .zero)
        }
    }

    /// A series resonant circuit with a radiation resistance: the usual picture of an antenna
    /// near resonance.
    private static func resonator(_ f: Double, f0: Double, q: Double, ohms: Double) -> Complex {
        let z = Complex(ohms, ohms * q * (f / f0 - f0 / f))
        return (z - Complex(RF.z0)) / (z + Complex(RF.z0))
    }
}

final class SimulatedVNA: VNADevice {
    /// The stock firmware's version; VMATVNA_DEMO_FIRMWARE=open-0.4.0-i4 makes it the open firmware's
    /// instead (pictures of what the app shows for it).
    let identity = DeviceIdentity(model: NanoVNAF2.model, firmware: ProcessInfo.processInfo.environment["VMATVNA_DEMO_FIRMWARE"] ?? "0.6.0",
                                  build: "simulated", serial: "DEMO")
    private var pointAveraging = 1
    var dut = DemoDUT.antenna
    /// Seconds per point. The real analyser takes about 15 ms; the demo is a little quicker.
    var pointTime = 0.004
    /// Readings wobble by about this much, as real ones do.
    var noise = 0.0015

    /// While a calibration is made in demo mode: the standard on the ports, in place of the device.
    var standard: CalStandard?

    private var random = SystemRandomNumberGenerator()
    private let stopLock = NSLock()
    private var stopAsked = false

    /// The analyser's own errors, smooth in frequency: what a raw reading has in it and a
    /// calibration takes out. (The same shapes as the stand-in the Python tests use.)
    static func errors(_ f: Double) -> (e00: Complex, e11: Complex, tracking: Complex, et: Complex, ex: Complex) {
        let x = f / 3e9
        return (Complex.polar(0.05 + 0.03 * x, 2 * .pi * 1.3 * x), Complex.polar(0.08 + 0.05 * x, 2 * .pi * 0.7 * x + 1),
                Complex.polar(0.95 - 0.1 * x, -2 * .pi * 4 * x), Complex.polar(0.9 - 0.2 * x, -2 * .pi * 5 * x),
                Complex.polar(1e-4, 2 * .pi * x))
    }

    /// What is really on the ports at a frequency.
    func truth(_ f: Double) -> (s11: Complex, s21: Complex) {
        switch standard {
        case .open: return (.one, .zero)
        case .short: return (Complex(-1), .zero)
        case .load, .isolation: return (.zero, .zero)
        case .through: return (.zero, .one)
        case nil: return dut.response(f)
        }
    }

    func batteryVolts() throws -> Double { 3.9 }

    // The simulated analyser's own calibration is perfect; these only keep track of it.
    private var calTaken = ["load", "open", "short", "thru"]
    private var calRange = SweepPlan.Segment(start: 50_000, stop: 3_000_000_000, points: 101)
    private var slots: [Int: (taken: [String], range: SweepPlan.Segment)] = [0: (["load", "open", "short", "thru"], .init(start: 50_000, stop: 3_000_000_000, points: 101))]

    func deviceCalibration() throws -> [String] { calTaken }

    func resetCalibration() throws { calTaken = [] }

    func takeStandard(_ standard: CalStandard) throws {
        guard let step = DeviceCal.step(standard) else { throw VNAError.refused("The analyser has no \(standard.rawValue) step") }
        if !calTaken.contains(step) { calTaken = (calTaken + [step]).sorted() }
    }

    func finishCalibration(_ range: SweepPlan.Segment) throws { calRange = range }

    func recall(slot: Int) throws -> (range: SweepPlan.Segment, changed: Bool) {
        guard DeviceCal.slots.contains(slot) else { throw VNAError.refused("The analyser has slots 0 to 6") }
        guard let held = slots[slot] else { return (calRange, false) }
        let changed = held.taken != calTaken || held.range != calRange
        (calTaken, calRange) = held
        return (calRange, changed)
    }

    func save(slot: Int) throws {
        guard DeviceCal.slots.contains(slot) else { throw VNAError.refused("The analyser has slots 0 to 6") }
        slots[slot] = (calTaken, calRange)
    }

    /// Like the firmware it imitates: the stock firmware has no averaging of its own.
    func setPointAveraging(_ n: Int) throws {
        guard identity.kind.hasPointAveraging else { throw VNAError.refused("This firmware doesn't average points on the analyser") }
        pointAveraging = n
    }

    /// As the firmware it plays: the open firmware from 0.4.1 stops within a point.
    func stopScan() {
        guard identity.kind.canStopScan else { return }
        stopLock.lock()
        stopAsked = true
        stopLock.unlock()
    }

    private func takeStop() -> Bool {
        stopLock.lock()
        defer { stopAsked = false; stopLock.unlock() }
        return stopAsked
    }

    func scan(_ s: SweepPlan.Segment, raw: Bool) throws -> Sweep {
        _ = takeStop()  // one asked for before this scan began is for the one before
        var sweep = Sweep(freqs: [], s11: [], s21: [], raw: raw)
        for f in SweepPlan.frequencies(start: Double(s.start), stop: Double(s.stop), points: s.points) {
            var r = truth(Double(f))
            if raw {
                // Uncorrected: the analyser's own errors are still in the reading.
                let e = Self.errors(Double(f))
                let seen = Complex.one - e.e11 * r.s11
                r = (e.e00 + e.tracking * r.s11 / seen, e.ex + e.et * r.s21 / seen)
            }
            sweep.freqs.append(Double(f))
            sweep.s11.append(r.s11 + jitter())
            sweep.s21.append(r.s21 + jitter() * 0.05)
        }
        for _ in 0..<s.points where pointTime > 0 {
            usleep(UInt32(pointTime * 1_000_000))
            if takeStop() { throw VNAError.stopped }
        }
        return sweep
    }

    func restore() throws {}

    /// A made-up screen: the trace of what is "connected" on a dark screen with a grid.
    func screenshot() throws -> Screenshot {
        let (w, h) = Screenshot.size
        var pixels = [UInt16](repeating: 0x0841, count: w * h)
        for y in stride(from: 40, to: h, by: 40) { for x in 0..<w { pixels[y * w + x] = 0x39E7 } }
        for x in stride(from: 80, to: w, by: 80) { for y in 0..<h { pixels[y * w + x] = 0x39E7 } }
        let range = dut.suggestedRange
        for x in 0..<w {
            let f = range.lowerBound + (range.upperBound - range.lowerBound) * Double(x) / Double(w - 1)
            let db = max(RF.db(dut.response(f).s11), -40)
            let y = min(max(Int(40 - db * 10), 0), h - 2)
            pixels[y * w + x] = 0xFFE0
            pixels[(y + 1) * w + x] = 0xFFE0
        }
        return Screenshot(rgb565: pixels.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    }

    private func jitter() -> Complex {
        guard noise > 0 else { return .zero }
        return Complex(Double.random(in: -noise...noise, using: &random), Double.random(in: -noise...noise, using: &random))
    }
}
