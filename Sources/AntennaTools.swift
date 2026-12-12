// The tools for working on an antenna, in the panel on the right: Tune, Compare and Limits.

import AppKit
import SwiftUI

/// A tool's card: lightly tinted when what it holds is in use.
private struct Card: ViewModifier {
    var tint: Color?

    func body(content: Content) -> some View {
        content
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(tint?.opacity(0.10) ?? Color.primary.opacity(0.04)))
    }
}

// MARK: - Tune

struct TuneTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Tune").font(.headline)
                    Spacer()
                    Button(m.tuning ? "Stop Tuning" : "Start Tuning") { m.tuning ? m.stopTuning() : m.startTuning() }
                        .glassButton(look.glass, prominent: !m.tuning)
                        .tint(m.tuning ? nil : Brand.accent)
                        .disabled(!m.connected || m.calibrating)
                        .help(m.tuning ? "Stop, and go back to the sweep there was before (⌘.)"
                                       : "Sweep around the band again and again, quickly, while you trim the antenna (⌘T)")
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Band")
                        FrequencyField(label: "Band start", value: m.tuneStart) { m.setTuneBand(start: $0, stop: max($0, m.tuneStop)) }
                        Text("to")
                        FrequencyField(label: "Band stop", value: m.tuneStop) { m.setTuneBand(start: min($0, m.tuneStart), stop: $0) }
                    }
                    GridRow {
                        Text("Sweep")
                        FrequencyField(label: "Sweep width while tuning", value: m.tuneSpan,
                                       range: 1000...(SweepPlan.maxHz - SweepPlan.minHz)) { m.setTuneSpan($0) }
                        Text("in")
                        Picker("Points", selection: Binding(get: { m.tunePoints }, set: { m.setTunePoints($0) })) {
                            ForEach(VNAModel.tunePointChoices, id: \.self) { Text("\($0) points").tag($0) }
                        }
                        .labelsHidden()
                        .help("Fewer points sweep faster; more place the dip more exactly")
                    }
                }
                Menu("Use a Band") {
                    ForEach(Band.presets.filter { $0.title != "Full" } + m.bands) { band in
                        Button(band.title) { m.setTuneBand(start: band.start, stop: band.stop) }
                            .disabled(band.start >= SweepPlan.maxHz)
                    }
                    Divider()
                    Button("The Range Being Swept") { m.setTuneBand(start: m.start, stop: m.stop) }
                        .disabled(m.tuning)
                    Button("Where the SWR Is Below 2 Now") {
                        if let s = m.sweep.flatMap({ Analysis.matchBand($0, below: 2) }), let lower = s.lower, let upper = s.upper {
                            m.setTuneBand(start: lower, stop: upper)
                        } else {
                            m.message = "The SWR isn't below 2 over a stretch with both its edges inside this sweep"
                        }
                    }
                    .disabled(m.sweep == nil)
                }
                .fixedSize()
                .help("Set the band tuned for from a band, or from what is on the charts")

                Divider()

                if let t = m.tuneReading {
                    TuneReadings(m: m, t: t)
                } else {
                    Text("The band is the stretch the antenna has to work over. Its highest SWR and the place of the dip are read from every sweep; Start Tuning makes those sweeps quick and narrow.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
    }
}

