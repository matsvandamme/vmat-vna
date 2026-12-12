// What the app says about itself as JSON, for the local API (API.swift).

import Foundation

/// Numbers as JSON can carry them: no infinity (the SWR of a full reflection) and no
/// not-a-number, which become null, and no more digits than mean anything.
enum JSONValue {
    static func number(_ v: Double?, digits: Int = 6) -> Any {
        guard let v, v.isFinite else { return NSNull() }
        let scale = pow(10, Double(digits))
        return (v * scale).rounded() / scale
    }

    static func hz(_ v: Double?) -> Any {
        guard let v, v.isFinite else { return NSNull() }
        return v.rounded()
    }

    static func stretch(_ s: Stretch?) -> Any {
        guard let s else { return NSNull() }
        return ["lower_hz": hz(s.lower), "upper_hz": hz(s.upper), "width_hz": hz(s.width)]
    }

    static func time(_ date: Date) -> String {
        ISO8601DateFormatter.string(from: date, timeZone: .current, formatOptions: [.withInternetDateTime])
    }

    /// One point of a sweep, read every way.
    static func reading(_ r: PointReading, hasS21: Bool) -> [String: Any] {
        var d: [String: Any] = [
            "freq_hz": hz(r.freq), "swr": number(r.swr, digits: 4), "return_loss_db": number(r.returnLoss, digits: 3),
            "impedance_ohm": ["r": number(r.impedance.re, digits: 3), "x": number(r.impedance.im, digits: 3)],
            "s11": [number(r.s11.re), number(r.s11.im)],
        ]
        if let e = RF.seriesElement(reactance: r.impedance.im, at: r.freq), e.value.isFinite {
            d["series_element"] = ["kind": e.kind == "L" ? "inductance_h" : "capacitance_f", "value": e.value, "text": Fmt.element(e.kind, e.value)]
        }
        if hasS21 { d["s21_db"] = number(RF.db(r.s21), digits: 3) }
        return d
    }
}

extension LogQuantity {
    var apiName: String {
        switch self {
        case .swr: return "swr"
        case .returnLoss: return "return_loss_db"
        case .resistance: return "r_ohm"
        case .reactance: return "x_ohm"
        case .s21dB: return "s21_db"
        case .dipFreq: return "dip_freq_hz"
        }
    }

    init?(apiName: String) {
        guard let q = LogQuantity.allCases.first(where: { $0.apiName == apiName }) else { return nil }
        self = q
    }
}

extension Limit.Quantity {
    /// The names the API uses.
    var apiName: String {
        switch self {
        case .swr: return "swr"
        case .s11dB: return "s11_db"
        case .s21dB: return "s21_db"
        }
    }

    init?(apiName: String) {
        guard let q = Limit.Quantity.allCases.first(where: { $0.apiName == apiName }) else { return nil }
        self = q
    }
}

extension VNAModel {
    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    func statusDict() -> [String: Any] {
        var d: [String: Any] = [
            "app": "VMAT VNA", "version": Self.appVersion, "connected": connected, "demo": demo,
            "sweep": ["start_hz": start, "stop_hz": stop, "points": points, "continuous": continuous, "sweeping": sweeping,
                      "averaging": averaging, "averaged_over": averageDepth, "point_averaging": pointAveraging],
            "port_extension": ["on": portExtension.isOn, "delay_s": JSONValue.number(portExtension.delay, digits: 15),
                               "loss_db_at_1ghz": JSONValue.number(portExtension.lossAt1GHz, digits: 4)],
            "calibration": calibrationDict(),
            "making_calibration": calibrating,
            "tuning": tuning,
            "logging": logging,
            "markers": markersList(),
            "limits": ["verdict": verdictName, "switched_on": limits.filter(\.enabled).count],
            "kept_sweeps_shown": references.map(\.name),
        ]
        if let identity {
            let kind = identity.kind
            var device: [String: Any] = ["model": identity.model, "firmware": identity.firmware, "serial": identity.serial,
                                         "open_firmware_image": kind.openImage.map { $0 as Any } ?? NSNull(),
                                         "can": ["own_calibration": kind.hasOwnCalibration, "save_slots": kind.hasSlots,
                                                 "point_averaging": kind.hasPointAveraging, "files": kind.hasFiles]]
            if let battery { device["battery_volts"] = JSONValue.number(battery, digits: 2) }
            d["device"] = device
        }
        if let sweep { d["last_sweep"] = summaryDict(sweep) }
        if let notice { d["message"] = notice.text }
        if !connected, let error { d["connection_error"] = error }
        return d
    }

    var verdictName: String {
        switch verdict {
        case .none: return "none"
        case .pass: return "pass"
        case .fail: return "fail"
        case .incomplete: return "not_judged"
        }
    }

