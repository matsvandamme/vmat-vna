// Local JSON API, so scripts (vna.py, the MCP server) can use the analyser while the app owns
// its serial port. Bound to 127.0.0.1 only.
//
// It refuses anything a web page could send: requests carrying an Origin header (browser
// CSRF), a Host other than 127.0.0.1/localhost (DNS rebinding), and POSTs that aren't
// application/json.

import Foundation
import Network

final class APIServer {
    /// A test copy (VMATVNA_DEMO) gets its own port, so it can run beside the installed app.
    static let port: UInt16 = UInt16(ProcessInfo.processInfo.environment["VMATVNA_API_PORT"] ?? "") ?? (Prefs.testCopy ? 53996 : 53006)

    private let model: VNAModel
    private let wizard: CalWizard
    private let queue = DispatchQueue(label: "vmatvna.api")
    private var listener: NWListener?

    init(model: VNAModel, wizard: CalWizard) {
        self.model = model
        self.wizard = wizard
    }

    func start() {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] state in
                let text: String?
                switch state {
                case .ready: text = "http://127.0.0.1:\(Self.port)"
                case let .failed(e): text = "Not running: \(e.localizedDescription)"
                default: text = nil
                }
                if let text { DispatchQueue.main.async { self?.model.apiStatus = text } }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            model.apiStatus = "Not running: \(error.localizedDescription)"
        }
    }

    // MARK: HTTP

    private struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c, Data())
    }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                self.handle(req, c)
            } else if complete || error != nil || buf.count > 1 << 20 {
                c.cancel()
            } else {
                self.receive(c, buf)
            }
        }
    }

    /// Returns nil until the headers and the full Content-Length body have arrived.
    private static func parse(_ buf: Data) -> Request? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buf[..<sep.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = buf[sep.upperBound...]
        guard body.count >= length else { return nil }
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1)
        var query: [String: String] = [:]
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
                query[kv[0]] = kv.count > 1 ? kv[1] : ""
            }
        }
        return Request(method: String(first[0]), path: String(parts.first ?? ""), query: query,
                       headers: headers, body: Data(body.prefix(length)))
    }

    private func send(_ c: NWConnection, _ status: Int, _ obj: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        let reasons = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                       409: "Conflict", 415: "Unsupported Media Type", 504: "Gateway Timeout"]
        let head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Type: application/json\r\n" +
            "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }

    private func handle(_ req: Request, _ c: NWConnection) {
        if req.headers["origin"] != nil {
            return send(c, 403, ["error": "Browser requests are not allowed"])
        }
        let host = (req.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard host == "127.0.0.1" || host == "localhost" else {
            return send(c, 403, ["error": "Bad Host header"])
        }
        var json: [String: Any] = [:]
        if req.method == "POST" {
            guard (req.headers["content-type"] ?? "").hasPrefix("application/json") else {
                return send(c, 415, ["error": "POST bodies must be application/json"])
            }
            if !req.body.isEmpty {
                guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                    return send(c, 400, ["error": "Body must be a JSON object"])
                }
                json = obj
            }
        }
        DispatchQueue.main.async {
            // Each request is answered once: by its route, or by the clock when a sweep never ends.
            var answered = false
            self.route(req, json) { status, obj in
                guard !answered else { return }
                answered = true
                self.send(c, status, obj)
            }
        }
    }

    // MARK: Routes (main thread)

    static let endpoints: [(method: String, path: String, what: String)] = [
        ("GET", "/status", "the analyser, the sweep settings, the calibration in use, markers, limits"),
        ("GET", "/sweep", "the sweep on the charts: what it says, and every point (data=0 leaves the points out)"),
        ("POST", "/sweep", "run a sweep and wait for it: start_hz, stop_hz, points, all optional"),
        ("POST", "/settings", "start_hz, stop_hz, points, continuous, calibration (a set's name, or \"device\"), averaging, port_extension_s, port_extension_loss_db"),
        ("GET", "/analysis", "the sweep on the charts read with your thresholds: swr=2, drop_db=3"),
        ("GET", "/markers", "the markers and their readings"),
        ("POST", "/markers", "replace them: freqs_hz, or lowest_swr, or swr_edges"),
        ("GET", "/limits", "the limits and whether the sweep keeps to each"),
        ("POST", "/limits", "replace them: limits [{quantity, side, value, start_hz, stop_hz}]"),
        ("GET", "/tune", "the band being tuned for and what the sweep says about it"),
        ("POST", "/tune", "on, and optionally start_hz, stop_hz, sweep_width_hz, points"),
        ("GET", "/sweeps", "the kept sweeps"),
        ("GET", "/sweeps/data", "one kept sweep's points: name"),
        ("POST", "/sweeps/keep", "keep the sweep on the charts: name"),
        ("POST", "/sweeps/show", "show a kept sweep on the charts, or hide it: name, on"),
        ("POST", "/sweeps/delete", "delete a kept sweep: name"),
        ("GET", "/calibration", "the sets, the one in use, and the calibration being made"),
        ("POST", "/calibration/start", "start making one: name, start_hz, stop_hz, points, through, replace; or on_device, save_slot"),
        ("POST", "/calibration/measure", "measure the standard that is on the port now: standard"),
        ("POST", "/calibration/save", "keep the finished calibration, and use it"),
        ("POST", "/calibration/cancel", "abandon the calibration being made"),
        ("POST", "/calibration/delete", "delete a set: name"),
        ("GET", "/filter", "the sweep read as a filter from S21: kind, loss, bandwidths, Q, shape, ripple, delay; at=f1,f2 for rejection"),
        ("POST", "/port_extension/measure", "set the port extension from the sweep on the charts, taken with an open or short at the cable's end"),
        ("GET", "/cable", "the sweep read as a cable on port 1: length, loss, reflections along it, and its impedance along it from a sweep from 50 kHz; vf=0.66, length_m"),
        ("GET", "/component", "a component on port 1: series and parallel equivalents, Q, resonances; at=freq_hz"),
        ("GET", "/log", "the log: what it follows, how many readings, and their lowest, highest, mean and last"),
        ("GET", "/log/data", "the log's readings: rows=500 at most, thinned evenly, by=swr keeps each stretch's extremes"),
        ("POST", "/log/start", "start a log: freq_hz (or none for the dip), interval_s (0: every sweep), narrow"),
        ("POST", "/log/stop", "stop the log; its CSV file stays"),
        ("POST", "/device/recall", "load one of the analyser's save slots and use its calibration: slot 0 to 6 (0 to 4 on a NanoVNA-H)"),
        ("POST", "/device/save", "keep the analyser's own calibration in a save slot: slot 0 to 6 (0 to 4 on a NanoVNA-H)"),
        ("GET", "/screenshot", "the analyser's own screen: PNG, base64"),
        ("GET", "/device/files", "the files on the analyser's drive (open firmware from 0.5.3): name and size of each, free_bytes"),
        ("GET", "/device/files/{name}", "one of them: name, size, text (null when it isn't text), base64"),
        ("DELETE", "/device/files/{name}", "delete one from the analyser's drive; the files left"),
    ]

    private func route(_ req: Request, _ json: [String: Any], reply: @escaping (Int, Any) -> Void) {
        let m = model
        func bad(_ msg: String) { reply(400, ["error": msg]) }
        func refused(_ msg: String) { reply(409, ["error": msg]) }
        /// A number, not a true or false (JSON's booleans arrive as numbers too).
        func number(_ key: String) -> Double? {
            guard let n = json[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        /// A whole number that fits; anything else is refused below rather than rounded or trapped.
        func integer(_ key: String) -> Int? {
            guard let d = number(key), d == d.rounded(), abs(d) < 1e9 else { return nil }
            return Int(d)
        }
        // A count or a slot that isn't a whole number is a mistake to point out, not to guess at:
        // "slot": 0.9 must not quietly become slot 0.
        for key in ["points", "slot", "save_slot", "averaging", "point_averaging"] where json[key] != nil && integer(key) == nil {
            return bad("\(key) must be a whole number")
        }
        for key in ["start_hz", "stop_hz", "freq_hz", "interval_s", "sweep_width_hz", "port_extension_s", "port_extension_loss_db", "swr_edges"]
            where json[key] != nil && number(key) == nil {
            return bad("\(key) must be a number")
        }
        /// Why the analyser's files can't be reached now; nil when they can.
        func filesProblem() -> String? {
            if m.demo { return "Demo mode's simulated analyser keeps no files" }
            guard m.connected, let kind = m.identity?.kind else { return "The analyser isn't connected" }
            guard kind.hasFiles else { return "The analyser's firmware keeps no files the app can reach: the open firmware does, from 0.5.3" }
            return nil
        }
        func filesReply(_ list: (files: [AnalyserFile], free: Int)) -> [String: Any] {
            ["files": list.files.map { ["name": $0.name, "size": $0.size] as [String: Any] }, "free_bytes": list.free]
        }
        /// The sweep on the charts, as /sweep gives it.
        func sweepReply(_ sweep: Sweep, data: Bool, swr: Double = 2, drop: Double = 3) -> [String: Any] {
            var d = m.summaryDict(sweep, swr: swr, drop: drop)
            d["calibration"] = m.calSource == .device ? "device" : m.calSource.stored
            d["limits"] = m.limitsDict()
            if data { d["data"] = m.dataDict(sweep) }
            return d
        }

        switch (req.method, req.path) {
        case ("GET", "/status"):
            reply(200, m.statusDict())

        case ("GET", "/sweep"):
            guard let sweep = m.sweep else { return refused("No sweep yet") }
            reply(200, sweepReply(sweep, data: req.query["data"] != "0"))

        case ("POST", "/sweep"):
            let points = integer("points")
            let wantData = json["data"] as? Bool ?? true
            // Long enough for the slowest sweep, and for one that is already running to end first.
            let patience = 30 + Double(points ?? m.points) * 0.06
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { reply(504, ["error": "The sweep didn't finish in \(Int(patience)) s"]) }
            m.sweepOnce(start: number("start_hz"), stop: number("stop_hz"), points: points) { result in
                switch result {
                case let .success(sweep): reply(200, sweepReply(sweep, data: wantData))
                case let .failure(error): refused(error.localizedDescription)
                }
            }

        case ("POST", "/settings"):
            guard m.connected else { return refused("The analyser isn't connected") }
            // Everything checked first, then the calibration, range and points changed as one.
            var source: CalSource?
            if let name = json["calibration"] as? String {
                if name == "device" {
                    source = .device
                } else if m.calSets.contains(where: { $0.name == name }) {
                    source = .set(name)
                } else {
                    return refused("There is no calibration named “\(name)”")
                }
            }
            if let points = integer("points"), !(SweepPlan.minPoints...1601).contains(points) {
                return bad("points must be \(SweepPlan.minPoints) to 1601")
            }
            if let problem = m.change(calibration: source, start: number("start_hz"), stop: number("stop_hz"), points: integer("points")) {
                return refused(problem)
            }
            if let continuous = json["continuous"] as? Bool { m.setContinuous(continuous) }
            if let n = integer("averaging") {
                guard SweepAverager.choices.contains(n) else { return bad("averaging must be 1, 2, 4, 8 or 16") }
                m.setAveraging(n)
            }
            if let n = integer("point_averaging") {
                guard FirmwareKind.pointAveragingChoices.contains(n) else { return bad("point_averaging must be 1, 2, 4, 8 or 16") }
                guard m.identity?.kind.hasPointAveraging == true else {
                    return refused("The analyser's firmware doesn't average points itself: the open firmware does, from image 3")
                }
                m.setPointAveraging(n)
            }
            if number("port_extension_s") != nil || number("port_extension_loss_db") != nil {
                var e = m.portExtension
                if let d = number("port_extension_s") { e.delay = d }
                if let l = number("port_extension_loss_db") { e.lossAt1GHz = l }
                m.setPortExtension(e)
            }
            reply(200, m.statusDict())

        case ("GET", "/analysis"):
            guard let sweep = m.sweep else { return refused("No sweep yet") }
            let swr = Double(req.query["swr"] ?? "") ?? 2, drop = Double(req.query["drop_db"] ?? "") ?? 3
            guard swr > 1, swr <= 50, drop > 0, drop <= 60 else { return bad("swr must be above 1, drop_db above 0") }
            reply(200, sweepReply(sweep, data: false, swr: swr, drop: drop))

        case ("GET", "/markers"):
            reply(200, ["markers": m.markersList()])

        case ("POST", "/markers"):
            if let freqs = json["freqs_hz"] as? [NSNumber] {
                guard freqs.count <= VNAModel.maxMarkers else { return bad("There can be \(VNAModel.maxMarkers) markers") }
                m.setMarkers(freqs.map(\.doubleValue))
            } else if json["lowest_swr"] as? Bool == true {
                guard let best = m.sweep.flatMap({ s in s.bestMatch.map { s.freqs[$0] } }) else { return refused("No sweep yet") }
                m.setMarkers([best])
            } else if let limit = number("swr_edges") {
                guard let sweep = m.sweep else { return refused("No sweep yet") }
                guard let band = Analysis.matchBand(sweep, below: limit) else { return refused("The SWR doesn't go below \(Fmt.field(limit, maxDecimals: 2)) in this sweep") }
                m.setMarkers([band.lower, band.upper].compactMap { $0 })
            } else {
                return bad("Give freqs_hz: [...], or lowest_swr: true, or swr_edges: 2")
            }
            reply(200, ["markers": m.markersList()])

        case ("GET", "/limits"):
            reply(200, m.limitsDict())

        case ("POST", "/limits"):
            guard let list = json["limits"] as? [[String: Any]], list.count <= VNAModel.maxLimits else {
                return bad("Give limits: [{quantity, side, value, start_hz, stop_hz}], at most \(VNAModel.maxLimits)")
            }
            do {
                m.setLimits(try VNAModel.limits(from: list))
                reply(200, m.limitsDict())
            } catch {
                bad(error.localizedDescription)
            }

        case ("GET", "/tune"):
            reply(200, m.tuneDict())

        case ("POST", "/tune"):
            if number("start_hz") != nil || number("stop_hz") != nil {
                m.setTuneBand(start: number("start_hz") ?? m.tuneStart, stop: number("stop_hz") ?? m.tuneStop)
            }
            if let width = number("sweep_width_hz") { m.setTuneSpan(width) }
            if let points = integer("points") {
                guard VNAModel.tunePointChoices.contains(points) else { return bad("points must be 51, 101 or 201") }
                m.setTunePoints(points)
            }
            if let on = json["on"] as? Bool {
                if on {
                    guard m.connected, !m.calibrating else { return refused("The analyser isn't free to tune with") }
                    m.startTuning()
                    guard m.tuning else { return refused(m.message ?? "Tuning couldn't start") }
                } else {
                    m.stopTuning()
                }
            }
            reply(200, m.tuneDict())

        case ("GET", "/sweeps"):
            m.refreshSavedSweeps()
            reply(200, ["sweeps": m.keptSweepsList()])

        case ("GET", "/sweeps/data"):
            guard let name = req.query["name"], let kept = try? SweepStore.load(name) else { return refused("There is no kept sweep of that name") }
            var d = m.summaryDict(kept)
            d["name"] = name
            d["data"] = m.dataDict(kept)
            reply(200, d)

        case ("POST", "/sweeps/keep"):
            let name = (json["name"] as? String) ?? SweepStore.freeName(among: m.savedSweeps.map(\.name))
            guard m.keepSweep(as: name) else { return refused(m.message ?? "The sweep couldn't be kept") }
            reply(200, ["kept": name.trimmingCharacters(in: .whitespaces), "sweeps": m.keptSweepsList()])

        case ("POST", "/sweeps/show"):
            guard let name = json["name"] as? String, m.savedSweeps.contains(where: { $0.name == name }) else {
                return refused("There is no kept sweep of that name")
            }
            let on = json["on"] as? Bool ?? true
            m.showReference(name, on)
            guard m.references.contains(where: { $0.name == name }) == on else { return refused(m.message ?? "It couldn't be shown") }
            reply(200, ["sweeps": m.keptSweepsList()])

        case ("POST", "/sweeps/delete"):
            guard let name = json["name"] as? String, m.savedSweeps.contains(where: { $0.name == name }) else {
                return refused("There is no kept sweep of that name")
            }
            m.deleteSavedSweep(name)
            reply(200, ["sweeps": m.keptSweepsList()])

        case ("GET", "/calibration"):
            m.refreshCalSets()
            var d = m.calibrationDict()
            d["making"] = wizard.stateDict()
            reply(200, d)

        case ("POST", "/calibration/start"):
            let onDevice = json["on_device"] as? Bool ?? false
            guard let name = (json["name"] as? String) ?? (onDevice ? "" : nil) else {
                return bad("Give name, and optionally start_hz, stop_hz, points, through, replace; or on_device: true and save_slot")
            }
            let slot = integer("save_slot")
            let problem = wizard.begin(name: name, start: number("start_hz") ?? SweepPlan.minHz, stop: number("stop_hz") ?? SweepPlan.maxHz,
                                       points: integer("points") ?? (onDevice ? 101 : 1001), through: json["through"] as? Bool ?? false,
                                       replacing: json["replace"] as? Bool ?? false, onDevice: onDevice, slot: slot)
            if let problem { return refused(problem) }
            reply(200, wizard.stateDict())

        case ("POST", "/calibration/measure"):
            guard let standard = (json["standard"] as? String).flatMap(CalStandard.init(rawValue:)) else {
                return bad("Give standard: open, short, load, isolation or through")
            }
            guard wizard.showing, wizard.stage == .standards else { return refused("No calibration is being made. Start one first.") }
            if wizard.run.measurements[standard] != nil { wizard.redo(from: standard) }  // measured before: again, and the ones after it
            guard wizard.run.next == standard else {
                return refused("The next standard is \(wizard.run.next?.rawValue ?? "none: the calibration is complete"), not \(standard.rawValue)")
            }
            // Up to four tries, five seconds apart, while a standard settles.
            let patience = 4 * (60 + Double(wizard.run.points) * 0.12) + 15
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { reply(504, ["error": "The measurement didn't finish in \(Int(patience)) s"]) }
            wizard.measureNext { problem in
                if let problem { refused(problem) } else { reply(200, self.wizard.stateDict()) }
            }

        case ("POST", "/calibration/save"):
            guard wizard.showing, wizard.stage == .standards else { return refused("No calibration is being made") }
            guard wizard.run.complete else { return refused("Not every standard is measured: next is \(wizard.run.next?.rawValue ?? "?")") }
            if wizard.run.onDevice {
                let slot = wizard.saveSlot
                wizard.save { problem in
                    if let problem { return refused(problem) }
                    reply(200, ["saved": "the analyser's own", "slot": slot.map { $0 as Any } ?? NSNull(), "calibration": m.calibrationDict()])
                }
                return
            }
            let name = wizard.run.name
            wizard.save()
            if wizard.showing { return refused(wizard.problem ?? "The calibration couldn't be saved") }
            reply(200, ["saved": name, "calibration": m.calibrationDict()])

        case ("POST", "/calibration/cancel"):
            if wizard.showing { wizard.cancel() }
            reply(200, wizard.stateDict())

        case ("POST", "/calibration/delete"):
            guard let name = json["name"] as? String, m.calSets.contains(where: { $0.name == name }) else {
                return refused("There is no calibration of that name")
            }
            m.deleteCalibration(name)
            reply(200, m.calibrationDict())

        case ("GET", "/filter"):
            let at = (req.query["at"] ?? "").split(separator: ",").compactMap { Double($0) }
            guard let d = m.filterDict(rejectionAt: at) else { return refused(FilterReading.problem(m.sweep) ?? "This sweep can't be read as a filter") }
            reply(200, d)

        case ("POST", "/port_extension/measure"):
            if let problem = m.portExtensionFromSweep() { return refused(problem) }
            reply(200, m.statusDict()["port_extension"] ?? NSNull())

        case ("GET", "/cable"):
            let vf = Double(req.query["vf"] ?? "") ?? Shared.cableSetup.velocityFactor
            guard vf > 0, vf <= 1 else { return bad("vf must be above 0 and at most 1") }
            guard let d = m.cableDict(velocityFactor: vf, knownLength: Double(req.query["length_m"] ?? "")) else { return refused("No sweep yet") }
            reply(200, d)

        case ("GET", "/component"):
            guard let d = m.componentDict(at: Double(req.query["at"] ?? "")) else { return refused("No sweep yet") }
            reply(200, d)

        case ("GET", "/log"):
            reply(200, m.logDict())

        case ("GET", "/log/data"):
            let rows = min(max(Int(req.query["rows"] ?? "") ?? 500, 4), 5000)
            let by = (req.query["by"]).flatMap(LogQuantity.init(apiName:)) ?? .swr
            let shown = LogThinning.thin(m.logSamples, to: rows, by: by)
            reply(200, ["columns": VNAModel.logColumns, "rows": shown.map(m.logRow), "of_readings": m.logSamples.count])

        case ("POST", "/log/start"):
            let target: LogTarget = number("freq_hz").map { .frequency($0) } ?? .dip
            if let problem = m.startLogging(target, interval: number("interval_s") ?? 0, narrow: json["narrow"] as? Bool ?? false) {
                return refused(problem)
            }
            reply(200, m.logDict())

        case ("POST", "/log/stop"):
            m.stopLogging()
            reply(200, m.logDict())

        case ("POST", "/device/recall"), ("POST", "/device/save"):
            guard let slot = integer("slot"), DeviceCal.slots.contains(slot) else { return bad("Give slot: \(DeviceCal.slots.lowerBound) to \(DeviceCal.slots.upperBound)") }
            let done: (Bool, String) -> Void = { ok, text in
                ok ? reply(200, ["done": text, "calibration": m.calibrationDict(), "sweep": m.statusDict()["sweep"] ?? NSNull()]) : refused(text)
            }
            if req.path == "/device/recall" { m.recallSlot(slot, completion: done) } else { m.saveSlot(slot, completion: done) }

        case ("GET", "/screenshot"):
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { reply(504, ["error": "The screen wasn't read in 60 s"]) }
            m.screenshot { result in
                switch result {
                case let .success(png):
                    reply(200, ["width": Screenshot.size.width, "height": Screenshot.size.height, "png_base64": png.base64EncodedString()])
                case let .failure(error): refused(error.localizedDescription)
                }
            }

        case ("GET", "/device/files"):
            if let problem = filesProblem() { return refused(problem) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { reply(504, ["error": "The analyser's drive wasn't read in 20 s"]) }
            m.analyserFiles { result in
                switch result {
                case let .success(list): reply(200, filesReply(list))
                case let .failure(error): refused(error.localizedDescription)
                }
            }

        case (_, let path) where path.hasPrefix("/device/files/"):
            guard req.method == "GET" || req.method == "DELETE" else { return reply(405, ["error": "Wrong method for \(path)"]) }
            let name = String(path.dropFirst("/device/files/".count)).removingPercentEncoding ?? ""
            if let problem = filesProblem() { return refused(problem) }
            // A file of about 200 KB takes 25 s to come over; a delete waits for the flash.
            let patience: Double = req.method == "GET" ? 90 : 30
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { reply(504, ["error": "The analyser didn't answer in \(Int(patience)) s"]) }
            // The name goes to the analyser's shell only as the analyser listed it, so nothing else
            // typed into the address can reach the shell. The drive's names ignore case.
            m.analyserFiles { listed in
                let list: (files: [AnalyserFile], free: Int)
                switch listed {
                case let .success(l): list = l
                case let .failure(error): return refused(error.localizedDescription)
                }
                guard let file = list.files.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    return refused("There is no file named “\(name)” on the analyser")
                }
                if req.method == "GET" {
                    m.fetchAnalyserFile(file) { result in
                        switch result {
                        case let .success(bytes):
                            reply(200, ["name": file.name, "size": bytes.count, "base64": Data(bytes).base64EncodedString(),
                                        "text": String(bytes: bytes, encoding: .utf8).map { $0 as Any } ?? NSNull()])
                        case let .failure(error): refused(error.localizedDescription)
                        }
                    }
                    return
                }
                m.deleteAnalyserFile(file.name) { result in
                    if case let .failure(error) = result { return refused(error.localizedDescription) }
                    m.analyserFiles { after in
                        var d = (try? after.get()).map(filesReply) ?? [:]
                        d["deleted"] = file.name
                        reply(200, d)
                    }
                }
            }

        default:
            if Self.endpoints.contains(where: { $0.path == req.path }) {
                reply(405, ["error": "Wrong method for \(req.path)"])
            } else {
                reply(404, ["error": "Unknown endpoint \(req.path)"])
            }
        }
    }
}
