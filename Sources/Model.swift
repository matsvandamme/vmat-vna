// App state. Published state lives on the main thread; the analyser is touched only on
// `queue`, so sweeps and everything else never interleave on the wire.

import AppKit
import Foundation

/// Something the app tells you in its status line.
struct Notice: Equatable {
    enum Kind { case done, warning }
    var text: String
    var kind: Kind
    var id = UUID()
}

/// Where the correction of a sweep comes from.
enum CalSource: Equatable, Hashable {
    /// The analyser's own calibration: it corrects before it answers.
    case device
    /// A set kept on this Mac, applied to raw readings.
    case set(String)

    var stored: String {
        switch self {
        case .device: return ""
        case let .set(name): return name
        }
    }
}

/// What the app knows about a calibration set without loading its readings into the views.
struct CalInfo: Equatable, Identifiable {
    var name: String
    var start: Double
    var stop: Double
    var points: Int
    var hasThrough: Bool
    var created: String

    var id: String { name }
    var summary: String { "\(Fmt.hz(start, maxDecimals: 3)) – \(Fmt.hz(stop, maxDecimals: 3)), \(points) points" }
}

struct Marker: Identifiable, Equatable {
    var id = UUID()
    var number: Int
    var freq: Double
}

/// A kept sweep on the charts, behind the live one.
struct Reference: Identifiable, Equatable {
    var name: String
    var sweep: Sweep
    /// Which of the reference colours and line patterns it is drawn in.
    var style: Int

    var id: String { name }
}

/// One point of a sweep, with what it says.
struct PointReading: Equatable {
    var index: Int
    var freq: Double
    var s11: Complex
    var s21: Complex

    var swr: Double { RF.swr(s11) }
    var returnLoss: Double { RF.returnLoss(s11) }
    var impedance: Complex { RF.impedance(s11) }
}

final class VNAModel: ObservableObject {
    static let pointChoices = [51, 101, 201, 401, 801, 1601]
    static let maxMarkers = 8
    static let maxReferences = 4
    static let maxLimits = 12
    static let maxBands = 4
    static let tunePointChoices = [51, 101, 201]

    /// Where the local API answers, or why it doesn't (API.swift sets it).
    @Published var apiStatus = "Starting…"

    // Demo mode: a simulated analyser (Simulator.swift) stands in for the real one. Never
    // remembered between launches, and no serial port is opened while it's on.
    @Published private(set) var demo = Prefs.startInDemo
    @Published private(set) var demoDUT = Prefs.startDUT

    // Connection
    @Published private(set) var identity: DeviceIdentity?
    @Published private(set) var connecting = false
    @Published var error: String?
    @Published private(set) var selectedPort = ""
    /// The analysers found on USB, by port, for choosing between two.
    @Published private(set) var analyserPorts: [(port: String, model: AnalyserModel)] = []
    @Published private(set) var battery: Double?
    /// What the analyser has measured for its own calibration.
    @Published private(set) var deviceCal: [String] = []

    // The sweep to run
    @Published private(set) var start: Double
    @Published private(set) var stop: Double
    @Published private(set) var points: Int
    @Published private(set) var continuous = false

    // The sweep that ran
    @Published private(set) var sweeping = false
    @Published private(set) var progress = 0.0
    @Published private(set) var sweep: Sweep? { didSet { judge() } }

    // After calibration: the reference plane moved out along a cable, and averaging.
    @Published private(set) var portExtension: PortExtension
    @Published private(set) var averaging: Int
    /// How many sweeps the one on the charts is the mean of.
    @Published private(set) var averageDepth = 0

    // Calibration
    @Published private(set) var calSource: CalSource
    @Published private(set) var calSets: [CalInfo] = []

    /// A calibration is being made: ordinary sweeps wait, the analyser belongs to the wizard.
    @Published private(set) var calibrating = false
    /// A new firmware is going over USB: nothing else uses the analyser meanwhile.
    @Published private(set) var updatingFirmware = false
    @Published private(set) var calProgress = 0.0

    // Markers
    @Published private(set) var markers: [Marker] = []
    @Published var activeMarker: UUID?

    // Tuning: a narrow, quick, continuous sweep around the band an antenna is trimmed for.
    @Published private(set) var tuning = false
    @Published private(set) var tuneStart: Double
    @Published private(set) var tuneStop: Double
    /// How wide the sweep is while tuning, and how many points it has.
    @Published private(set) var tuneSpan: Double
    @Published private(set) var tunePoints: Int
    /// Where the dip was at each sweep since tuning started.
    @Published private(set) var tuneTrail: [Double] = []

    // Kept sweeps, and the ones shown on the charts to compare against.
    @Published private(set) var savedSweeps: [SavedSweepInfo] = []
    @Published private(set) var references: [Reference] = []

    // Limits, and what the sweep on the charts says about each one that is switched on.
    @Published private(set) var limits: [Limit]
    @Published private(set) var limitResults: [UUID: LimitResult] = [:]

    /// Bands of your own, beside the built-in ones.
    @Published private(set) var bands: [Band]

    // Logging over time: a reading from each sweep, or one every so often.
    @Published private(set) var logging = false
    @Published private(set) var logTarget = LogTarget.dip
    /// Seconds between readings; 0 takes one from every sweep.
    @Published private(set) var logInterval = 0.0
    /// The sweep is narrowed to the frequency being logged, for several readings a second.
    @Published private(set) var logNarrow = false
    @Published private(set) var logSamples: [LogSample] = []
    @Published private(set) var logStarted: Date?
    @Published private(set) var logFile: URL?
    /// Sweeps since the log started that had nothing at the target.
    @Published private(set) var logMisses = 0

    /// What the app has to tell you: a warning or a refusal, or word that something was done.
    /// Shown in the status line under the charts.
    @Published var notice: Notice?
    /// A warning. (Setting nil clears whatever is showing.)
    var message: String? {
        get { notice?.text }
        set { notice = newValue.map { Notice(text: $0, kind: .warning) } }
    }