    func calibrationDict() -> [String: Any] {
        var d: [String: Any] = [
            "device_has": deviceCal,
            "sets": calSets.map { ["name": $0.name, "start_hz": $0.start, "stop_hz": $0.stop, "points": $0.points,
                                   "through": $0.hasThrough, "created": $0.created] as [String: Any] },
        ]
        switch calSource {
        case .device: d["in_use"] = "device"
        case let .set(name):
            d["in_use"] = "set"
            d["set"] = name
        }
        return d
    }

    /// What a sweep says as a whole. `swr` and `drop` are the thresholds of the two bandwidths.
    func summaryDict(_ sweep: Sweep, swr limit: Double = 2, drop: Double = 3) -> [String: Any] {
        var d: [String: Any] = [
            "taken": JSONValue.time(sweep.taken), "start_hz": sweep.start, "stop_hz": sweep.stop, "points": sweep.count,
            "has_s21": sweep.hasS21, "outside_device_calibration": sweep.allZero,
        ]
        guard !sweep.allZero, let best = sweep.bestMatch else { return d }
        d["lowest_swr"] = JSONValue.reading(PointReading(index: best, freq: sweep.freqs[best], s11: sweep.s11[best], s21: sweep.s21[best]),
                                            hasS21: sweep.hasS21)
        d["swr_below_\(Fmt.field(limit, maxDecimals: 2))"] = JSONValue.stretch(Analysis.matchBand(sweep, below: limit))
        if limit == 2 { d["swr_below_1.5"] = JSONValue.stretch(Analysis.matchBand(sweep, below: 1.5)) }
        if let peak = Analysis.peakGain(sweep), RF.db(sweep.s21[peak]) > -60 {
            d["s21_peak"] = ["freq_hz": sweep.freqs[peak], "db": JSONValue.number(RF.db(sweep.s21[peak]), digits: 3)]
            d["s21_within_\(Fmt.field(drop, maxDecimals: 1))_db_of_peak"] = JSONValue.stretch(Analysis.passband(sweep, drop: drop))
        }
        return d
    }

    /// Every point of a sweep, in rows.
    func dataDict(_ sweep: Sweep) -> [String: Any] {
        ["columns": ["freq_hz", "s11_re", "s11_im", "s21_re", "s21_im"],
         "rows": sweep.freqs.indices.map { i in
             [sweep.freqs[i], JSONValue.number(sweep.s11[i].re, digits: 9), JSONValue.number(sweep.s11[i].im, digits: 9),
              JSONValue.number(sweep.s21[i].re, digits: 9), JSONValue.number(sweep.s21[i].im, digits: 9)] as [Any]
         }]
    }

    func markersList() -> [[String: Any]] {
        markers.map { marker in
            var d: [String: Any] = ["number": marker.number, "freq_hz": JSONValue.hz(marker.freq), "active": marker.id == activeMarker]
            if let r = reading(for: marker) { d["reading"] = JSONValue.reading(r, hasS21: sweep?.hasS21 ?? false) }
            return d
        }
    }

    func limitsDict() -> [String: Any] {
        ["verdict": verdictName,
         "limits": limits.map { limit -> [String: Any] in
             var d: [String: Any] = ["quantity": limit.quantity.apiName, "side": limit.side.rawValue, "value": limit.value,
                                     "start_hz": limit.start, "stop_hz": limit.stop, "enabled": limit.enabled, "rule": limit.sentence]
             if limit.enabled, let r = limitResults[limit.id] {
                 switch r.state {
                 case .pass: d["result"] = "pass"
                 case .fail: d["result"] = "fail"
                 case let .unknown(why):
                     d["result"] = "not_judged"
                     d["why"] = why
                 }
                 d["worst"] = JSONValue.number(r.worst, digits: 4)
                 d["worst_freq_hz"] = JSONValue.hz(r.worstFreq)
                 d["margin"] = JSONValue.number(r.margin, digits: 4)
             }
             return d
         }]
    }

    /// Limits from the API's JSON. Throws with what is wrong with the first one that is.
    static func limits(from list: [[String: Any]]) throws -> [Limit] {
        try list.enumerated().map { k, d in
            func wrong(_ what: String) -> VNAError { .refused("Limit \(k + 1): \(what)") }
            guard let quantity = (d["quantity"] as? String).flatMap(Limit.Quantity.init(apiName:)) else {
                throw wrong("quantity must be swr, s11_db or s21_db")
            }
            guard let side = (d["side"] as? String).flatMap(Limit.Side.init(rawValue:)) else { throw wrong("side must be below or above") }
            guard let value = d["value"] as? Double, quantity.range.contains(value) else {
                throw wrong("value must be \(Fmt.field(quantity.range.lowerBound, maxDecimals: 2)) to \(Fmt.field(quantity.range.upperBound, maxDecimals: 2))")
            }
            guard let start = d["start_hz"] as? Double, let stop = d["stop_hz"] as? Double,
                  start >= SweepPlan.minHz, stop <= SweepPlan.maxHz, start <= stop else {
                throw wrong("start_hz and stop_hz must be inside \(Fmt.hz(SweepPlan.minHz)) – \(Fmt.hz(SweepPlan.maxHz)), start first")
            }
            return Limit(quantity: quantity, side: side, value: value, start: start, stop: stop, enabled: d["enabled"] as? Bool ?? true)
        }
    }

