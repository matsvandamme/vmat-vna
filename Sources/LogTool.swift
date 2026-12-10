// The Log tool: a reading taken from the sweeps over time, its timeline, and its file.

import AppKit
import SwiftUI

/// What the Log tool's fields hold before a log starts.
final class LogSetup: ObservableObject {
    @Published var followDip = true
    @Published var freq: Double = 868e6
    @Published var interval: Double = 0
    @Published var narrow = false
    @Published var quantity = LogQuantity.swr
}

struct LogTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var setup: LogSetup
    @ObservedObject private var look = Look.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Log").font(.headline)
                    if m.logging {
                        Label("Recording", systemImage: "record.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LimitStyle.fail)
                    }
                    Spacer()
                    Button(m.logging ? "Stop" : "Start") { m.logging ? m.stopLogging() : start() }
                        .glassButton(look.glass, prominent: !m.logging)
                        .tint(m.logging ? nil : Brand.accent)
                        .disabled(!m.connected || m.calibrating || m.tuning)
                        .help(m.logging ? "Stop the log; its file stays" : "Record a reading over time, from every sweep or one every so often")
                }

                Group {
                    Picker("Follow", selection: $setup.followDip) {
                        Text("The dip, wherever it is").tag(true)
                        Text("One frequency").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    if !setup.followDip {
                        HStack(spacing: 8) {
                            FrequencyField(label: "Frequency to log", value: setup.freq) { setup.freq = $0 }
                            Button("Active Marker") {
                                if let f = m.focus?.reading.freq { setup.freq = f }
                            }
                            .controlSize(.small)
                            .disabled(m.focus == nil)
                            .help("Take the frequency of the active marker, or of the lowest SWR")
                        }
                        Toggle("Sweep only around it: several readings a second", isOn: $setup.narrow)
                            .help("While logging, the sweep is narrowed to \(Fmt.hz(VNAModel.narrowLogSpan)) around the frequency, \(VNAModel.narrowLogPoints) points. The sweep there was comes back when the log stops.")
                    }
                    HStack {
                        Text("A reading")
                        Picker("Interval", selection: $setup.interval) {
                            ForEach(VNAModel.logIntervals, id: \.self) { Text(Self.intervalText($0)).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                .disabled(m.logging)

                Divider()

                if m.logSamples.isEmpty {
                    Text(m.logging ? "Waiting for the first reading…"
                                   : "Each reading is taken from a sweep, with the calibration in use, and written to a CSV file as it comes, so a long log survives the app.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("Show", selection: $setup.quantity) {
                        ForEach(LogQuantity.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    TimelineChart(samples: m.logSamples, quantity: setup.quantity)
                        .frame(height: 180)
                    LogSummary(m: m, quantity: setup.quantity)
                }
                if m.logFile != nil {
                    HStack(spacing: 8) {
                        Button("Export CSV…") { m.exportLog() }
                        Button("Show in Finder") {
                            if let url = m.logFile { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
        }
    }

    private func start() {
        if let problem = m.startLogging(setup.followDip ? .dip : .frequency(setup.freq), interval: setup.interval,
                                        narrow: !setup.followDip && setup.narrow) {
            m.message = problem
        }
    }

    static func intervalText(_ s: Double) -> String {
        if s == 0 { return "from every sweep" }
        if s < 60 { return "every \(Int(s)) s" }
        return "every \(Int(s / 60)) min"
    }
}

/// Under the timeline: how many readings over how long, and what the quantity did.
private struct LogSummary: View {
    @ObservedObject var m: VNAModel
    let quantity: LogQuantity

    var body: some View {
        let samples = m.logSamples
        VStack(alignment: .leading, spacing: 4) {
            if let first = samples.first, let last = samples.last {
                Text("\(samples.count) readings \(m.logTarget.title) over \(Self.duration(last.time.timeIntervalSince(first.time)))"
                     + (m.logMisses > 0 ? ", \(m.logMisses) sweeps without one" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let s = LogStats.of(samples, quantity) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                    GridRow {
                        value("Now", quantity.text(s.last))
                        value("Lowest", quantity.text(s.min))
                        value("Highest", quantity.text(s.max))
                    }
                    GridRow {
                        value("Mean", quantity.text(s.mean))
                        value("Change", quantity == .dipFreq ? Fmt.hz(s.last - s.first, maxDecimals: 3) : quantity.text(s.last - s.first))
                        Text("")
                    }
                }
            } else {
                Text("No \(quantity.title.lowercased()) in these readings").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func value(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(text).font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func duration(_ s: TimeInterval) -> String {
        if s < 60 { return String(format: "%.0f s", s) }
        if s < 3600 { return String(format: "%d min %02d s", Int(s) / 60, Int(s) % 60) }
        return String(format: "%d h %02d min", Int(s) / 3600, Int(s) % 3600 / 60)
    }
}

/// A quantity against time. Hover for the reading at a moment.
struct TimelineChart: View {
    let samples: [LogSample]
    let quantity: LogQuantity
    @StateObject private var hover = TimelineHover()

    var body: some View {
        let shown = LogThinning.thin(samples, to: 800, by: quantity)
        let values = shown.map(quantity.value).filter(\.isFinite)
        let (lo, hi) = (values.min() ?? 0, values.max() ?? 1)
        let pad = max((hi - lo) * 0.08, quantity == .swr ? 0.02 : (quantity == .dipFreq ? 1000 : 0.1))
        let axis = ChartAxis(lower: lo - pad, upper: hi + pad, step: ChartMath.niceStep(hi - lo + 2 * pad, target: 4))
        let t0 = shown.first?.time ?? Date(), t1 = shown.last?.time ?? Date()
        let span = max(t1.timeIntervalSince(t0), 1)
        GeometryReader { geo in
            let plot = CGRect(x: 0, y: 4, width: max(geo.size.width - 52, 1), height: max(geo.size.height - 20, 1))
            let x = { (t: Date) in plot.minX + CGFloat(t.timeIntervalSince(t0) / span) * plot.width }
            let y = { (v: Double) in plot.maxY - CGFloat((v - axis.lower) / (axis.upper - axis.lower)) * plot.height }
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    var grid = Path()
                    for tick in axis.ticks {
                        grid.move(to: CGPoint(x: plot.minX, y: y(tick)))
                        grid.addLine(to: CGPoint(x: plot.maxX, y: y(tick)))
                        context.draw(Text(label(tick, axis.step)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                     at: CGPoint(x: plot.maxX + 4, y: y(tick)), anchor: .leading)
                    }
                    context.stroke(grid, with: .color(Brand.grid), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    context.stroke(Path(plot), with: .color(Brand.grid), lineWidth: 0.5)
                    context.draw(Text(Self.clock(t0)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: plot.minX, y: plot.maxY + 9), anchor: .leading)
                    context.draw(Text(Self.clock(t1)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: plot.maxX, y: plot.maxY + 9), anchor: .trailing)
                    var line = Path()
                    var pen = false
                    for s in shown {
                        let v = quantity.value(s)
                        guard v.isFinite else { pen = false; continue }
                        let p = CGPoint(x: x(s.time), y: y(v))
                        if pen { line.addLine(to: p) } else { line.move(to: p) }
                        pen = true
                    }
                    var inner = context
                    inner.clip(to: Path(plot.insetBy(dx: -1, dy: -1)))
                    inner.stroke(line, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    if shown.count == 1, let s = shown.first, quantity.value(s).isFinite {
                        let p = CGPoint(x: plot.midX, y: y(quantity.value(s)))
                        inner.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Brand.accent))
                    }
                }
                if let s = hover.sample {
                    let v = quantity.value(s)
                    let px = x(s.time)
                    Path { p in
                        p.move(to: CGPoint(x: px, y: plot.minY))
                        p.addLine(to: CGPoint(x: px, y: plot.maxY))
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.clock(s.time)).font(.caption2).foregroundStyle(.secondary)
                        Text(quantity.text(v)).font(.caption.weight(.semibold).monospacedDigit())
                    }
                    .padding(5)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Brand.card).shadow(color: .black.opacity(0.15), radius: 3, y: 1))
                    .offset(x: px + 110 < plot.maxX ? px + 6 : px - 110, y: plot.minY + 2)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(p):
                    let t = t0.addingTimeInterval(Double((p.x - plot.minX) / plot.width) * span)
                    hover.sample = shown.min { abs($0.time.timeIntervalSince(t)) < abs($1.time.timeIntervalSince(t)) }
                case .ended:
                    hover.sample = nil
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(quantity.title) over time")
        .accessibilityValue(samples.last.map { quantity.text(quantity.value($0)) } ?? "No readings")
    }

    private func label(_ v: Double, _ step: Double) -> String {
        if quantity == .dipFreq { return Fmt.hz(v, maxDecimals: 3) }
        return Fmt.field(v, maxDecimals: step < 0.1 ? 3 : step < 1 ? 2 : 0).replacingOccurrences(of: "-", with: "−")
    }

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .standard) }
}

final class TimelineHover: ObservableObject {
    @Published var sample: LogSample?
}