/// What the sweep on the charts says about the band: its highest SWR, where the dip is, and
/// which way to trim.
private struct TuneReadings: View {
    @ObservedObject var m: VNAModel
    let t: TuneReading

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Meter(text: t.worstSWR.map(Fmt.swr) ?? "–.––", unit: "SWR", name: "Highest SWR in the band", size: 44)
            Text(worst)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Dip").font(.caption).foregroundStyle(.secondary)
                    Text("\(Fmt.swr(t.dipSWR)) at \(Fmt.hz(t.dipFreq, decimals: decimals))").font(.callout.monospacedDigit())
                }
                GridRow {
                    Text("Offset").font(.caption).foregroundStyle(.secondary)
                    Text(place).font(.callout.monospacedDigit())
                }
                if m.tuneTrail.count > 1, let first = m.tuneTrail.first, let last = m.tuneTrail.last {
                    GridRow {
                        Text("Moved").font(.caption).foregroundStyle(.secondary)
                        Text(moved(last - first) + " since tuning started").font(.callout.monospacedDigit())
                    }
                }
            }
            .accessibilityElement(children: .combine)

            if m.tuneTrail.count > 2 {
                TuneTrail(trail: m.tuneTrail, start: m.tuneStart, stop: m.tuneStop)
                    .frame(height: 64)
            }

            Label(advice, systemImage: adviceSymbol)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Decimals of the frequency unit that show a tenth of the band's width.
    private var decimals: Int {
        let width = max(m.tuneStop - m.tuneStart, 1)
        let scale = Fmt.unit(for: m.tuneStop).scale
        return min(max(Int((-log10(width / scale / 100)).rounded(.up)), 1), 6)
    }

    private var worst: String {
        guard let swr = t.worstSWR, let f = t.worstFreq else {
            return "The sweep on the charts doesn't reach \(Fmt.hz(m.tuneStart, maxDecimals: 3)) – \(Fmt.hz(m.tuneStop, maxDecimals: 3))."
        }
        let loss = swr.isFinite ? Fmt.db(-20 * log10((swr - 1) / (swr + 1))) + " dB return loss" : "a full reflection"
        return "Highest in the band, at \(Fmt.hz(f, maxDecimals: 3)): \(loss)"
            + (t.covered ? "" : ". The sweep covers only part of the band.")
    }

    /// A distance along the band, in the band's unit and as finely as the dip is written, so
    /// the last digits don't flicker with the noise.
    private func distance(_ hz: Double) -> String? {
        let (scale, unit) = Fmt.unit(for: m.tuneStop)
        let text = String(format: "%.\(decimals)f", abs(hz) / scale)
        return Double(text) == 0 ? nil : "\(text) \(unit)"
    }

    private var place: String {
        guard let by = distance(t.offset) else { return "none: at the band's centre" }
        return "\(by) \(t.offset < 0 ? "below" : "above") the band's centre"
    }

    private func moved(_ by: Double) -> String {
        distance(by).map { (by < 0 ? "down " : "up ") + $0 } ?? "not at all"
    }

    private var matched: Bool { t.covered && (t.worstSWR ?? .infinity) <= 2 }

    private var adviceSymbol: String {
        if t.dipAtEdge { return "arrow.left.and.right" }
        if matched { return "checkmark.circle" }
        return t.offset < 0 ? "arrow.up.right" : "arrow.down.right"
    }

    private var advice: String {
        if t.dipAtEdge {
            return "The lowest SWR is at the \(t.offset < 0 ? "start" : "end") of the sweep, so the real dip may be outside it. Make the sweep wider."
        }
        let width = m.tuneStop - m.tuneStart
        if matched, abs(t.offset) < width * 0.25 { return "The SWR is below 2 over the whole band, with the dip near its centre." }
        if matched { return "The SWR is below 2 over the whole band." }
        if abs(t.offset) < width * 0.05 {
            return "The dip is at the band's centre. What is left is the match itself, not the length."
        }
        return t.offset < 0
            ? "The dip is below the band. A wire antenna that resonates too low is too long: shorten it a little, and the dip moves up."
            : "The dip is above the band. A wire antenna that resonates too high is too short: lengthen it a little, and the dip moves down."
    }
}

/// Where the dip has been since tuning started, newest on the right, with the band as a stripe.
private struct TuneTrail: View {
    let trail: [Double]
    let start: Double
    let stop: Double