    func tuneDict() -> [String: Any] {
        var d: [String: Any] = ["tuning": tuning, "band": ["start_hz": tuneStart, "stop_hz": tuneStop],
                                "sweep_width_hz": tuneSpan, "points": tunePoints]
        if let t = tuneReading {
            d["highest_swr_in_band"] = JSONValue.number(t.worstSWR, digits: 4)
            d["highest_swr_at_hz"] = JSONValue.hz(t.worstFreq)
            d["sweep_covers_band"] = t.covered
            d["dip"] = ["freq_hz": JSONValue.hz(t.dipFreq), "swr": JSONValue.number(t.dipSWR, digits: 4),
                        "offset_from_band_centre_hz": JSONValue.hz(t.offset), "in_band": t.dipInBand,
                        "at_edge_of_sweep": t.dipAtEdge] as [String: Any]
        }
        if let first = tuneTrail.first, let last = tuneTrail.last, tuneTrail.count > 1 {
            d["dip_moved_since_start_hz"] = JSONValue.hz(last - first)
            d["sweeps_since_start"] = tuneTrail.count
        }
        return d
    }

    func logDict(quantity: LogQuantity = .swr) -> [String: Any] {
        var d: [String: Any] = ["logging": logging, "readings": logSamples.count, "sweeps_without_reading": logMisses,
                                "interval_s": logInterval, "narrow_sweep": logNarrow]
        switch logTarget {
        case let .frequency(f): d["target"] = ["freq_hz": f]
        case .dip: d["target"] = "dip"
        }
        if let logStarted { d["started"] = JSONValue.time(logStarted) }
        if let logFile { d["file"] = logFile.path }
        if let first = logSamples.first, let last = logSamples.last {
            d["duration_s"] = JSONValue.number(last.time.timeIntervalSince(first.time), digits: 1)
            d["last"] = logRow(last)
        }
        var stats: [String: Any] = [:]
        for q in LogQuantity.allCases {
            guard let s = LogStats.of(logSamples, q) else { continue }
            let digits = q == .dipFreq ? 0 : 4
            stats[q.apiName] = ["min": JSONValue.number(s.min, digits: digits), "max": JSONValue.number(s.max, digits: digits),
                                "mean": JSONValue.number(s.mean, digits: digits), "first": JSONValue.number(s.first, digits: digits),
                                "last": JSONValue.number(s.last, digits: digits)]
        }
        d["stats"] = stats
        return d
    }

    static let logColumns = ["time", "freq_hz", "swr", "return_loss_db", "r_ohm", "x_ohm", "s21_db", "dip_freq_hz"]

    func logRow(_ s: LogSample) -> [Any] {
        [JSONValue.time(s.time), JSONValue.hz(s.freq), JSONValue.number(RF.swr(s.s11), digits: 4),
         JSONValue.number(RF.returnLoss(s.s11), digits: 3), JSONValue.number(RF.impedance(s.s11).re, digits: 3),
         JSONValue.number(RF.impedance(s.s11).im, digits: 3), s.hasS21 ? JSONValue.number(RF.db(s.s21), digits: 3) : NSNull(),
         JSONValue.hz(s.dipFreq)]
    }

    /// What the sweep on the charts says about a filter; nil without S21.
    func filterDict(rejectionAt: [Double] = []) -> [String: Any]? {
        guard let sweep, let r = FilterReading.from(sweep) else { return nil }
        var d: [String: Any] = ["kind": r.kind.rawValue, "peak_hz": JSONValue.hz(r.peakFreq),
                                "insertion_loss_db": JSONValue.number(r.insertionLoss, digits: 3),
                                "centre_hz": JSONValue.hz(r.centre), "q": JSONValue.number(r.q, digits: 2),
                                "ripple_db": JSONValue.number(r.ripple, digits: 3),
                                "passband_return_loss_db": JSONValue.number(r.passbandReturnLoss, digits: 2),
                                "group_delay_at_peak_s": JSONValue.number(r.delayAtPeak, digits: 12),
                                "group_delay_spread_s": JSONValue.number(r.delaySpread, digits: 12)]
        for (name, s) in [("3", r.band3), ("6", r.band6), ("20", r.band20), ("40", r.band40), ("60", r.band60)] {
            d["band_\(name)_db"] = JSONValue.stretch(s)
        }
        if let sf = r.shapeFactor, let over = r.shapeOver { d["shape_factor"] = ["value": JSONValue.number(sf, digits: 3), "over_db": over] }
        if r.kind == .bandStop { d["notch"] = ["freq_hz": JSONValue.hz(r.notchFreq), "depth_db": JSONValue.number(r.notchDepth, digits: 2)] }
        if !rejectionAt.isEmpty {
            d["rejection_db"] = rejectionAt.map { f in ["freq_hz": f, "db": JSONValue.number(FilterReading.rejection(sweep, at: f), digits: 2)] }
        }
        return d
    }

