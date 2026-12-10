// Making a calibration in the app: a sheet that asks what to calibrate, then walks through
// the standards one at a time.

import SwiftUI

final class CalWizard: ObservableObject {
    enum Stage { case setup, standards }
    enum Range: Hashable { case whole, swept }

    static let pointChoices = [201, 401, 1001, 2001]

    @Published var showing = false
    @Published private(set) var stage = Stage.setup
    @Published private(set) var run = CalibrationRun()
    @Published var name = ""
    @Published var range = Range.whole
    @Published var points = 1001
    @Published var withThrough = false
    /// A standard is being measured.
    @Published private(set) var busy = false
    /// Why it can't go on: a name that won't do, or the analyser not answering.
    @Published private(set) var problem: String?
    /// Asked before a set of the same name is replaced.
    @Published var confirmReplace = false

    private let m: VNAModel

    init(_ m: VNAModel) { self.m = m }

    var sweptRange: (start: Double, stop: Double) { (m.start, m.stop) }

    /// How long one standard takes: two sweeps, at the speed the analyser was measured to have.
    var secondsPerStandard: Double { Double(points) * 2 * (m.demo ? 0.004 : 0.019) }

    func open() {
        guard m.connected, !showing else { return }
        stage = .setup
        run = CalibrationRun()
        problem = nil
        busy = false
        if name.isEmpty { name = m.calSets.contains { $0.name == "bench" } ? "" : "bench" }
        m.beginCalibration()
        showing = true
    }

    /// From the questions to the standards.
    func start(replacing: Bool = false) {
        if let p = CalibrationRun.nameProblem(name) { problem = p; return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !replacing, m.calSets.contains(where: { $0.name == trimmed }) { confirmReplace = true; return }
        problem = nil
        var r = CalibrationRun()
        r.name = trimmed
        (r.start, r.stop) = range == .whole ? (SweepPlan.minHz, SweepPlan.maxHz) : (m.start, m.stop)
        r.points = points
        r.withThrough = withThrough
        run = r
        stage = .standards
    }

    /// Measures the next standard. `done` hears why it didn't work, or nil when it did.
    func measureNext(then done: ((String?) -> Void)? = nil) {
        guard let standard = run.next, !busy else { done?(busy ? "A standard is being measured" : "Every standard is measured"); return }
        busy = true
        problem = nil
        m.measure(standard, for: run) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case let .success(measurement?):
                self.run.record(measurement, for: standard)
                done?(nil)
            case .success(nil):
                done?("The measurement was cancelled")
            case let .failure(error):
                self.problem = error.localizedDescription
                done?(error.localizedDescription)
            }
        }
    }

    // MARK: For the local API

    /// Starts a calibration with everything given, as the sheet's questions would: the sheet
    /// opens at the standards, so whoever is at the bench sees which one is wanted. Returns
    /// why it can't, or nil.
    func begin(name: String, start: Double, stop: Double, points: Int, through: Bool, replacing: Bool) -> String? {
        guard m.connected else { return "The analyser isn't connected" }
        guard !showing else { return "A calibration is already being made in the app. Finish or cancel it first." }
        if let p = CalibrationRun.nameProblem(name) { return p }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !replacing, m.calSets.contains(where: { $0.name == trimmed }) {
            return "There is already a calibration named “\(trimmed)”. Choose another name, or ask for it to be replaced."
        }
        if let p = SweepPlan.problem(start: start, stop: stop, points: points) { return p }
        guard points <= 4001, stop - start >= 1000 else { return "A calibration has at most 4001 points, over at least 1 kHz" }
        open()
        guard showing else { return "The calibration couldn't be started" }
        self.name = trimmed
        withThrough = through
        var r = CalibrationRun()
        r.name = trimmed
        (r.start, r.stop) = (start, stop)
        r.points = points
        r.withThrough = through
        run = r
        stage = .standards
        return nil
    }

    /// Where the calibration being made stands.
    func stateDict() -> [String: Any] {
        guard showing, stage == .standards else { return ["active": false] }
        return [
            "active": true, "name": run.name, "start_hz": run.start, "stop_hz": run.stop, "points": run.points,
            "through": run.withThrough, "busy": busy, "complete": run.complete,
            "next": run.next.map { $0.rawValue as Any } ?? NSNull(),
            "next_instruction": run.next.map { $0.instruction as Any } ?? NSNull(),
            "problem": problem.map { $0 as Any } ?? NSNull(),
            "standards": run.steps.map { standard -> [String: Any] in
                let measured = run.measurements[standard]
                return ["standard": standard.rawValue, "measured": measured != nil,
                        "sweeps_agree_to": measured?.spread.map { ($0 * 1e5).rounded() / 1e5 as Any } ?? NSNull(),
                        "doubt": run.doubt(about: standard).map { $0 as Any } ?? NSNull()]
            },
        ]
    }

    func redo(from standard: CalStandard) {
        guard !busy else { return }
        run.redo(from: standard)
    }

    func save() {
        do {
            let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime])
            try m.saveCalibration(try run.build(created: stamp))
            name = ""
            close()
        } catch {
            problem = error.localizedDescription
        }
    }

    func cancel() { close() }

    private func close() {
        showing = false
        m.endCalibration()
    }

    /// VMATVNA_WIZARD=auto (demo copies only): makes a calibration without anyone clicking, to
    /// check the whole path. "show" stops with two standards measured, the sheet still open.
    func autoRun(stopEarly: Bool) {
        open()
        name = "auto"
        range = .swept
        points = 201
        withThrough = true
        start(replacing: true)
        func step() {
            guard showing else { return }
            if busy { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: step) }
            if stopEarly, run.measurements.count >= 2 { return }
            if run.complete { return save() }
            measureNext()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: step)
        }
        step()
    }
}

