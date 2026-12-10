// Logging over time: one reading taken from each sweep (or one every so often), kept in
// memory for the timeline chart and written to a CSV file as it comes. Foundation only.

import Foundation

/// What a log follows.
enum LogTarget: Equatable {
    /// The reading at one frequency.
    case frequency(Double)
    /// The dip: wherever the lowest SWR of the sweep is.
    case dip

    var title: String {
        switch self {
        case let .frequency(f): return "at \(Fmt.hz(f, maxDecimals: 6))"
        case .dip: return "at the dip"
        }
    }
}

/// One reading of a log.
struct LogSample: Equatable {
    var time: Date
    /// Where the reading was taken: the point of the sweep nearest the frequency, or the dip.
    var freq: Double
    var s11: Complex
    var s21: Complex
    var hasS21: Bool
    /// The lowest SWR of the sweep and where it was, whatever the target.
    var dipFreq: Double
    var dipSWR: Double

    /// The reading a sweep gives for a target. nil when the sweep has nothing there: it is
    /// empty, all zeros, or doesn't reach the frequency.
    static func from(_ sweep: Sweep, target: LogTarget, at time: Date = Date()) -> LogSample? {
        guard !sweep.isEmpty, !sweep.allZero, let best = sweep.bestMatch else { return nil }
        let i: Int
        switch target {
        case .dip:
            i = best
        case let .frequency(f):
            // Half a step of tolerance beyond the ends: a narrow sweep around f always counts.
            let step = sweep.count > 1 ? (sweep.stop - sweep.start) / Double(sweep.count - 1) : 0
            guard f >= sweep.start - step / 2, f <= sweep.stop + step / 2, let near = sweep.index(nearest: f) else { return nil }
            i = near
        }
        return LogSample(time: time, freq: sweep.freqs[i], s11: sweep.s11[i], s21: sweep.s21[i], hasS21: sweep.hasS21,
                         dipFreq: sweep.freqs[best], dipSWR: RF.swr(sweep.s11[best]))
    }
}

/// A quantity the timeline can show.
enum LogQuantity: String, CaseIterable, Identifiable {
    case swr, returnLoss, resistance, reactance, s21dB, dipFreq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .swr: return "SWR"
        case .returnLoss: return "Return loss"
        case .resistance: return "Resistance"
        case .reactance: return "Reactance"
        case .s21dB: return "S21 gain"
        case .dipFreq: return "Dip frequency"
        }
    }

    /// NaN where the sample has no such value (S21 without a through).
    func value(_ s: LogSample) -> Double {
        switch self {
        case .swr: return RF.swr(s.s11)
        case .returnLoss: return RF.returnLoss(s.s11)
        case .resistance: return RF.impedance(s.s11).re
        case .reactance: return RF.impedance(s.s11).im
        case .s21dB: return s.hasS21 ? RF.db(s.s21) : .nan
        case .dipFreq: return s.dipFreq
        }
    }

    func text(_ v: Double) -> String {
        guard v.isFinite else { return v.isNaN ? "–" : "∞" }
        switch self {
        case .swr: return Fmt.swr(v)
        case .returnLoss, .s21dB: return Fmt.db(v, decimals: 2) + " dB"
        case .resistance, .reactance: return TraceKind.resistance.text(v)
        case .dipFreq: return Fmt.hz(v, maxDecimals: 6)
        }
    }
}

/// What a stretch of a log says about one quantity.
struct LogStats: Equatable {
    var count: Int
    var min: Double
    var max: Double
    var mean: Double
    var first: Double
    var last: Double

    /// Over the samples that have a finite value. nil when none has.
    static func of(_ samples: [LogSample], _ q: LogQuantity) -> LogStats? {
        let values = samples.map(q.value).filter(\.isFinite)
        guard let first = values.first, let last = values.last else { return nil }
        return LogStats(count: values.count, min: values.min() ?? first, max: values.max() ?? first,
                        mean: values.reduce(0, +) / Double(values.count), first: first, last: last)
    }
}

enum LogFile {
    static var directory: URL { Prefs.supportDirectory.appendingPathComponent("logs", isDirectory: true) }

    static let header = "time,unix_s,freq_hz,swr,return_loss_db,r_ohm,x_ohm,s21_db,s11_re,s11_im,dip_freq_hz,dip_swr"

    /// A number for the file: empty where there is none, so spreadsheets leave a gap.
    private static func cell(_ v: Double, _ format: String) -> String {
        v.isFinite ? String(format: format, v) : ""
    }

    static func line(_ s: LogSample) -> String {
        let z = RF.impedance(s.s11)
        let iso = ISO8601DateFormatter.string(from: s.time, timeZone: .current, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        return [iso, String(format: "%.3f", s.time.timeIntervalSince1970), String(format: "%.0f", s.freq),
                cell(RF.swr(s.s11), "%.5f"), cell(RF.returnLoss(s.s11), "%.4f"), cell(z.re, "%.4f"), cell(z.im, "%.4f"),
                s.hasS21 ? cell(RF.db(s.s21), "%.4f") : "", String(format: "%.9g", s.s11.re), String(format: "%.9g", s.s11.im),
                String(format: "%.0f", s.dipFreq), cell(s.dipSWR, "%.5f")].joined(separator: ",")
    }

    /// A name for a new log file: the time it started.
    static func name(for start: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "log \(f.string(from: start)).csv"
    }
}

/// At most `limit` samples out of many, for a chart or a reply: evenly spread, with the
/// highest and lowest value of each stretch kept so a spike isn't lost.
enum LogThinning {
    static func thin(_ samples: [LogSample], to limit: Int, by q: LogQuantity) -> [LogSample] {
        guard samples.count > limit, limit >= 4 else { return samples }
        let buckets = limit / 2
        var out: [LogSample] = []
        out.reserveCapacity(limit + 2)
        for b in 0..<buckets {
            let lo = b * samples.count / buckets, hi = (b + 1) * samples.count / buckets
            guard hi > lo else { continue }
            let slice = samples[lo..<hi]
            let finite = slice.filter { q.value($0).isFinite }
            guard let low = finite.min(by: { q.value($0) < q.value($1) }), let high = finite.max(by: { q.value($0) < q.value($1) }) else {
                out.append(slice[slice.startIndex])
                continue
            }
            if low.time <= high.time { out.append(low); if high != low { out.append(high) } } else { out.append(high); out.append(low) }
        }
        return out
    }
}
