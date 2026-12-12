// The controls on the left of the main window, and their pieces.
//
// No @State or @Binding anywhere: in this SDK they need the SwiftUI macro plugin, which ships
// with Xcode but not the Command Line Tools. Small view state lives in @StateObject holders
// instead, and bindings are passed as plain Binding values.

import AppKit
import SwiftUI

// MARK: - Read-outs

/// The three large read-outs: SWR, return loss and impedance at the active marker, or at the
/// best match in the sweep when there is no marker.
struct MetersView: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        let focus = m.focus
        let r = focus?.reading
        VStack(spacing: 8) {
            Meter(text: r.map { Fmt.swr($0.swr) } ?? "–.––", unit: "SWR", name: "Standing wave ratio", size: 48)
            Meter(text: r.map { Fmt.db($0.returnLoss) } ?? "––.–", unit: "dB", name: "Return loss, decibels", size: 48)
            Meter(text: r.map { Fmt.impedance($0.impedance) } ?? "––.– +j–.–", unit: "Ω", name: "Impedance, ohms", size: 30)
            HStack(spacing: 6) {
                if let focus {
                    Text(focus.label).font(.caption.weight(.semibold))
                    Text(Fmt.hz(focus.reading.freq, maxDecimals: 6)).font(.caption.monospacedDigit())
                    if let e = RF.seriesElement(reactance: focus.reading.impedance.im, at: focus.reading.freq) {
                        Text("· series " + Fmt.element(e.kind, e.value)).font(.caption.monospacedDigit())
                    }
                }
                Spacer()
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 18)
        }
    }
}

struct Meter: View {
    let text: String
    let unit: String
    /// What VoiceOver calls it.
    let name: String
    let size: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject private var look = Look.shared

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text)
                .font(.system(size: size, weight: .medium, design: .monospaced))
                .foregroundStyle(Brand.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(unit).font(.title2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .glass(look.glass, in: RoundedRectangle(cornerRadius: radius)) {
            $0.background(RoundedRectangle(cornerRadius: radius).fill(Brand.card))
                // Increase Contrast: a clearly visible card edge.
                .overlay(RoundedRectangle(cornerRadius: radius).stroke(Color.primary.opacity(contrast == .increased ? 0.6 : 0.08), lineWidth: 1))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(text)
    }

    private var radius: CGFloat { look.glass ? 16 : 10 }
}

// MARK: - The sweep

/// The text being typed into a frequency field; nil while not editing (shows the value in effect).
final class FieldText: ObservableObject {
    @Published var text: String?
}

/// A frequency that applies on Return or when the field is left, never per keystroke: a
/// half-typed number would start a sweep somewhere else. Unreadable input turns red and stays.
struct FrequencyField: View {
    let label: String
    let value: Double
    var range: ClosedRange<Double> = SweepPlan.minHz...SweepPlan.maxHz
    let apply: (Double) -> Void
    @StateObject private var editing = FieldText()
    @FocusState private var focused: Bool

    private func parse(_ s: String) -> Double? {
        guard let v = Fmt.parseHz(s), range.contains(v) else { return nil }
        return v
    }

    private func commit() {
        if let t = editing.text, let v = parse(t), v != value { apply(v) }
        editing.text = nil
    }

    var body: some View {
        let text = Binding<String>(get: { editing.text ?? Fmt.hz(value, maxDecimals: 6) }, set: { editing.text = $0 })
        let invalid = editing.text.map { parse($0) == nil } ?? false
        TextField("", text: text)
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            // At most 120: the range grid has to fit the control panel beside the analyser's own
            // averaging row, or it spills past it.
            .frame(minWidth: 96, maxWidth: 120)
            .accessibilityLabel(label)
            .foregroundStyle(invalid ? Color.red : Color.primary)
            .help("\(Fmt.hz(range.lowerBound)) – \(Fmt.hz(range.upperBound)). A number without a unit is megahertz; k, M and G work too.")
            .focused($focused)
            .onSubmit(commit)
            .onExitCommand { editing.text = nil }  // Esc: back to the value in effect
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            // Changed from elsewhere (a band button, a clamped range): show the new value.
            .onChange(of: value) { _, _ in if !focused { editing.text = nil } }
    }
}

/// A plain number that applies on Return or when the field is left, as a frequency does.
struct NumberField: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    var decimals = 2
    let apply: (Double) -> Void
    @StateObject private var editing = FieldText()
    @FocusState private var focused: Bool

    private func parse(_ s: String) -> Double? {
        // A typed minus may be the real minus sign the app writes.
        guard let v = Fmt.parse(s.replacingOccurrences(of: "−", with: "-")), range.contains(v) else { return nil }
        return v
    }

    private func commit() {
        if let t = editing.text, let v = parse(t), v != value { apply(v) }
        editing.text = nil
    }

    var body: some View {
        let shown = Fmt.field(value, maxDecimals: decimals).replacingOccurrences(of: "-", with: "−")
        let text = Binding<String>(get: { editing.text ?? shown }, set: { editing.text = $0 })
        let invalid = editing.text.map { parse($0) == nil } ?? false
        TextField("", text: text)
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(label)
            .foregroundStyle(invalid ? Color.red : Color.primary)
            .help("\(Fmt.field(range.lowerBound, maxDecimals: decimals)) to \(Fmt.field(range.upperBound, maxDecimals: decimals))")
            .focused($focused)
            .onSubmit(commit)
            .onExitCommand { editing.text = nil }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onChange(of: value) { _, _ in if !focused { editing.text = nil } }
    }
}