struct CalibrationWizardView: View {
    @ObservedObject var w: CalWizard
    @ObservedObject var m: VNAModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Calibration").font(.title2.weight(.semibold))
            switch w.stage {
            case .setup: setup
            case .standards: standards
            }
            if let problem = w.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            buttons
        }
        .padding(20)
        .frame(width: 540)
        .interactiveDismissDisabled()
        .confirmationDialog("Replace the calibration “\(w.name.trimmingCharacters(in: .whitespaces))”?", isPresented: $w.confirmReplace) {
            Button("Replace", role: .destructive) { w.start(replacing: true) }
        } message: {
            Text("The existing calibration of that name is replaced when the new one is saved.")
        }
    }

    // MARK: What to calibrate

    private var setup: some View {
        let swept = w.sweptRange
        return VStack(alignment: .leading, spacing: 14) {
            Text("A calibration measures three known standards on port 1, so the analyser's own errors can be taken out of every sweep after it. It holds for the frequencies it was made over, and for the cables and adapters that were on port 1 at the time.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                    TextField("bench", text: $w.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .onSubmit { w.start() }
                }
                GridRow {
                    Text("Range")
                    Picker("Range", selection: $w.range) {
                        Text("The whole band, \(Fmt.hz(SweepPlan.minHz)) – \(Fmt.hz(SweepPlan.maxHz))").tag(CalWizard.Range.whole)
                        Text("The range being swept, \(Fmt.hz(swept.start, maxDecimals: 3)) – \(Fmt.hz(swept.stop, maxDecimals: 3))").tag(CalWizard.Range.swept)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Text("Points")
                    HStack(spacing: 10) {
                        Picker("Points", selection: $w.points) {
                            ForEach(CalWizard.pointChoices, id: \.self) { Text("\($0)").tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Text(String(format: "about %.0f s for each standard", max(w.secondsPerStandard, 1)))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("")
                    Toggle("Also calibrate S21, with a through cable to port 2", isOn: $w.withThrough)
                }
            }
            Text("More points leave less to interpolate when a sweep falls between them. A set over the whole band serves any narrower sweep.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: The standards

    private var standards: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("“\(w.run.name)”, \(Fmt.hz(w.run.start, maxDecimals: 3)) – \(Fmt.hz(w.run.stop, maxDecimals: 3)), \(w.run.points) points")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(Array(w.run.steps.enumerated()), id: \.element) { index, standard in
                StandardRow(w: w, m: m, standard: standard, number: index + 1)
            }
            if m.demo {
                Text("Demo mode: the simulated standard is connected for you.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !w.run.complete {
                Text("Keep hands and cables still while a standard is measured.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var buttons: some View {
        HStack {
            Button("Cancel", role: .cancel) { w.cancel() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            switch w.stage {
            case .setup:
                Button("Continue") { w.start() }
                    .keyboardShortcut(.defaultAction)
            case .standards:
                if w.run.complete {
                    Button("Save Calibration") { w.save() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(w.busy ? "Measuring…" : "Measure \(w.run.next?.title ?? "")") { w.measureNext() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(w.busy || !m.connected)
                }
            }
        }
    }
}

/// One standard in the list: done, the one to do now, or still to come.
private struct StandardRow: View {
    @ObservedObject var w: CalWizard
    @ObservedObject var m: VNAModel
    let standard: CalStandard
    let number: Int

    var body: some View {
        let measured = w.run.measurements[standard]
        let current = w.run.next == standard
        let doubt = w.run.doubt(about: standard)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: measured != nil ? (doubt == nil ? "checkmark.circle.fill" : "questionmark.circle.fill")
                                              : (current ? "\(number).circle.fill" : "\(number).circle"))
                .font(.title3)
                .foregroundStyle(measured != nil ? (doubt == nil ? Color.green : Color.orange) : (current ? Brand.accent : Color.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(standard.title).font(.body.weight(current ? .semibold : .regular))
                if current {
                    Text(standard.instruction).font(.callout)
                    if w.busy {
                        ProgressView(value: m.calProgress).frame(maxWidth: 260)
                    }
                } else if let measured {
                    Text(doubt ?? result(measured))
                        .font(.callout)
                        .foregroundStyle(doubt == nil ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if measured != nil {
                Button("Measure Again") { w.redo(from: standard) }
                    .controlSize(.small)
                    .disabled(w.busy)
                    .help("Measure this standard again, and the ones after it")
            }
        }
        .opacity(measured == nil && !current ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }

    private func result(_ measured: CalMeasurement) -> String {
        guard let spread = measured.spread else { return "Measured" }
        return String(format: "Measured. The two sweeps agree to %.3f.", spread)
    }
}