    /// Word that something was done. It goes away by itself after a few seconds.
    func note(_ text: String) {
        let notice = Notice(text: text, kind: .done)
        self.notice = notice
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.notice?.id == notice.id { self?.notice = nil }
        }
    }

    var connected: Bool { identity != nil }
    /// A real analyser is plugged in (found among the ports), whether or not demo mode is on.
    var analyserFound: Bool { !selectedPort.isEmpty }
    var centre: Double { (start + stop) / 2 }
    var span: Double { stop - start }

    private let queue = DispatchQueue(label: "vmatvna.serial")
    private var device: (any VNADevice)?  // queue only
    private var timer: Timer?
    private var ports: [String] = []
    private var portDevices: [String: USBDevice] = [:]
    /// Ports that answered as another model; skipped until they disappear.
    private var otherModelPorts: Set<String> = []
    private var nextRetry = Date.distantPast
    private var nextBattery = Date.distantPast
    /// Counts connections and demo switches, so a reply from the device before is dropped.
    private var deviceEpoch = 0
    private let cancelLock = NSLock()
    /// Counts sweeps started and dropped, under cancelLock: a sweep whose number isn't this one
    /// any more was stopped or replaced, and what it measures is thrown away.
    private var sweepGeneration = 0
    /// The analyser the sweep is scanning on, under cancelLock, so a stop can reach it.
    private var scanning: (any VNADevice)?
    /// Set to stop the measurement of a calibration standard part-way.
    private var calCancelled = false
    /// The calibration set in use and its error terms, loaded once per file.
    private var loadedSet: (set: CalibrationSet, terms: CalibrationSet.Terms, modified: Date?)?
    /// The sweep to go back to when tuning stops.
    private var beforeTuning: (start: Double, stop: Double, points: Int)?
    /// The same for a log that narrowed the sweep, and the log's open file.
    private var beforeLogging: (start: Double, stop: Double, points: Int)?
    private var logHandle: FileHandle?
    private var nextLogDue = Date.distantPast
    /// Continuous sweeping was switched on by the log, and goes off with it.
    private var logStartedContinuous = false
    /// The local API's requests for a sweep, answered with the next one that completes.
    private var sweepWaiters: [(Result<Sweep, Error>) -> Void] = []
    private var averager = SweepAverager()
    /// Several settings are changing together: one sweep afterwards, not one for each.
    private var batching = false
    private var changedWhileBatching = false

    init() {
        let d = Prefs.store
        // The analyser connected last: its range until one connects.
        if let model = d.string(forKey: "analyserModel").flatMap(AnalyserModel.init(rawValue:)), !Prefs.startInDemo {
            SweepPlan.analyser = model
        }
        let savedStart = d.object(forKey: "start") as? Double ?? 800e6
        let savedStop = d.object(forKey: "stop") as? Double ?? 940e6
        if Prefs.startInDemo {
            start = Prefs.startDUT.suggestedRange.lowerBound
            stop = Prefs.startDUT.suggestedRange.upperBound
        } else {
            start = min(max(savedStart, SweepPlan.minHz), SweepPlan.maxHz)
            stop = min(max(savedStop, SweepPlan.minHz), SweepPlan.maxHz)
        }
        points = Self.pointChoices.contains(d.integer(forKey: "points")) ? d.integer(forKey: "points") : 201
        calSource = (d.string(forKey: "calSource")).flatMap { $0.isEmpty ? nil : CalSource.set($0) } ?? .device
        portExtension = (d.string(forKey: "portExtension")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode(PortExtension.self, from: $0) } ?? PortExtension()
        let averageOver = SweepAverager.choices.contains(d.integer(forKey: "averaging")) ? d.integer(forKey: "averaging") : 1
        averaging = averageOver
        averager.count = averageOver
        // The band tuned for: the European 868 MHz band until another is chosen.
        let band = (d.object(forKey: "tuneStart") as? Double ?? 863e6, d.object(forKey: "tuneStop") as? Double ?? 870e6)
        tuneStart = band.0
        tuneStop = band.1
        tuneSpan = d.object(forKey: "tuneSpan") as? Double ?? Self.tuneSpan(for: band.0, band.1)
        tunePoints = Self.tunePointChoices.contains(d.integer(forKey: "tunePoints")) ? d.integer(forKey: "tunePoints") : 101
        limits = LimitCheck.decode(d.string(forKey: "limits"))
        bands = (d.string(forKey: "bands")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([Band].self, from: $0) } ?? []
        refreshCalSets()
        refreshSavedSweeps()
        for name in d.stringArray(forKey: "shownSweeps") ?? [] where savedSweeps.contains(where: { $0.name == name }) {
            showReference(name, true)
        }
        // A set that has gone since last time: back to the analyser's own calibration.
        if case let .set(name) = calSource, !calSets.contains(where: { $0.name == name }) { calSource = .device }
        // Never chosen yet: the newest set kept on this Mac, if there is one. It was made on
        // purpose, and it says what range it holds for, which the analyser's own doesn't.
        if d.object(forKey: "calSource") == nil, !Prefs.startInDemo, let newest = calSets.max(by: { $0.created < $1.created }) {
            calSource = .set(newest.name)
        }
        refreshPorts()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Connection

    /// Finds the analyser among the serial ports. Only a port whose USB device names itself one
    /// (Serial.swift, USBDevice.analyserModel) is ever opened: opening another board's port can
    /// reset it. With two plugged in, the one chosen last (Analyser › Connect To), else the first.
    func refreshPorts() {
        // A test copy never sees, so never opens, a real port, unless VMATVNA_PORT names one.
        if Prefs.testCopy, Prefs.testPort == nil { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        let found = names.filter { $0.hasPrefix("cu.usbmodem") }.sorted().map { "/dev/" + $0 }
        if found != ports {
            // A port that just appeared belongs to a device that's still starting up: give it a moment.
            if !Set(found).subtracting(ports).isEmpty { nextRetry = max(nextRetry, Date().addingTimeInterval(1.5)) }
            ports = found
            otherModelPorts.formIntersection(found)
        }
        // Look up ports without USB details again: right after a device appears they can be missing.
        portDevices = portDevices.filter { ports.contains($0.key) }
        for p in ports where portDevices[p] == nil {
            if let d = usbDevice(p) { portDevices[p] = d }
        }
        let analysers = ports.compactMap { p in portDevices[p]?.analyserModel.map { (port: p, model: $0) } }
            .filter { !otherModelPorts.contains($0.port) && (Prefs.testPort == nil || $0.port == Prefs.testPort) }
        if analysers.map(\.port) != analyserPorts.map(\.port) { analyserPorts = analysers }
        if connected, !demo, ports.contains(selectedPort) { return }
        let preferred = Prefs.store.string(forKey: "analyserPort")
        let analyser = (analysers.first { $0.port == preferred } ?? analysers.first)?.port ?? ""
        if analyser != selectedPort { selectedPort = analyser }
    }

    /// Analyser › Connect To: the analyser on this port from now on, when two are plugged in.
    func chooseAnalyser(port: String) {
        Prefs.store.set(port, forKey: "analyserPort")
        guard port != selectedPort, analyserPorts.contains(where: { $0.port == port }) else { return }
        if connected, !demo {
            // A sweep under way stops rather than the choice being lost, and the analyser let go
            // is left as it was found, as when the app quits: its own range, its correction on.
            stopSweeping()
            queue.async { try? self.device?.restore() }
            dropConnection("Changing to the analyser on \(port.replacingOccurrences(of: "/dev/cu.", with: ""))")
        }
        selectedPort = port
        nextRetry = Date()
    }

    private func tick() {
        refreshPorts()
        if !connected, !connecting, Date() >= nextRetry {
            if demo { open("") } else if analyserFound { open(selectedPort) }
        }
        if connected, !demo, !ports.contains(selectedPort) { dropConnection("The analyser was unplugged") }
        if connected, !sweeping, !updatingFirmware, Date() >= nextBattery { readBattery() }
        // A log with an interval sweeps when its next reading is due.
        if logging, connected, !continuous, !sweeping, !calibrating, Date() >= nextLogDue { runSweep() }
    }

    private func open(_ path: String) {
        connecting = true
        let (demo, dut, epoch, pointAvg) = (self.demo, demoDUT, deviceEpoch, pointAveraging)
        let model = portDevices[path]?.analyserModel ?? .f2
        queue.async {
            do {
                let dev: any VNADevice
                if demo {
                    let sim = SimulatedVNA()
                    sim.dut = dut
                    dev = sim
                } else if model == .h {
                    dev = try NanoVNAH(shell: try SerialShell(path: path))
                } else {
                    dev = try NanoVNAF2(shell: try SerialShell(path: path))
                }
                let cal = try dev.deviceCalibration()
                let volts = try dev.batteryVolts()
                // The open firmware forgets its averaging at power-off: give it the app's.
                if dev.identity.kind.hasPointAveraging { try dev.setPointAveraging(pointAvg) }
                self.device = dev
                DispatchQueue.main.async {
                    // Demo mode was switched on or off while this was connecting: drop it.
                    guard epoch == self.deviceEpoch else {
                        self.queue.async { if self.device === dev { self.device = nil } }
                        return
                    }
                    self.connecting = false
                    self.plan(for: dev.identity.analyser)
                    self.identity = dev.identity
                    self.deviceCal = cal
                    self.battery = demo ? nil : volts
                    self.nextBattery = Date().addingTimeInterval(30)
                    self.error = nil
                    // Something to look at straight away.
                    self.runSweep()
                }
            } catch {
                DispatchQueue.main.async {
                    guard epoch == self.deviceEpoch else { return }
                    self.connecting = false
                    self.error = error.localizedDescription
                    if case VNAError.wrongModel = error { self.otherModelPorts.insert(path) }
                    self.nextRetry = Date().addingTimeInterval(2)
                }
            }
        }
    }

    /// Plans for this analyser from now on: its range, its scans, its slots. A range outside it
    /// is brought inside.
    private func plan(for analyser: AnalyserModel) {
        Prefs.store.set(analyser.rawValue, forKey: "analyserModel")
        guard analyser != SweepPlan.analyser else { return }
        SweepPlan.analyser = analyser
        if start >= SweepPlan.maxHz {
            // Wholly above it (2.4 GHz on the H): its whole range rather than a sliver at the top.
            applyRange(start: SweepPlan.minHz, stop: SweepPlan.maxHz, remember: false)
        } else if start < SweepPlan.minHz || stop > SweepPlan.maxHz {
            applyRange(start: start, stop: stop, remember: false)
        }
    }

    private func dropConnection(_ why: String) {
        deviceEpoch += 1
        identity = nil
        battery = nil
        sweeping = false
        continuous = false
        error = why
        nextRetry = Date().addingTimeInterval(2)
        queue.async { self.device = nil }
        if tuning { stopTuning() }  // nothing sweeps now; this puts the range back
        if logging { stopLogging() }  // what was logged stays in its file
        answerWaiters(.failure(VNAError.io(why)))
    }


    /// Writes a new firmware as update.bin on the analyser's drive over USB and restarts the
    /// analyser, whose bootloader installs it; the connection drops and comes back by itself with
    /// the new firmware. Where the firmware can (FirmwareKind.canUpdateOverUSB): the others take it
    /// from the drive in update mode (FirmwareUpdater). progress: 0 to 1, on the main queue;
    /// completion: nil once the analyser is restarting, or why not (nothing installed then).
    func updateFirmware(_ data: [UInt8], progress: @escaping (Double) -> Void, completion: @escaping (String?) -> Void) {
        guard connected, !demo, let kind = identity?.kind else { return completion("No analyser is connected") }
        guard kind.canUpdateOverUSB else { return completion("This firmware can't take an update over USB") }
        guard !calibrating, !updatingFirmware else { return completion("The analyser is busy: finish the calibration first") }
        if let problem = FirmwareFile.problem(data) { return completion(problem) }
        if tuning { stopTuning() }
        if logging { stopLogging() }
        continuous = false
        dropSweep()
        updatingFirmware = true
        let epoch = deviceEpoch
        // After the sweep that was stopped: the queue runs one thing at a time.
        queue.async {
            var why: String?
            do {
                guard let device = self.device else { throw VNAError.io("The analyser was disconnected") }
                var shown = -1
                try device.updateFirmware(data) { p in
                    let percent = Int(p * 100)
                    guard percent != shown else { return }
                    shown = percent
                    DispatchQueue.main.async { progress(p) }
                }
                try device.restart()
            } catch {
                why = error.localizedDescription
            }
            DispatchQueue.main.async {
                self.updatingFirmware = false
                if why == nil, epoch == self.deviceEpoch {
                    self.dropConnection("The analyser is restarting to install the new firmware")
                }
                completion(why)
            }
        }
    }

    /// The NanoVNA-H into its chip's DFU loader, for a firmware written with dfu-util
    /// (FirmwareUpdate.swift); the connection ends as it goes.
    func enterDFU(completion: @escaping (String?) -> Void) {
        guard connected, !demo, identity?.analyser == .h else { return completion("No NanoVNA-H is connected") }
        guard !calibrating, !updatingFirmware else { return completion("The analyser is busy: finish the calibration first") }
        if tuning { stopTuning() }
        if logging { stopLogging() }
        continuous = false
        dropSweep()
        updatingFirmware = true
        let epoch = deviceEpoch
        queue.async {
            var why: String?
            do {
                guard let device = self.device else { throw VNAError.io("The analyser was disconnected") }
                try device.enterDFU()
            } catch {
                why = error.localizedDescription
            }
            DispatchQueue.main.async {
                self.updatingFirmware = false
                if why == nil, epoch == self.deviceEpoch {
                    self.dropConnection("The NanoVNA-H is in DFU mode for a new firmware")
                }
                completion(why)
            }
        }
    }

    private func readBattery() {
        nextBattery = Date().addingTimeInterval(30)
        guard !demo else { return }
        let epoch = deviceEpoch
        queue.async {
            guard let volts = try? self.device?.batteryVolts() else { return }
            DispatchQueue.main.async { if epoch == self.deviceEpoch { self.battery = volts } }
        }
    }

    /// Before the app quits: the analyser gets its own sweep range and correction back.
    func shutdown() {
        if logging { stopLogging() }
        dropSweep()
        queue.sync { try? self.device?.restore() }
    }

    // MARK: Demo mode

    /// Switches between the simulated analyser and looking for a real one. Refused while a real
    /// analyser is connected: there is nothing to try out that the real one can't show.
    func setDemo(_ on: Bool) {
        guard on != demo else { return }
        if on, connected { message = "Demo mode is for when no analyser is connected"; return }
        if tuning { stopTuning() }
        if logging { stopLogging() }
        dropSweep()
        deviceEpoch += 1
        connecting = false
        identity = nil
        battery = nil
        sweeping = false
        continuous = false
        sweep = nil
        markers = []
        activeMarker = nil
        error = nil
        notice = nil
        tuning = false
        beforeTuning = nil
        tuneTrail = []
        if logging { stopLogging() }
        answerWaiters(.failure(VNAError.io("The analyser was changed")))
        demo = on
        queue.async { self.device = nil }
        if on {
            calSource = .device
            setRange(start: demoDUT.suggestedRange.lowerBound, stop: demoDUT.suggestedRange.upperBound)
        } else {
            // Back to the real analyser's own settings, as they were before demo mode.
            let d = Prefs.store
            start = min(max(d.object(forKey: "start") as? Double ?? 800e6, SweepPlan.minHz), SweepPlan.maxHz)
            stop = min(max(d.object(forKey: "stop") as? Double ?? 940e6, start + 1000), SweepPlan.maxHz)
            points = Self.pointChoices.contains(d.integer(forKey: "points")) ? d.integer(forKey: "points") : 201
            let saved = d.string(forKey: "calSource") ?? ""
            calSource = saved.isEmpty || !calSets.contains(where: { $0.name == saved }) ? .device : .set(saved)
        }
        nextRetry = .distantPast
    }

    func setDemoDUT(_ dut: DemoDUT) {
        guard dut != demoDUT else { return }
        demoDUT = dut
        guard demo else { return }
        queue.async { (self.device as? SimulatedVNA)?.dut = dut }
        markers = []
        activeMarker = nil
        let before = (start, stop)
        setRange(start: dut.suggestedRange.lowerBound, stop: dut.suggestedRange.upperBound)
        if (start, stop) == before { settingsChanged() }  // the same band, another device on it
    }

    // MARK: The sweep range

    /// Why the sweep can't be changed by hand now, or nil: tuning and a narrow log set it.
    var sweepLock: String? {
        if tuning { return "Tuning sets the sweep now. Stop tuning first (⌘.)." }
        if logging, logNarrow { return "The log has narrowed the sweep to its frequency. Stop the log first." }
        return nil
    }

    /// Sets the range, kept inside the analyser's band with the stop above the start.
    func setRange(start newStart: Double, stop newStop: Double) {
        if let lock = sweepLock { message = lock; return }
        applyRange(start: newStart, stop: newStop, remember: !demo)
    }

    func setPoints(_ n: Int) {
        if let lock = sweepLock { message = lock; return }
        applyPoints(n, remember: true)
    }

    /// The range without asking: for tuning, the log and the analyser's own calibration.
    /// `remember`: kept for the next launch (a visit such as tuning's isn't).
    private func applyRange(start newStart: Double, stop newStop: Double, remember: Bool) {
        var a = min(max(newStart.rounded(), SweepPlan.minHz), SweepPlan.maxHz)
        var b = min(max(newStop.rounded(), SweepPlan.minHz), SweepPlan.maxHz)
        if a > b { swap(&a, &b) }
        if b - a < 1000 {  // too narrow to tell the points apart: open it to 1 kHz
            b = min(a + 1000, SweepPlan.maxHz)
            a = b - 1000
        }
        guard a != start || b != stop else { return }
        start = a
        stop = b
        if remember {
            Prefs.store.set(a, forKey: "start")
            Prefs.store.set(b, forKey: "stop")
        }
        settingsChanged()
    }

    private func applyPoints(_ n: Int, remember: Bool) {
        guard n != points, n >= SweepPlan.minPoints else { return }
        points = n
        if remember { Prefs.store.set(n, forKey: "points") }
        settingsChanged()
    }

    /// What is on the charts no longer matches what was asked for: sweep again, abandoning a
    /// sweep that is under way.
    private func settingsChanged() {
        averager.reset()
        averageDepth = 0
        if batching { changedWhileBatching = true; return }
        guard connected, !calibrating else { return }
        // The sweep in progress is for the old settings: drop it, and sweep again behind it.
        if sweeping { dropSweep(answer: false) }
        runSweep()
    }

    /// The ranges zoomed from, to go back to.
    private var rangeHistory: [(start: Double, stop: Double)] = []
    var canZoomBack: Bool { !rangeHistory.isEmpty }

    /// Sweeps a range picked on a chart, remembering the one before.
    func zoom(to a: Double, _ b: Double) {
        if let lock = sweepLock { message = lock; return }
        rangeHistory.append((start, stop))
        if rangeHistory.count > 20 { rangeHistory.removeFirst() }
        setRange(start: min(a, b), stop: max(a, b))
    }

    /// Twice the span, about the same centre.
    func zoomOut() { zoom(to: centre - span, centre + span) }

    func zoomBack() {
        guard let last = rangeHistory.popLast() else { return }
        setRange(start: last.start, stop: last.stop)
    }

    func setCentre(_ f: Double) { setRange(start: f - span / 2, stop: f + span / 2) }
    func setSpan(_ s: Double) { setRange(start: centre - abs(s) / 2, stop: centre + abs(s) / 2) }

    // MARK: Sweeping

    private func isCurrent(_ generation: Int) -> Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return generation == sweepGeneration
    }

    private func setScanning(_ device: (any VNADevice)?) {
        cancelLock.lock()
        scanning = device
        cancelLock.unlock()
    }

    /// Drops the sweep in progress at once: the controls are free, and the charts keep what they
    /// had. The analyser is asked to stop as well: the open firmware stops within a point, the
    /// stock firmware finishes the scan it is on out of sight, and the next sweep waits for it.
    /// `answer`: tell the API calls waiting for this sweep that it stopped; not when another
    /// sweep follows at once and answers them.
    private func dropSweep(answer: Bool = true) {
        cancelLock.lock()
        sweepGeneration += 1
        let device = scanning
        cancelLock.unlock()
        device?.stopScan()
        guard sweeping else { return }
        sweeping = false
        progress = 0
        if answer { answerWaiters(.failure(VNAError.refused("The sweep was stopped"))) }
    }

    func setContinuous(_ on: Bool) {
        guard on != continuous else { return }
        if !on, tuning { return stopTuning() }
        continuous = on
        if on { if connected, !sweeping { runSweep() } } else { dropSweep() }
    }

    /// Stops what is running: the sweep in progress, continuous sweeping, and tuning.
    func stopSweeping() {
        if tuning { return stopTuning() }
        continuous = false
        dropSweep()
    }

    /// Runs one sweep with the current range, points and calibration.
    func runSweep() {
        guard connected, !sweeping, !calibrating, !updatingFirmware else { return }
        if let problem = SweepPlan.problem(start: start, stop: stop, points: points) {
            refuse(problem)
            return
        }
        var correction: (set: CalibrationSet, terms: CalibrationSet.Terms)?
        if case let .set(name) = calSource {
            do {
                let loaded = try calibration(name)
                if let here = identity, let why = loaded.set.problem(on: here) { throw CalError.range(why) }
                guard loaded.set.covers(start, stop) else {
                    throw CalError.range("Calibration “\(name)” covers \(Fmt.hz(loaded.set.start, maxDecimals: 3)) to "
                        + "\(Fmt.hz(loaded.set.stop, maxDecimals: 3)). Choose a range inside it, or another calibration.")
                }
                correction = (loaded.set, loaded.terms)
            } catch {
                refuse(error.localizedDescription)
                return
            }
        }
        let plan = SweepPlan.segments(start: start, stop: stop, points: points)
        let epoch = deviceEpoch
        sweeping = true
        progress = 0
        cancelLock.lock()
        sweepGeneration += 1
        let generation = sweepGeneration
        cancelLock.unlock()
        queue.async {
            // Dropped while it waited for the sweep before it: nothing to do.
            guard self.isCurrent(generation) else { return }
            defer { self.setScanning(nil) }
            do {
                guard let device = self.device else { throw VNAError.io("Not connected") }
                self.setScanning(device)
                var total = Sweep(freqs: [], s11: [], s21: [], raw: correction != nil)
                for (k, segment) in plan.enumerated() {
                    guard self.isCurrent(generation) else { break }
                    let part: Sweep
                    do { part = try device.scan(segment, raw: correction != nil) } catch VNAError.stopped { break }
                    total.freqs += part.freqs
                    total.s11 += part.s11
                    total.s21 += part.s21
                    let done = Double(k + 1) / Double(plan.count)
                    DispatchQueue.main.async { if epoch == self.deviceEpoch, self.isCurrent(generation) { self.progress = done } }
                }
                let complete = total.count == plan.reduce(0) { $0 + $1.points }
                var result: Sweep?
                if complete { result = try correction.map { try $0.set.apply(total, terms: $0.terms) } ?? total }
                let interpolated = correction?.set.interpolates(total.freqs) ?? false
                DispatchQueue.main.async {
                    // A dropped sweep's readings, or the last of a link that has gone: not shown.
                    guard epoch == self.deviceEpoch, self.isCurrent(generation) else { return }
                    self.finish(result, interpolated: interpolated)
                    self.idleIfDone()
                }
            } catch {
                DispatchQueue.main.async {
                    guard epoch == self.deviceEpoch, self.isCurrent(generation) else { return }
                    self.fail(error)
                    self.idleIfDone()
                }
            }
        }
    }

    /// No sweep follows straight away: the analyser may go back to its own sweeping.
    private func idleIfDone() {
        guard !continuous, !tuning, !sweeping, !calibrating else { return }
        queue.async { try? self.device?.idle() }
    }

    /// A sweep that can't be run as asked: nothing goes on by itself after that.
    private func refuse(_ why: String) {
        continuous = false
        answerWaiters(.failure(VNAError.refused(why)))
        if tuning { stopTuning() }
        if logging { stopLogging() }
        message = why
    }

    private func answerWaiters(_ result: Result<Sweep, Error>) {
        let waiting = sweepWaiters
        sweepWaiters = []
        for answer in waiting { answer(result) }
    }

    /// For the local API: one sweep, over a new range or with other points if given, handed
    /// over when it is complete. While sweeping continuously that is the next one to finish.
    func sweepOnce(start newStart: Double? = nil, stop newStop: Double? = nil, points newPoints: Int? = nil,
                   completion: @escaping (Result<Sweep, Error>) -> Void) {
        func no(_ why: String) { completion(.failure(VNAError.refused(why))) }
        guard connected else { return no("The analyser isn't connected") }
        guard !calibrating else { return no("A calibration is being made in the app") }
        let changes = newStart != nil || newStop != nil || newPoints != nil
        if changes, let lock = sweepLock { return no(lock) }
        if changes, logging { return no("A log is running in the app on this sweep. Stop it first, or sweep without changing the range.") }
        if case let .set(name) = calSource, let set = calSets.first(where: { $0.name == name }),
           (newStart ?? start) < set.start || (newStop ?? stop) > set.stop {
            return no("Calibration “\(name)” covers \(Fmt.hz(set.start, maxDecimals: 3)) to \(Fmt.hz(set.stop, maxDecimals: 3)). Choose a range inside it, or another calibration.")
        }
        if let n = newPoints, !(SweepPlan.minPoints...(Self.pointChoices.last ?? 1601)).contains(n) {
            return no("A sweep has \(SweepPlan.minPoints) to \(Self.pointChoices.last ?? 1601) points")
        }
        sweepWaiters.append(completion)
        together {
            if newStart != nil || newStop != nil { setRange(start: newStart ?? start, stop: newStop ?? stop) }
            if let newPoints { setPoints(newPoints) }
        }
        // (Refused already, and answered: nothing left to start.)
        if !sweeping, !sweepWaiters.isEmpty { runSweep() }
    }

    private func finish(_ measured: Sweep?, interpolated: Bool) {
        sweeping = false
        // nil: stopped part-way. What was on the charts stays.
        guard let measured else { return answerWaiters(.failure(VNAError.refused("The sweep was stopped"))) }
        let result = averager.add(portExtension.apply(measured))
        averageDepth = averager.depth
        sweep = result
        if result.allZero {
            refuse("Every reading is zero: \(Fmt.hz(start, maxDecimals: 3)) to \(Fmt.hz(stop, maxDecimals: 3)) is outside "
                + "the analyser's own calibration. Choose a calibration kept on this Mac, or calibrate the analyser for this range.")
        } else if notice?.kind == .warning, notice?.text.hasPrefix("Every reading is zero") == true {
            notice = nil
        }
        answerWaiters(.success(result))
        if logging { takeLogReading(result) }
        if tuning, let reading = tuneReading {
            tuneTrail.append(reading.dipFreq)
            if tuneTrail.count > 240 { tuneTrail.removeFirst(tuneTrail.count - 240) }
        }
        if continuous { runSweep() }
    }

    private func fail(_ error: Error) {
        sweeping = false
        continuous = false
        // A calibration that doesn't fit is a refusal; anything else means the link is gone.
        if error is CalError {
            refuse(error.localizedDescription)
        } else {
            dropConnection(error.localizedDescription)
        }
    }

    // MARK: Making a calibration

    /// From here until endCalibration the analyser measures standards, not sweeps.
    func beginCalibration() {
        stopSweeping()
        answerWaiters(.failure(VNAError.refused("A calibration was started in the app")))
        calibrating = true
        calProgress = 0
    }

    func endCalibration() {
        cancelMeasurement()
        calibrating = false
        let epoch = deviceEpoch
        queue.async {
            (self.device as? SimulatedVNA)?.standard = nil
            // A calibration in the analyser that was abandoned has emptied its own: say what it holds now.
            guard let list = try? self.device?.deviceCalibration() else { return }
            DispatchQueue.main.async { if epoch == self.deviceEpoch, list != self.deviceCal { self.deviceCal = list } }
        }
        runSweep()
    }

    /// Stops the measurement of a standard: between scans, and the analyser itself where its
    /// firmware listens (a scan from open firmware 0.4.1, its own calibration step from 0.4.2).
    func cancelMeasurement() {
        cancelLock.lock()
        calCancelled = true
        let device = scanning
        cancelLock.unlock()
        device?.stopScan()
    }

    /// Measures one standard: `sweeps` raw sweeps over the run's points, averaged. In demo
    /// mode the simulated analyser gets that standard on its ports first. The result arrives
    /// on the main thread; nil for a measurement that was cancelled.
    func measure(_ standard: CalStandard, for run: CalibrationRun, sweeps: Int = 2,
                 completion: @escaping (Result<CalMeasurement?, Error>) -> Void) {
        guard connected, calibrating else { return completion(.failure(VNAError.io("The analyser isn't connected"))) }
        // In the analyser: one scan of the whole range, which its step then copies; the first
        // standard empties its old calibration.
        let onDevice = run.onDevice
        let startsOver = onDevice && run.measurements.isEmpty
        let plan = onDevice ? [SweepPlan.Segment(start: Int(run.start.rounded()), stop: Int(run.stop.rounded()), points: run.points)]
                            : SweepPlan.segments(start: run.start, stop: run.stop, points: run.points)
        let epoch = deviceEpoch
        calProgress = 0
        cancelLock.lock()
        calCancelled = false
        cancelLock.unlock()
        queue.async {
            let sim = self.device as? SimulatedVNA
            sim?.standard = standard
            defer { sim?.standard = nil }
            defer { self.setScanning(nil) }
            do {
                guard let device = self.device else { throw VNAError.io("The analyser isn't connected") }
                self.setScanning(device)
                if startsOver { try device.resetCalibration() }
                var taken: [Sweep] = []
                for n in 0..<sweeps {
                    var whole = Sweep(freqs: [], s11: [], s21: [], raw: true)
                    for (k, segment) in plan.enumerated() {
                        self.cancelLock.lock()
                        let stop = self.calCancelled
                        self.cancelLock.unlock()
                        if stop { return DispatchQueue.main.async { completion(.success(nil)) } }
                        let part = try device.scan(segment, raw: true)
                        whole.freqs += part.freqs
                        whole.s11 += part.s11
                        whole.s21 += part.s21
                        let done = Double(n * plan.count + k + 1) / Double(sweeps * plan.count)
                        DispatchQueue.main.async { if epoch == self.deviceEpoch { self.calProgress = done } }
                    }
                    taken.append(whole)
                }
                let result = CalMeasurement.average(taken, of: standard)
                // The analyser copies its last scan, which was of this standard.
                if onDevice, result != nil { try device.takeStandard(standard) }
                DispatchQueue.main.async {
                    guard epoch == self.deviceEpoch else { return completion(.failure(VNAError.io("The analyser was disconnected"))) }
                    completion(result.map { .success($0) } ?? .failure(VNAError.io("The sweeps didn't cover the same points")))
                }
            } catch VNAError.stopped {
                // Cancelled, and the analyser stopped part-way: the standard isn't taken.
                DispatchQueue.main.async { completion(.success(nil)) }
            } catch {
                DispatchQueue.main.async {
                    if epoch == self.deviceEpoch { self.dropConnection(error.localizedDescription) }
                    completion(.failure(error))
                }
            }
        }
    }

    /// Finishes a calibration made in the analyser, keeps it in a save slot if one is given,
    /// and uses it: the app then sweeps the range it was made for. The result arrives on the
    /// main thread; nil when it worked.
    func finishDeviceCalibration(_ run: CalibrationRun, slot: Int?, completion: @escaping (String?) -> Void) {
        guard connected, calibrating else { return completion("The analyser isn't connected") }
        let range = SweepPlan.Segment(start: Int(run.start.rounded()), stop: Int(run.stop.rounded()), points: run.points)
        let epoch = deviceEpoch
        queue.async {
            let result = Result { () throws -> ([String], String?) in
                guard let device = self.device else { throw VNAError.io("The analyser isn't connected") }
                try device.finishCalibration(range)
                // A firmware without storage (the open firmware's image 3) refuses the slot: the
                // calibration is made and in use all the same.
                var unsaved: String?
                if let slot {
                    do { try device.save(slot: slot) } catch let VNAError.refused(why) { unsaved = why }
                }
                return (try device.deviceCalibration(), unsaved)
            }
            DispatchQueue.main.async {
                guard epoch == self.deviceEpoch else { return completion("The analyser was disconnected") }
                switch result {
                case let .success((list, unsaved)):
                    self.deviceCal = list
                    self.useDeviceRange(range)
                    if let unsaved {
                        self.note("The analyser's own calibration is made and now in use, but not kept in slot \(slot ?? 0): \(unsaved)")
                    } else {
                        self.note("The analyser's own calibration is made" + (slot.map { " and kept in slot \($0)" } ?? "") + ". It is now in use.")
                    }
                    completion(nil)
                case let .failure(error):
                    completion(error.localizedDescription)
                }
            }
        }
    }

    /// The analyser's own calibration over its range, in use, with the app sweeping that range.
    private func useDeviceRange(_ range: SweepPlan.Segment) {
        calSource = .device
        if !demo { Prefs.store.set("", forKey: "calSource") }
        loadedSet = nil
        together {
            applyRange(start: Double(range.start), stop: Double(range.stop), remember: !demo)
            // The analyser's calibration has its own points; the app's choices are near enough.
            applyPoints(Self.pointChoices.min { abs($0 - range.points) < abs($1 - range.points) } ?? points, remember: true)
            changedWhileBatching = true  // the correction changed, even if the range didn't
        }
    }

    /// Loads one of the analyser's save slots and uses its calibration. The result arrives on
    /// the main thread: what happened, in words, and whether it worked.
    func recallSlot(_ slot: Int, completion: ((Bool, String) -> Void)? = nil) {
        func done(_ ok: Bool, _ text: String) {
            if ok { note(text) } else { message = text }
            completion?(ok, text)
        }
        guard connected, !calibrating, sweepLock == nil else { return done(false, sweepLock ?? "The analyser isn't free for that now") }
        guard DeviceCal.slots.contains(slot) else { return done(false, SweepPlan.analyser.slotsText) }
        stopSweeping()
        let epoch = deviceEpoch
        queue.async {
            let result = Result { () throws -> ((range: SweepPlan.Segment, changed: Bool), [String]) in
                guard let device = self.device else { throw VNAError.io("The analyser isn't connected") }
                let r = try device.recall(slot: slot)
                return (r, try device.deviceCalibration())
            }
            DispatchQueue.main.async {
                guard epoch == self.deviceEpoch else { return done(false, "The analyser was disconnected") }
                switch result {
                case let .success((r, list)):
                    self.deviceCal = list
                    let range = "\(Fmt.hz(Double(r.range.start), maxDecimals: 3)) – \(Fmt.hz(Double(r.range.stop), maxDecimals: 3))"
                    if r.changed {
                        self.useDeviceRange(r.range)
                        done(true, "Recalled slot \(slot): the analyser's own calibration over \(range), now in use.")
                    } else {
                        // Nothing loaded: the calibration in use and the sweep stay as they were.
                        self.settingsChanged()
                        done(true, "Slot \(slot) is empty, or holds what the analyser has loaded already (\(range)). Nothing changed.")
                    }
                case let .failure(error):
                    done(false, error.localizedDescription)
                }
            }
        }
    }

    /// Keeps the analyser's own calibration in one of its save slots, replacing what it held.
    func saveSlot(_ slot: Int, completion: ((Bool, String) -> Void)? = nil) {
        func done(_ ok: Bool, _ text: String) {
            if ok { note(text) } else { message = text }
            completion?(ok, text)
        }
        guard connected, !calibrating else { return done(false, "The analyser isn't free for that now") }
        guard DeviceCal.slots.contains(slot) else { return done(false, SweepPlan.analyser.slotsText) }
        let epoch = deviceEpoch
        queue.async {
            let result = Result { try self.device?.save(slot: slot) }
            DispatchQueue.main.async {
                guard epoch == self.deviceEpoch else { return done(false, "The analyser was disconnected") }
                switch result {
                case .success: done(true, "The analyser's own calibration is kept in slot \(slot)")
                case let .failure(error): done(false, error.localizedDescription)
                }
            }
        }
    }

    /// Keeps a finished set, and uses it.
    func saveCalibration(_ set: CalibrationSet) throws {
        try CalibrationStore.save(set)
        loadedSet = nil
        refreshCalSets()
        calSource = .set(set.name)
        if !demo { Prefs.store.set(set.name, forKey: "calSource") }
        note("Saved calibration “\(set.name)”. It is now in use.")
    }

    func deleteCalibration(_ name: String) {
        do {
            try CalibrationStore.delete(name)
            if calSource == .set(name) { setCalSource(.device) }
            if loadedSet?.set.name == name { loadedSet = nil }
            refreshCalSets()
            note("Deleted calibration “\(name)”")
        } catch {
            message = "Couldn't delete “\(name)”: \(error.localizedDescription)"
        }
    }

    // MARK: Calibration

    /// Looks at the calibration sets on disk (the app's own, or made by vna.py).
    func refreshCalSets() {
        let sets = CalibrationStore.names().compactMap { name -> CalInfo? in
            guard let s = try? CalibrationStore.load(name) else { return nil }
            return CalInfo(name: s.name, start: s.start, stop: s.stop, points: s.freqs.count, hasThrough: s.hasThrough, created: s.created)
        }
        if sets != calSets { calSets = sets }
    }

    func setCalSource(_ source: CalSource) {
        // A sweep outside the calibration is refused, and that would stop the log: say so instead.
        if logging, let problem = logProblem(source, start: start, stop: stop) { message = problem; return }
        applyCalSource(source)
    }

    /// For the local API: the calibration, range and points changed as one, so no sweep runs
    /// with the new calibration over the old range in between. The reason it can't be done, or nil.
    func change(calibration source: CalSource?, start newStart: Double?, stop newStop: Double?, points newPoints: Int?) -> String? {
        if newStart != nil || newStop != nil || newPoints != nil, let lock = sweepLock { return lock }
        if logging, let problem = logProblem(source ?? calSource, start: newStart ?? start, stop: newStop ?? stop) { return problem }
        together {
            if let source { applyCalSource(source) }
            if newStart != nil || newStop != nil { setRange(start: newStart ?? start, stop: newStop ?? stop) }
            if let newPoints { setPoints(newPoints) }
        }
        return nil
    }

    /// Why a log running over this range would stop with this calibration, or nil.
    private func logProblem(_ source: CalSource, start: Double, stop: Double) -> String? {
        guard case let .set(name) = source, let set = calSets.first(where: { $0.name == name }),
              start < set.start || stop > set.stop else { return nil }
        return "That would stop the log: calibration “\(name)” covers \(Fmt.hz(set.start, maxDecimals: 3)) to "
            + "\(Fmt.hz(set.stop, maxDecimals: 3)), and the sweep would be outside it. Keep the sweep inside the calibration, or stop the log first."
    }

    private func applyCalSource(_ source: CalSource) {
        guard source != calSource else { return }
        calSource = source
        if !demo { Prefs.store.set(source.stored, forKey: "calSource") }
        if tuning {
            // The tuning sweep has to fit the new calibration's range, or tuning stops.
            if tuneStart < calRoom.lowerBound || tuneStop > calRoom.upperBound {
                stopTuning()
                message = "Tuning stopped: the band is outside the calibration now in use"
            } else {
                applyTuneSweep()
            }
            return
        }
        settingsChanged()
    }

    private func calibration(_ name: String) throws -> (set: CalibrationSet, terms: CalibrationSet.Terms) {
        let url = CalibrationStore.directory.appendingPathComponent(name + ".json")
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let loaded = loadedSet, loaded.set.name == name, loaded.modified == modified { return (loaded.set, loaded.terms) }
        let set = try CalibrationStore.load(name)
        let terms = try set.terms()
        loadedSet = (set, terms, modified)
        return (set, terms)
    }

    // MARK: Port extension and averaging

    /// Points measured and averaged on the analyser itself (the open firmware's `avg`), kept
    /// between sessions and sent again whenever the analyser connects: it forgets it at power-off.
    @Published private(set) var pointAveraging = max(1, Prefs.store.integer(forKey: "pointAveraging"))

    func setPointAveraging(_ n: Int) {
        guard FirmwareKind.pointAveragingChoices.contains(n), n != pointAveraging else { return }
        pointAveraging = n
        if !demo { Prefs.store.set(n, forKey: "pointAveraging") }
        guard let kind = identity?.kind, kind.hasPointAveraging else { return }
        let epoch = deviceEpoch
        queue.async {
            do {
                try self.device?.setPointAveraging(n)
                DispatchQueue.main.async { if epoch == self.deviceEpoch { self.settingsChanged() } }
            } catch {
                DispatchQueue.main.async { if epoch == self.deviceEpoch { self.message = error.localizedDescription } }
            }
        }
    }

    func setAveraging(_ n: Int) {
        guard n != averaging, SweepAverager.choices.contains(n) else { return }
        averaging = n
        averager.count = n
        Prefs.store.set(n, forKey: "averaging")
        settingsChanged()
    }

    func setPortExtension(_ ext: PortExtension) {
        var e = ext
        e.delay = min(max(e.delay, -100e-9), 1e-6)
        e.lossAt1GHz = min(max(e.lossAt1GHz, 0), 30)
        guard e != portExtension else { return }
        portExtension = e
        let text = (try? JSONEncoder().encode(e)).flatMap { String(data: $0, encoding: .utf8) }
        Prefs.store.set(text, forKey: "portExtension")
        settingsChanged()
    }

    /// Sets the port extension from the sweep on the charts, taken with an open or a short at
    /// the end of the cable: its delay and loss are what the cable adds. Returns why it
    /// couldn't, or nil.
    @discardableResult
    func portExtensionFromSweep() -> String? {
        guard let sweep, !sweep.allZero else { return "Sweep first, with an open or a short at the end of the cable" }
        guard let r = CableReading.from(sweep, velocityFactor: 1) else { return "This sweep has no reflection to read a cable from" }
        // Measured with the extension in use, what is left over adds to it.
        var e = portExtension
        e.delay += r.roundTrip / 2
        let leftover = r.loss / (max(r.lossAt, 1) / 1e9).squareRoot()
        e.lossAt1GHz = max(0, e.lossAt1GHz + leftover)
        let median = sweep.s11.map(\.magnitude).sorted()[sweep.count / 2]
        guard median > 0.5 else { return "Little is reflected: put an open or a short at the end of the cable, then try again" }
        setPortExtension(e)
        note("Port extension set: \(Fmt.seconds(e.delay)) one way, \(Fmt.db(e.lossAt1GHz, decimals: 2)) dB at 1 GHz")
        return nil
    }

    // MARK: Logging

    static let logIntervals: [Double] = [0, 1, 5, 10, 30, 60, 300, 900]
    /// Readings kept in memory for the chart; the file keeps them all.
    static let maxLogSamples = 50_000
    /// How wide the sweep is around a frequency logged with a narrow sweep, and its points.
    static let narrowLogSpan = 10_000.0
    static let narrowLogPoints = 11

    /// Starts a log. Returns why it can't, or nil.
    @discardableResult
    func startLogging(_ target: LogTarget, interval: Double, narrow: Bool) -> String? {
        guard connected else { return "The analyser isn't connected" }
        guard !calibrating, !tuning else { return "Stop \(tuning ? "tuning" : "the calibration") first: a log needs the sweep" }
        guard !logging else { return "A log is running already" }
        guard interval >= 0, interval <= 86_400 else { return "The interval has to be between 0 s (every sweep) and a day" }
        var narrowRange: (Double, Double)?
        if case let .frequency(f) = target {
            guard (SweepPlan.minHz...SweepPlan.maxHz).contains(f) else { return "\(Fmt.hz(f)) is outside the analyser's range" }
            if narrow {
                let room = calRoom
                let a = max(f - Self.narrowLogSpan / 2, room.lowerBound), b = min(f + Self.narrowLogSpan / 2, room.upperBound)
                guard b > a else { return "\(Fmt.hz(f, maxDecimals: 6)) is outside the calibration in use" }
                narrowRange = (a, b)
            } else if f < start || f > stop {
                return "\(Fmt.hz(f, maxDecimals: 6)) is outside the sweep (\(Fmt.hz(start, maxDecimals: 3)) – \(Fmt.hz(stop, maxDecimals: 3))). Widen the sweep, or log with a narrow sweep around it."
            }
        } else if narrow {
            return "A narrow sweep needs a frequency to sweep around; the dip has none until it is found"
        }
        // The file first: a log that can't be written isn't started.
        let started = Date()
        let url = LogFile.directory.appendingPathComponent(LogFile.name(for: started))
        do {
            try FileManager.default.createDirectory(at: LogFile.directory, withIntermediateDirectories: true)
            try (LogFile.header + "\n").write(to: url, atomically: true, encoding: .utf8)
            logHandle = try FileHandle(forWritingTo: url)
            _ = try logHandle?.seekToEnd()
        } catch {
            return "The log file couldn't be written: \(error.localizedDescription)"
        }
        logTarget = target
        logInterval = interval
        logNarrow = narrowRange != nil
        logSamples = []
        logMisses = 0
        logStarted = started
        logFile = url
        nextLogDue = .distantPast
        logging = true
        if let (a, b) = narrowRange {
            beforeLogging = (start, stop, points)
            together {
                applyRange(start: a, stop: b, remember: false)
                applyPoints(Self.narrowLogPoints, remember: false)
            }
        }
        // Readings more often than a sweep takes: sweep without a break, and take them as due.
        let sweepTime = Double(points) * (demo ? 0.004 : 0.019)
        let nonstop = interval <= sweepTime * 1.5
        logStartedContinuous = nonstop && !continuous
        if nonstop { setContinuous(true) } else if !sweeping { runSweep() }
        return nil
    }

    func stopLogging() {
        guard logging else { return }
        logging = false
        try? logHandle?.close()
        logHandle = nil
        if logStartedContinuous {
            logStartedContinuous = false
            continuous = false
            if sweeping { dropSweep() }
        }
        if let before = beforeLogging {
            beforeLogging = nil
            together {
                applyRange(start: before.start, stop: before.stop, remember: !demo)
                applyPoints(before.points, remember: true)
            }
        }
        if let logFile { note("Logged \(logSamples.count) readings to “\(logFile.lastPathComponent)”") }
    }

    /// Takes the reading of a finished sweep, if one is due.
    private func takeLogReading(_ sweep: Sweep) {
        let now = Date()
        // A little slack, so a reading due during the sweep isn't put off to the next one.
        guard now.addingTimeInterval(0.25) >= nextLogDue else { return }
        guard let sample = LogSample.from(sweep, target: logTarget, at: now) else {
            nextLogDue = now.addingTimeInterval(logInterval)
            logMisses += 1
            if logMisses == 1 { message = "This sweep has no reading \(logTarget.title). The log goes on, and leaves a gap." }
            return
        }
        nextLogDue = now.addingTimeInterval(logInterval)
        logSamples.append(sample)
        if logSamples.count > Self.maxLogSamples { logSamples.removeFirst(logSamples.count - Self.maxLogSamples) }
        if let data = (LogFile.line(sample) + "\n").data(using: .utf8) {
            do { try logHandle?.write(contentsOf: data) } catch { message = "The log file couldn't be written: \(error.localizedDescription)" }
        }
    }

    /// Saves a copy of the log file somewhere else.
    func exportLog() {
        guard let logFile else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = logFile.lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.copyItem(at: logFile, to: url)
            note("Saved \(url.lastPathComponent)")
        } catch {
            message = "Couldn't save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    // MARK: Tuning

    /// The sweep width that suits a band: wide enough to find a dip that is well off.
    static func tuneSpan(for start: Double, _ stop: Double) -> Double {
        min(max(4 * abs(stop - start), 0.1 * (start + stop) / 2), SweepPlan.maxHz - SweepPlan.minHz).rounded()
    }

    /// What the sweep on the charts says about the band being tuned for.
    var tuneReading: TuneReading? { sweep.flatMap { Analysis.tune($0, start: tuneStart, stop: tuneStop) } }

    /// Sets the band tuned for. The sweep width follows it.
    func setTuneBand(start newStart: Double, stop newStop: Double) {
        var a = min(max(newStart.rounded(), SweepPlan.minHz), SweepPlan.maxHz)
        var b = min(max(newStop.rounded(), SweepPlan.minHz), SweepPlan.maxHz)
        if a > b { swap(&a, &b) }
        if b - a < 1000 {
            b = min(a + 1000, SweepPlan.maxHz)
            a = b - 1000
        }
        guard a != tuneStart || b != tuneStop else { return }
        tuneStart = a
        tuneStop = b
        tuneSpan = Self.tuneSpan(for: a, b)
        tuneTrail = []
        Prefs.store.set(a, forKey: "tuneStart")
        Prefs.store.set(b, forKey: "tuneStop")
        Prefs.store.set(tuneSpan, forKey: "tuneSpan")
        if tuning { applyTuneSweep() }
    }

    /// The sweep is never narrower than the band itself.
    func setTuneSpan(_ span: Double) {
        let s = min(max(span.rounded(), tuneStop - tuneStart), SweepPlan.maxHz - SweepPlan.minHz)
        guard s != tuneSpan else { return }
        tuneSpan = s
        Prefs.store.set(s, forKey: "tuneSpan")
        if tuning { applyTuneSweep() }
    }

    func setTunePoints(_ n: Int) {
        guard n != tunePoints, Self.tunePointChoices.contains(n) else { return }
        tunePoints = n
        Prefs.store.set(n, forKey: "tunePoints")
        if tuning { applyTuneSweep() }
    }

    /// Sweeps around the band again and again, until stopped. The range and points there
    /// were come back then.
    func startTuning() {
        guard connected, !calibrating, !tuning else { return }
        if logging { message = "Stop the log first: tuning has a sweep of its own"; return }
        // A calibration kept on this Mac holds for its own range only: the band has to be inside it.
        let room = calRoom
        if tuneStart < room.lowerBound || tuneStop > room.upperBound, case let .set(name) = calSource {
            message = "The band \(Fmt.hz(tuneStart, maxDecimals: 3)) – \(Fmt.hz(tuneStop, maxDecimals: 3)) is outside calibration “\(name)”, "
                + "which covers \(Fmt.hz(room.lowerBound, maxDecimals: 3)) – \(Fmt.hz(room.upperBound, maxDecimals: 3)). Choose another band or calibration."
            return
        }
        beforeTuning = (start, stop, points)
        tuning = true
        tuneTrail = []
        applyTuneSweep()
        // (A sweep that was refused has already ended the tuning.)
        if tuning { setContinuous(true) }
    }

    func stopTuning() {
        guard tuning else { return }
        tuning = false
        continuous = false
        if sweeping { dropSweep() }
        if let before = beforeTuning {
            beforeTuning = nil
            together {
                applyRange(start: before.start, stop: before.stop, remember: !demo)
                applyPoints(before.points, remember: true)
            }
        }
    }

    /// Where a tuning sweep may go: the analyser's range, or the range of the calibration in use.
    private var calRoom: ClosedRange<Double> {
        if case let .set(name) = calSource, let set = calSets.first(where: { $0.name == name }) { return set.start...set.stop }
        return SweepPlan.minHz...SweepPlan.maxHz
    }

    /// The tuning sweep: the band in the middle, moved inside the analyser's range, or the
    /// calibration's, if it has to be, and cut to fit.
    private func applyTuneSweep() {
        let room = calRoom
        let width = min(tuneSpan, room.upperBound - room.lowerBound)
        var a = (tuneStart + tuneStop) / 2 - width / 2
        var b = a + width
        if a < room.lowerBound { (a, b) = (room.lowerBound, b + room.lowerBound - a) }
        if b > room.upperBound { (a, b) = (a - (b - room.upperBound), room.upperBound) }
        together {
            applyRange(start: a, stop: b, remember: false)
            applyPoints(tunePoints, remember: false)
        }
    }

    /// Several settings at once, and one sweep for all of them.
    private func together(_ changes: () -> Void) {
        batching = true
        changedWhileBatching = false
        changes()
        batching = false
        if changedWhileBatching { settingsChanged() }
    }

    // MARK: Kept sweeps

    /// Looks at the sweeps kept on disk (the app's own, or Touchstone files put there).
    func refreshSavedSweeps() {
        let found = SweepStore.names().compactMap(SweepStore.info)
        if found != savedSweeps { savedSweeps = found }
        // One that has gone from the folder goes from the charts.
        if references.contains(where: { r in !found.contains { $0.name == r.name } }) {
            references.removeAll { r in !found.contains { $0.name == r.name } }
            rememberShown()
        }
    }

    private func rememberShown() {
        Prefs.store.set(references.map(\.name), forKey: "shownSweeps")
    }

    /// Keeps the sweep on the charts under a name, and shows it to compare against.
    @discardableResult
    func keepSweep(as name: String) -> Bool {
        guard let sweep, !sweep.isEmpty, !sweep.allZero else { message = "There is no sweep to keep"; return false }
        let n = name.trimmingCharacters(in: .whitespaces)
        if let problem = SweepStore.nameProblem(n) { message = problem; return false }
        if savedSweeps.contains(where: { $0.name == n }) {
            message = "A sweep is already kept as “\(n)”. Choose another name, or delete that one first."
            return false
        }
        do {
            try SweepStore.save(sweep, as: n)
            refreshSavedSweeps()
            if references.count < Self.maxReferences { showReference(n, true) }
            note("Kept this sweep as “\(n)”")
            return true
        } catch {
            message = "Couldn't keep the sweep: \(error.localizedDescription)"
            return false
        }
    }

    /// Shows a kept sweep on the charts, or takes it off them.
    func showReference(_ name: String, _ on: Bool) {
        if !on {
            references.removeAll { $0.name == name }
            return rememberShown()
        }
        guard !references.contains(where: { $0.name == name }) else { return }
        guard references.count < Self.maxReferences else {
            message = "\(Self.maxReferences) kept sweeps can be shown at once. Hide one first."
            return
        }
        do {
            let kept = try SweepStore.load(name)
            let style = (0..<Self.maxReferences).first { s in !references.contains { $0.style == s } } ?? 0
            references.append(Reference(name: name, sweep: kept, style: style))
            rememberShown()
        } catch {
            message = error.localizedDescription
        }
    }

    func deleteSavedSweep(_ name: String) {
        do {
            try SweepStore.delete(name)
            refreshSavedSweeps()
            note("Deleted the kept sweep “\(name)”")
        } catch {
            message = "Couldn't delete “\(name)”: \(error.localizedDescription)"
        }
    }

    /// Sweeps the range a kept sweep was taken over, so the two can be laid over each other.
    func sweepRange(of kept: SavedSweepInfo) {
        setRange(start: max(kept.start, SweepPlan.minHz), stop: min(kept.stop, SweepPlan.maxHz))
    }

    /// Copies Touchstone files into the kept sweeps, and shows them.
    func importTouchstone() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose Touchstone files (.s1p or .s2p) to compare against"
        guard panel.runModal() == .OK else { return }
        var added: [String] = []
        for url in panel.urls {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            switch keepTouchstone(text, base: url.deletingPathExtension().lastPathComponent) {
            case let .success(name): added.append(name)
            case let .failure(why): message = "\(url.lastPathComponent): \(why.localizedDescription)"
            }
        }
        refreshSavedSweeps()
        for name in added where references.count < Self.maxReferences { showReference(name, true) }
        if !added.isEmpty { note(added.count == 1 ? "Kept “\(added[0])”" : "Kept \(added.count) sweeps") }
    }

    /// Keeps a Touchstone file's sweep to compare against, under base, or base with a number when
    /// that is taken: the name it is kept under. The caller refreshes and shows it.
    func keepTouchstone(_ text: String, base: String) -> Result<String, VNAError> {
        guard let read = Touchstone.read(text), read.count >= 2, zip(read.freqs, read.freqs.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return .failure(.refused("Not a Touchstone file this app can read"))
        }
        let base = String(base.prefix(50))
        let taken = SweepStore.names()
        let name = ([base] + (2...99).map { "\(base) \($0)" }).first { !taken.contains($0) } ?? base
        guard SweepStore.nameProblem(name) == nil, (try? SweepStore.save(read, as: name)) != nil else {
            return .failure(.io("Couldn't keep it as “\(name)”"))
        }
        return .success(name)
    }

    // MARK: Files on the analyser

    /// Runs a file operation on the analyser after stopping what sweeps: one at a time on the serial
    /// queue, answered on the main queue.
    private func onAnalyser<T>(_ work: @escaping (any VNADevice) throws -> T, _ completion: @escaping (Result<T, Error>) -> Void) {
        guard connected, !demo else { return completion(.failure(VNAError.refused("No analyser is connected"))) }
        guard !calibrating, !updatingFirmware else { return completion(.failure(VNAError.refused("The analyser is busy"))) }
        if tuning { stopTuning() }
        continuous = false
        dropSweep()
        let epoch = deviceEpoch
        queue.async {
            let result = Result { () throws -> T in
                guard let device = self.device else { throw VNAError.io("The analyser was disconnected") }
                return try work(device)
            }
            DispatchQueue.main.async {
                guard epoch == self.deviceEpoch else { return completion(.failure(VNAError.io("The analyser was disconnected"))) }
                completion(result)
            }
        }
    }

    func analyserFiles(_ completion: @escaping (Result<(files: [AnalyserFile], free: Int), Error>) -> Void) {
        onAnalyser({ try $0.listFiles() }, completion)
    }

    func fetchAnalyserFile(_ file: AnalyserFile, _ completion: @escaping (Result<[UInt8], Error>) -> Void) {
        onAnalyser({ try $0.readFile(file) }, completion)
    }

    func deleteAnalyserFile(_ name: String, _ completion: @escaping (Result<Void, Error>) -> Void) {
        onAnalyser({ try $0.deleteFile(name) }, completion)
    }

    // MARK: Limits

    /// All the limits that are switched on, taken together.
    var verdict: Verdict { LimitCheck.verdict(limits.filter(\.enabled).compactMap { limitResults[$0.id] }) }

    /// Adds a limit over the band being tuned for: SWR below 2 until it is changed.
    func addLimit() {
        guard limits.count < Self.maxLimits else {
            message = "There can be \(Self.maxLimits) limits. Remove one first."
            return
        }
        limits.append(Limit(start: tuneStart, stop: tuneStop))
        limitsChanged()
    }

    /// Replaces the limit with the same id, kept within what a limit can be.
    func updateLimit(_ changed: Limit) {
        guard let i = limits.firstIndex(where: { $0.id == changed.id }) else { return }
        var l = changed
        l.value = min(max(l.value, l.quantity.range.lowerBound), l.quantity.range.upperBound)
        l.start = min(max(l.start, SweepPlan.minHz), SweepPlan.maxHz)
        l.stop = min(max(l.stop, SweepPlan.minHz), SweepPlan.maxHz)
        if l.start > l.stop { swap(&l.start, &l.stop) }
        guard l != limits[i] else { return }
        limits[i] = l
        limitsChanged()
    }

    func removeLimit(_ id: UUID) {
        limits.removeAll { $0.id == id }
        limitsChanged()
    }

    private func limitsChanged() {
        Prefs.store.set(LimitCheck.encode(limits), forKey: "limits")
        judge()
    }

    /// Holds the sweep on the charts against the limits that are switched on.
    private func judge() {
        var results: [UUID: LimitResult] = [:]
        if let sweep {
            for limit in limits where limit.enabled { results[limit.id] = LimitCheck.check(limit, sweep) }
        }
        if results != limitResults { limitResults = results }
    }

    // MARK: Bands

    /// Keeps the range being swept as a band of your own, named after its centre.
    func keepBand() {
        let all = Band.presets + bands
        if let same = all.first(where: { $0.start == start && $0.stop == stop }) {
            message = "This range is already the band “\(same.title)”"
            return
        }
        guard bands.count < Self.maxBands else {
            message = "There can be \(Self.maxBands) bands of your own. Remove one first: right-click it."
            return
        }
        let centred = Fmt.hz(centre, maxDecimals: 1)
        let (scale, unit) = Fmt.unit(for: stop)
        let ranged = "\(Fmt.field(start / scale, maxDecimals: 1))–\(Fmt.field(stop / scale, maxDecimals: 1)) \(unit)"
        let title = [centred, ranged].first { t in !all.contains { $0.title == t } } ?? "\(ranged) (\(bands.count + 1))"
        bands.append(Band(title: title, start: start, stop: stop))
        rememberBands()
        note("Kept \(Fmt.hz(start, maxDecimals: 3)) – \(Fmt.hz(stop, maxDecimals: 3)) as the band “\(title)”")
    }

    func removeBand(_ band: Band) {
        bands.removeAll { $0 == band }
        rememberBands()
    }

    private func rememberBands() {
        let text = (try? JSONEncoder().encode(bands)).flatMap { String(data: $0, encoding: .utf8) }
        Prefs.store.set(text, forKey: "bands")
    }

    // MARK: Markers and readings

    func reading(at index: Int) -> PointReading? {
        guard let sweep, sweep.freqs.indices.contains(index) else { return nil }
        return PointReading(index: index, freq: sweep.freqs[index], s11: sweep.s11[index], s21: sweep.s21[index])
    }

    func reading(near freq: Double) -> PointReading? {
        sweep?.index(nearest: freq).flatMap(reading(at:))
    }

    func reading(for marker: Marker) -> PointReading? {
        guard let sweep, marker.freq >= sweep.start, marker.freq <= sweep.stop else { return nil }
        return reading(near: marker.freq)
    }

    /// What the large read-outs show: the active marker, or else the best match in the sweep.
    var focus: (reading: PointReading, label: String)? {
        guard let sweep, !sweep.allZero else { return nil }
        if let marker = markers.first(where: { $0.id == activeMarker }), let r = reading(for: marker) {
            return (r, "Marker \(marker.number)")
        }
        return sweep.bestMatch.flatMap(reading(at:)).map { ($0, "Lowest SWR") }
    }

    /// Adds a marker and makes it the active one. nil when there are eight already.
    @discardableResult
    func addMarker(at freq: Double? = nil) -> Marker? {
        guard markers.count < Self.maxMarkers else {
            message = "There can be \(Self.maxMarkers) markers. Remove one first."
            return nil
        }
        let number = (1...Self.maxMarkers).first { n in !markers.contains { $0.number == n } } ?? markers.count + 1
        let marker = Marker(number: number, freq: freq ?? focus?.reading.freq ?? centre)
        markers.append(marker)
        markers.sort { $0.number < $1.number }
        activeMarker = marker.id
        return marker
    }

    func moveMarker(_ id: UUID, to freq: Double) {
        guard let i = markers.firstIndex(where: { $0.id == id }) else { return }
        let f = min(max(freq, SweepPlan.minHz), SweepPlan.maxHz)
        if markers[i].freq != f { markers[i].freq = f }
    }

    /// Moves the active marker, or adds the first one, to a frequency: what a click on a chart does.
    func placeMarker(at freq: Double) {
        if let id = activeMarker, markers.contains(where: { $0.id == id }) {
            moveMarker(id, to: freq)
        } else {
            addMarker(at: freq)
        }
    }

    func removeMarker(_ id: UUID) {
        markers.removeAll { $0.id == id }
        if activeMarker == id { activeMarker = markers.last?.id }
    }

    func removeAllMarkers() {
        markers = []
        activeMarker = nil
    }

    /// Puts a marker on the lowest SWR in the sweep.
    func markBestMatch() {
        guard let best = sweep?.bestMatch.flatMap(reading(at:)) else { return }
        placeMarker(at: best.freq)
    }

    /// Puts markers on the two edges of the stretch around the best match where the SWR
    /// stays below `limit`: the bandwidth, marked.
    func markBandEdges(below limit: Double = 2) {
        guard let sweep, !sweep.allZero else { return }
        let name = Fmt.field(limit, maxDecimals: 2)
        guard let band = Analysis.matchBand(sweep, below: limit) else {
            message = "The SWR doesn't go below \(name) anywhere in this sweep"
            return
        }
        let edges = [band.lower, band.upper].compactMap { $0 }
        if edges.isEmpty {
            message = "The SWR is below \(name) across the whole sweep: both edges are outside it. Widen the sweep."
            return
        }
        for edge in edges {
            // Not twice on the same point.
            let index = sweep.index(nearest: edge)
            if markers.contains(where: { sweep.index(nearest: $0.freq) == index }) { continue }
            if addMarker(at: edge) == nil { return }
        }
        if edges.count == 1 {
            message = "Only one edge of the SWR \(name) band is inside this sweep. Widen the sweep to see the other."
        } else if let width = band.width {
            note("SWR below \(name) over \(Fmt.hz(width, maxDecimals: 3))")
        }
    }

    /// Replaces all the markers: for the local API.
    func setMarkers(_ freqs: [Double]) {
        markers = freqs.prefix(Self.maxMarkers).enumerated().map { i, f in
            Marker(number: i + 1, freq: min(max(f, SweepPlan.minHz), SweepPlan.maxHz))
        }
        activeMarker = markers.last?.id
    }

    /// Replaces all the limits: for the local API.
    func setLimits(_ new: [Limit]) {
        limits = Array(new.prefix(Self.maxLimits))
        limitsChanged()
    }

    // MARK: The analyser's screen

    /// A picture of the analyser's own screen, as PNG. It waits its turn behind a sweep.
    func screenshot(completion: @escaping (Result<Data, Error>) -> Void) {
        guard connected else { return completion(.failure(VNAError.refused("The analyser isn't connected"))) }
        let epoch = deviceEpoch
        queue.async {
            let result = Result { () throws -> Data in
                guard let device = self.device else { throw VNAError.io("The analyser isn't connected") }
                let shot = try device.screenshot()
                var rgb = shot.rgb
                guard rgb.count == shot.width * shot.height * 3,
                      let png = rgb.withUnsafeMutableBufferPointer({ buffer -> Data? in
                          var plane = buffer.baseAddress
                          return NSBitmapImageRep(bitmapDataPlanes: &plane, pixelsWide: shot.width, pixelsHigh: shot.height,
                                                  bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: shot.width * 3, bitsPerPixel: 24)?
                              .representation(using: .png, properties: [:])
                      }) else { throw VNAError.io("The analyser's screen couldn't be read") }
                return png
            }
            DispatchQueue.main.async {
                guard epoch == self.deviceEpoch else { return completion(.failure(VNAError.io("The analyser was disconnected"))) }
                completion(result)
            }
        }
    }

    // MARK: Files

    /// Saves the sweep on the charts as Touchstone: .s2p with S21, .s1p without.
    func exportTouchstone() {
        guard let sweep, !sweep.isEmpty else { return }
        let panel = NSSavePanel()
        let ports = sweep.hasS21 ? 2 : 1
        panel.nameFieldStringValue = "sweep.s\(ports)p"
        panel.message = ports == 2 ? "S12 and S22 are written as zeros: the analyser doesn't measure them."
                                   : "S11 only: the calibration in use has no through."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let wanted = url.pathExtension.lowercased() == "s1p" ? 1 : ports
            try Touchstone.text(sweep, ports: wanted).write(to: url, atomically: true, encoding: .utf8)
            note("Saved \(url.lastPathComponent)")
        } catch {
            message = "Couldn't save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}