/// A band to jump to.
struct Band: Identifiable, Equatable, Codable {
    var title: String
    var start: Double
    var stop: Double

    var id: String { title }

    /// "Full" is the connected analyser's whole range.
    static var presets: [Band] { [
        Band(title: "433 MHz", start: 413e6, stop: 453e6),
        Band(title: "868 MHz", start: 818e6, stop: 918e6),
        Band(title: "2.4 GHz", start: 2.3e9, stop: 2.6e9),
        Band(title: "Full", start: SweepPlan.minHz, stop: SweepPlan.maxHz),
    ] }
}

struct SweepSettings: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Start")
                FrequencyField(label: "Start frequency", value: m.start) { m.setRange(start: $0, stop: max($0, m.stop)) }
                Text("Stop")
                FrequencyField(label: "Stop frequency", value: m.stop) { m.setRange(start: min($0, m.start), stop: $0) }
            }
            GridRow {
                Text("Centre")
                FrequencyField(label: "Centre frequency", value: m.centre) { m.setCentre($0) }
                Text("Span")
                FrequencyField(label: "Span", value: m.span, range: 1000...(SweepPlan.maxHz - SweepPlan.minHz)) { m.setSpan($0) }
            }
            GridRow {
                Text("Points")
                Picker("Points", selection: Binding(get: { m.points }, set: { m.setPoints($0) })) {
                    ForEach(VNAModel.pointChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .help("More points show narrower features and take longer: about 15 ms a point")
                Text(duration).font(.caption).foregroundStyle(.secondary).gridCellColumns(2)
            }
            GridRow {
                Text("Average")
                Picker("Average", selection: Binding(get: { m.averaging }, set: { m.setAveraging($0) })) {
                    ForEach(SweepAverager.choices, id: \.self) { Text($0 == 1 ? "Off" : "\($0) sweeps").tag($0) }
                }
                .labelsHidden()
                .help("Show the mean of the last few sweeps: less noise, slower to follow a change. Any change of settings starts it over.")
                Text(m.averaging > 1 ? "the mean of \(m.averageDepth) of \(m.averaging)" : "")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).gridCellColumns(2)
            }
            // The open firmware can also average each point on the analyser, before it is sent.
            if m.identity?.kind.hasPointAveraging == true {
                GridRow {
                    Text("Per point")
                    Picker("Per point", selection: Binding(get: { m.pointAveraging }, set: { m.setPointAveraging($0) })) {
                        ForEach(FirmwareKind.pointAveragingChoices, id: \.self) { Text($0 == 1 ? "Off" : "\($0)×").tag($0) }
                    }
                    .labelsHidden()
                    .help("The open firmware measures each point this many times and averages it before sending it: less noise in every single sweep, and each sweep takes that much longer. Mostly quiets the phase; slow drift between sweeps is what the sweep average above is for.")
                    Text(m.pointAveraging > 1 ? "averaged on the analyser" : "averaging on the analyser")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).gridCellColumns(2)
                }
            }
        }
    }

    /// Roughly how long a sweep takes, as measured on the analyser.
    private var duration: String {
        // Measured: about 19 ms a point on the stock firmware; on the open one about 12 ms, plus
        // 8.5 ms for every extra measurement averaged on the analyser; on the NanoVNA-H about
        // 10.5 ms (401 points in 4.2 s).
        let open = m.identity?.kind.isOpen == true
        let perPoint = m.demo ? 0.004 : m.identity?.analyser == .h ? 0.0105
            : open ? 0.012 + 0.0085 * Double(m.pointAveraging - 1) : 0.019
        let seconds = Double(m.points) * perPoint
        return seconds < 1 ? "well under a second" : String(format: "about %.0f s a sweep", seconds)
    }
}