    var body: some View {
        Canvas { context, size in
            let lo = min(trail.min() ?? start, start), hi = max(trail.max() ?? stop, stop)
            let pad = max((hi - lo) * 0.08, 1)
            func y(_ f: Double) -> CGFloat { size.height - CGFloat((f - (lo - pad)) / (hi - lo + 2 * pad)) * size.height }
            let band = CGRect(x: 0, y: y(stop), width: size.width, height: max(y(start) - y(stop), 1))
            context.fill(Path(band), with: .color(Brand.accent.opacity(0.12)))
            var path = Path()
            for (i, f) in trail.enumerated() {
                let p = CGPoint(x: CGFloat(i) / CGFloat(max(trail.count - 1, 1)) * (size.width - 6) + 3, y: y(f))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.stroke(path, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            if let last = trail.last {
                let p = CGPoint(x: size.width - 3, y: y(last))
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Brand.accent))
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .accessibilityElement()
        .accessibilityLabel("Where the dip has been since tuning started")
        .accessibilityValue(trail.last.map { Fmt.hz($0, maxDecimals: 3) } ?? "")
        .help("Where the dip has been since tuning started. The stripe is the band.")
    }
}

// MARK: - Compare

struct CompareTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var ui: UIState
    @ObservedObject private var look = Look.shared
    @StateObject private var name = FieldText()

    var body: some View {
        let free = SweepStore.freeName(among: m.savedSweeps.map(\.name))
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Kept sweeps").font(.headline)
                HStack(spacing: 8) {
                    TextField(free, text: Binding(get: { name.text ?? "" }, set: { name.text = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Name for the sweep")
                        .onSubmit { keep(free) }
                    Button("Keep Sweep") { keep(free) }
                        .glassButton(look.glass)
                        .disabled(m.sweep == nil || m.sweep?.allZero == true)
                        .help("Keep the sweep on the charts under this name, to compare later sweeps against")
                }
                if m.savedSweeps.isEmpty {
                    Text("Keep a sweep before you change something, and it stays on the charts behind the sweeps after it. Up to \(VNAModel.maxReferences) can be shown at once.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(m.savedSweeps) { kept in
                        SavedSweepRow(m: m, ui: ui, kept: kept)
                    }
                }
                HStack(spacing: 8) {
                    Button("Open Touchstone…") { m.importTouchstone() }
                        .help("Copy .s1p or .s2p files into the kept sweeps: from another analyser, a simulation, a datasheet")
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: SweepStore.directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(SweepStore.directory)
                    }
                    Button("Refresh") { m.refreshSavedSweeps() }
                        .help("Look again for Touchstone files in the folder")
                }
                .controlSize(.small)
            }
            .padding(12)
        }
        .confirmationDialog("Delete the kept sweep “\(ui.sweepToDelete ?? "")”?",
                            isPresented: Binding(get: { ui.sweepToDelete != nil }, set: { if !$0 { ui.sweepToDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let name = ui.sweepToDelete { m.deleteSavedSweep(name) }
                ui.sweepToDelete = nil
            }
        } message: {
            Text("Its file is removed from this Mac. This can't be undone.")
        }
    }

    private func keep(_ free: String) {
        let typed = (name.text ?? "").trimmingCharacters(in: .whitespaces)
        if m.keepSweep(as: typed.isEmpty ? free : typed) { name.text = nil }
    }
}

private struct SavedSweepRow: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var ui: UIState
    let kept: SavedSweepInfo

    var body: some View {
        let shown = m.references.first { $0.name == kept.name }
        HStack(alignment: .top, spacing: 8) {
            Toggle("Show “\(kept.name)” on the charts", isOn: Binding(get: { shown != nil }, set: { m.showReference(kept.name, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(kept.name).font(.callout.weight(.medium)).lineLimit(1)
                    if let shown { ReferenceSwatch(style: shown.style) }
                }
                Text(kept.summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text((kept.hasS21 ? "S11 and S21" : "S11 only") + " · " + kept.saved.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .modifier(Card(tint: shown.map { ReferenceStyle.color($0.style) }))
        .contextMenu {
            Button(shown == nil ? "Show on the Charts" : "Hide from the Charts") { m.showReference(kept.name, shown == nil) }
            Button("Sweep Its Range") { m.sweepRange(of: kept) }
                .disabled(!m.connected)
            Divider()
            Button("Delete…", role: .destructive) { ui.sweepToDelete = kept.name }
        }
        .help("Tick to show it on the charts. Right-click to sweep its range, or to delete it.")
    }
}

// MARK: - Limits

struct LimitsTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Limits").font(.headline)
                    VerdictBadge(verdict: m.verdict)
                    Spacer()
                    Button("Add") { m.addLimit() }
                        .glassButton(look.glass)
                        .controlSize(.small)
                        .disabled(m.limits.count >= VNAModel.maxLimits)
                        .help("Add a limit over \(Fmt.hz(m.tuneStart, maxDecimals: 3)) – \(Fmt.hz(m.tuneStop, maxDecimals: 3)), the band in the Tune tool")
                }
                if m.limits.isEmpty {
                    Text("A limit is something every sweep has to keep to, such as “SWR below 2 from 863 to 870 MHz”. It is drawn on its chart, and each sweep passes or fails.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(m.limits) { limit in
                        LimitRow(m: m, limit: limit)
                    }
                }
            }
            .padding(12)
        }
    }
}

/// One limit: what it asks, over which band, and what the sweep on the charts says about it.
private struct LimitRow: View {
    @ObservedObject var m: VNAModel
    let limit: Limit

    var body: some View {
        let result = limit.enabled ? m.limitResults[limit.id] : nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Toggle("Judge sweeps on this limit", isOn: Binding(get: { limit.enabled }, set: { on in change { $0.enabled = $1 }(on) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                Picker("Quantity", selection: Binding(get: { limit.quantity }, set: { quantity in
                    // Another quantity is another scale: it starts at its own usual limit.
                    var l = limit
                    l.quantity = quantity
                    (l.side, l.value) = quantity.usual
                    m.updateLimit(l)
                })) {
                    ForEach(Limit.Quantity.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Picker("Side", selection: Binding(get: { limit.side }, set: { side in change { $0.side = $1 }(side) })) {
                    ForEach(Limit.Side.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                NumberField(label: "Limit value", value: limit.value, range: limit.quantity.range,
                            decimals: limit.quantity == .swr ? 2 : 1) { v in change { $0.value = $1 }(v) }
                    .frame(width: 56)
                if limit.quantity != .swr { Text("dB").foregroundStyle(.secondary) }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text("from").foregroundStyle(.secondary)
                FrequencyField(label: "Limit start", value: limit.start) { v in change { $0.start = $1 }(v) }
                Text("to").foregroundStyle(.secondary)
                FrequencyField(label: "Limit stop", value: limit.stop) { v in change { $0.stop = $1 }(v) }
                Spacer(minLength: 0)
                Button { m.removeLimit(limit.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Remove this limit")
                    .accessibilityLabel("Remove the limit \(limit.sentence)")
            }
            Label(verdict(result), systemImage: limit.enabled ? LimitStyle.symbol(result?.state) : "pause.circle")
                .font(.caption.monospacedDigit())
                .foregroundStyle(limit.enabled ? LimitStyle.color(result?.state) : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(Card(tint: result?.state == .pass ? LimitStyle.pass : result?.state == .fail ? LimitStyle.fail : nil))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(limit.sentence)
    }

    /// A setter for one field of the limit.
    private func change<T>(_ set: @escaping (inout Limit, T) -> Void) -> (T) -> Void {
        { value in
            var l = limit
            set(&l, value)
            m.updateLimit(l)
        }
    }

    private func verdict(_ result: LimitResult?) -> String {
        guard limit.enabled else { return "Switched off" }
        guard let result else { return "No sweep yet" }
        func amount(_ v: Double) -> String {
            limit.quantity == .swr ? Fmt.swr(v) : Fmt.db(v) + " dB"
        }
        func gap(_ v: Double) -> String {
            limit.quantity == .swr ? Fmt.field(abs(v), maxDecimals: 2) : Fmt.field(abs(v), maxDecimals: 1) + " dB"
        }
        var found = ""
        if let worst = result.worst, let f = result.worstFreq {
            found = "\(limit.side == .below ? "highest" : "lowest") \(amount(worst)) at \(Fmt.hz(f, maxDecimals: 3))"
        }
        switch result.state {
        case .pass:
            return "Passes: \(found), \(gap(result.margin ?? 0)) to spare"
        case .fail:
            let by = result.margin.map { $0.isFinite ? ", \(gap($0)) \(limit.side == .below ? "over" : "under")" : "" } ?? ""
            return "Fails: \(found)\(by)"
        case let .unknown(why):
            return found.isEmpty ? why : "\(why). So far: \(found)"
        }
    }
}