    /// The sweep on the charts read as a cable on port 1.
    func cableDict(velocityFactor vf: Double, knownLength: Double?) -> [String: Any]? {
        guard let sweep, !sweep.allZero else { return nil }
        var d: [String: Any] = ["velocity_factor": vf]
        if let r = CableReading.from(sweep, velocityFactor: vf) {
            d["round_trip_s"] = JSONValue.number(r.roundTrip, digits: 13)
            d["length_m"] = JSONValue.number(r.length, digits: 4)
            d["loss_one_way_db"] = ["db": JSONValue.number(r.loss, digits: 3), "at_hz": JSONValue.hz(r.lossAt)]
            if let knownLength, let factor = CableReading.velocityFactor(roundTrip: r.roundTrip, length: knownLength) {
                d["velocity_factor_from_known_length"] = JSONValue.number(factor, digits: 4)
            }
        }
        if let td = TimeDomain.from(sweep, velocityFactor: vf) {
            d["time_domain"] = ["range_m": JSONValue.number(td.range, digits: 3), "resolution_m": JSONValue.number(td.resolution, digits: 4),
                                "reflections": td.peaks.map { ["distance_m": JSONValue.number($0.distance, digits: 4), "level_db": JSONValue.number($0.level, digits: 2)] }]
        }
        // The impedance along it: about 120 samples out to where it sees, or why it can't.
        if let p = ImpedanceProfile.from(sweep, velocityFactor: vf) {
            let every = max(1, p.distances.count / 120)
            d["impedance_profile"] = ["range_m": JSONValue.number(p.range, digits: 3), "resolution_m": JSONValue.number(p.resolution, digits: 4),
                                      "points": stride(from: 0, to: p.distances.count, by: every).map {
                                          ["distance_m": JSONValue.number(p.distances[$0], digits: 4), "ohms": JSONValue.number(p.ohms[$0], digits: 1)]
                                      }]
        } else {
            d["impedance_profile"] = ["problem": ImpedanceProfile.problem(sweep) ?? "not available"]
        }
        return d
    }

    /// A component on port 1, read at a frequency of the sweep on the charts (the focus if none is given).
    func componentDict(at f: Double?) -> [String: Any]? {
        guard let sweep, !sweep.allZero else { return nil }
        guard let r = f.flatMap(reading(near:)) ?? focus?.reading else { return nil }
        let c = ComponentReading.from(r.s11, at: r.freq)
        func element(_ e: (kind: String, value: Double)?) -> Any {
            e.map { ["kind": $0.kind == "L" ? "inductance_h" : "capacitance_f", "value": $0.value, "text": Fmt.element($0.kind, $0.value)] as [String: Any] } ?? NSNull()
        }
        return ["freq_hz": r.freq, "looks_like": c.kind.rawValue,
                "impedance_ohm": ["r": JSONValue.number(c.z.re, digits: 4), "x": JSONValue.number(c.z.im, digits: 4)],
                "magnitude_ohm": JSONValue.number(c.magnitude, digits: 4), "phase_deg": JSONValue.number(c.phase, digits: 2),
                "series": ["r_ohm": JSONValue.number(c.z.re, digits: 4), "element": element(c.seriesElement)],
                "parallel": ["r_ohm": JSONValue.number(c.parallelR, digits: 4), "element": element(c.parallelElement)],
                "q": JSONValue.number(c.q, digits: 3),
                "resonances": ComponentReading.resonances(sweep).prefix(20).map { ["freq_hz": JSONValue.hz($0.freq), "kind": $0.series ? "series" : "parallel",
                                                                        "r_ohm": JSONValue.number($0.ohms, digits: 3)] }]
    }

    func keptSweepsList() -> [[String: Any]] {
        savedSweeps.map { kept in
            ["name": kept.name, "start_hz": kept.start, "stop_hz": kept.stop, "points": kept.points, "has_s21": kept.hasS21,
             "saved": JSONValue.time(kept.saved), "shown": references.contains { $0.name == kept.name }]
        }
    }
}