struct ControlPanel: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        // The glass look keeps glass buttons 8 pt apart, so they don't melt into each other.
        let gap: CGFloat = look.glass ? 8 : 6
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                MetersView(m: m)
                LimitsVerdict(m: m)
            }
            .opacity(m.connected ? 1 : 0.4)
            .tourSpot(.meters)

            VStack(alignment: .leading, spacing: 18) {
                SweepSettings(m: m)

                GlassGroup(on: look.glass, spacing: 0) {
                    VStack(alignment: .leading, spacing: gap) {
                        Caption("Bands")
                        HStack(spacing: gap) {
                            ForEach(Band.presets) { band in
                                Button(band.title) { m.setRange(start: band.start, stop: band.stop) }
                                    .help("\(Fmt.hz(band.start, maxDecimals: 3)) – \(Fmt.hz(band.stop, maxDecimals: 3))")
                                    // 2.4 GHz is above the NanoVNA-H's range.
                                    .disabled(band.start >= SweepPlan.maxHz)
                            }
                        }
                        // Bands of your own, and the button that keeps the range being swept as one.
                        HStack(spacing: gap) {
                            ForEach(m.bands) { band in
                                Button(band.title) { m.setRange(start: band.start, stop: band.stop) }
                                    .help("\(Fmt.hz(band.start, maxDecimals: 3)) – \(Fmt.hz(band.stop, maxDecimals: 3)). Right-click to remove it.")
                                    .contextMenu { Button("Remove “\(band.title)”", role: .destructive) { m.removeBand(band) } }
                            }
                            Button { m.keepBand() } label: { Image(systemName: "plus") }
                                .disabled(m.bands.count >= VNAModel.maxBands)
                                .help("Keep the range being swept as a band of your own")
                                .accessibilityLabel("Keep this range as a band")
                        }
                    }
                    .glassButton(look.glass)
                    .controlSize(look.glass ? .small : .regular)
                }
            }
            .tourSpot(.sweep)

            VStack(alignment: .leading, spacing: 6) {
                Caption("Calibration")
                CalibrationPicker(m: m)
                if m.portExtension.isOn {
                    Button { Shared.ui.show(.calibration) } label: {
                        Label("Plane moved out \(CableTool.metres(m.portExtension.length(velocityFactor: Shared.cableSetup.velocityFactor))) (\(Fmt.seconds(m.portExtension.delay)))",
                              systemImage: "arrow.right.to.line")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Brand.accent)
                    .help("Port extension is on. Click to change it in the Calibrate tool.")
                }
            }
            .tourSpot(.calibration)

            SweepButton(m: m)
                .tourSpot(.sweepButton)
            if m.continuous {
                Caption("Sweeping continuously. Press the button, or ⌘., to stop.")
            }
        }
        .disabled(!m.connected)
    }
}

/// Under the read-outs while limits are switched on: whether the sweep keeps to them.
/// A click shows the limits.
struct LimitsVerdict: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        let on = m.limits.filter(\.enabled)
        if !on.isEmpty {
            let passing = on.filter { m.limitResults[$0.id]?.state == .pass }.count
            Button { Shared.ui.show(.limits) } label: {
                HStack(spacing: 8) {
                    VerdictBadge(verdict: m.verdict)
                    Text(on.count == 1 ? on[0].rule : "\(passing) of \(on.count) limits pass")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show the limits")
        }
    }
}

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

/// Where the correction comes from: the analyser, or a set kept on this Mac.
struct CalibrationPicker: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Picker("Calibration", selection: Binding(get: { m.calSource }, set: { m.setCalSource($0) })) {
            Text("The analyser's own").tag(CalSource.device)
            if !m.calSets.isEmpty { Divider() }
            ForEach(m.calSets) { set in
                Text("\(set.name)  (\(Fmt.hz(set.start, maxDecimals: 3)) – \(Fmt.hz(set.stop, maxDecimals: 3)))").tag(CalSource.set(set.name))
            }
        }
        .labelsHidden()
        .help("The analyser's own calibration is applied inside the analyser. A set kept on this Mac is applied here, to raw readings.")
    }
}

/// The one main action: a sweep. While one runs, or sweeping is continuous, it stops.
struct SweepButton: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        let running = m.continuous || m.sweeping
        let title = running ? "STOP" : "SWEEP"
        VStack(spacing: 6) {
            if look.glass {
                Button(action: act) {
                    Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .glassButton(true, prominent: !running)
                .tint(running ? nil : Brand.accent)
                .controlSize(.large)
            } else {
                Button(action: act) {
                    Text(title)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(running ? Color.primary : Color.white)
                        .background(RoundedRectangle(cornerRadius: 8).fill(running ? Color.secondary.opacity(0.2) : Brand.accent))
                }
                .buttonStyle(.plain)
            }
            ProgressView(value: m.sweeping ? m.progress : 0)
                .opacity(m.sweeping ? 1 : 0)
                .accessibilityHidden(!m.sweeping)
        }
        .disabled(!m.connected)
        .help(running ? "Stop sweeping (⌘.)" : "Run one sweep (⌘R). Continuous sweeping is in the toolbar.")
    }

    private func act() {
        if m.continuous || m.sweeping { m.stopSweeping() } else { m.runSweep() }
    }
}
