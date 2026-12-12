// The tools for other things than antennas: Filter, and (below) Cable and Component.

import SwiftUI

/// A row of label and value in a tool's read-out grid.
struct ReadoutRow: View {
    let label: String
    let value: String
    var note: String?

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.callout.monospacedDigit()).textSelection(.enabled)
                if let note { Text(note).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
    }
}

// MARK: - Filter

struct FilterTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Filter").font(.headline)
                    Spacer()
                    Button("Show Its Charts") { Shared.chartPrefs.showFilterCharts() }
                        .glassButton(look.glass)
                        .controlSize(.small)
                        .help("S21 gain, S21 group delay and return loss in the three stacked charts")
                }
                if let sweep = m.sweep, let r = FilterReading.from(sweep) {
                    Readout(r: r)
                    HStack(spacing: 8) {
                        Button("Mark 3 dB Edges") { m.setMarkers([r.band3?.lower, r.peakFreq, r.band3?.upper].compactMap { $0 }) }
                            .disabled(r.band3 == nil)
                        Button("Centre the Sweep") {
                            let centre = r.centre ?? r.peakFreq
                            let width = max((r.band40?.width ?? r.band20?.width ?? r.band3?.width ?? m.span / 4) * 1.6, 1000)
                            m.setRange(start: centre - width / 2, stop: centre + width / 2)
                        }
                        .help("Sweep the filter's band and its skirts down to about 40 dB")
                    }
                    .controlSize(.small)
                } else {
                    Text(m.sweep == nil
                         ? "Connect the filter between port 1 and port 2 and sweep across it. The kind of filter, its loss, widths, Q, shape and delay are read from S21."
                         : FilterReading.problem(m.sweep) ?? "")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
    }

    private struct Readout: View {
        let r: FilterReading

        var body: some View {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ReadoutRow(label: "Kind", value: r.kind.rawValue.capitalized)
                if r.kind == .bandStop, let f = r.notchFreq, let depth = r.notchDepth {
                    ReadoutRow(label: "Notch", value: "\(Fmt.db(depth)) dB deep", note: "at \(Fmt.hz(f, maxDecimals: 3))")
                }
                ReadoutRow(label: "Insertion loss", value: "\(Fmt.db(r.insertionLoss, decimals: 2)) dB", note: "at \(Fmt.hz(r.peakFreq, maxDecimals: 3))")
                if let centre = r.centre { ReadoutRow(label: "Centre", value: Fmt.hz(centre, maxDecimals: 3)) }
                width("3 dB", r.band3)
                if let q = r.q { ReadoutRow(label: "Q", value: Fmt.field(q, maxDecimals: q < 10 ? 2 : 1)) }
                width("6 dB", r.band6)
                width("20 dB", r.band20)
                width("40 dB", r.band40)
                width("60 dB", r.band60)
                if let sf = r.shapeFactor, let over = r.shapeOver {
                    ReadoutRow(label: "Shape factor", value: Fmt.field(sf, maxDecimals: 2), note: "\(over) dB width over 3 dB width")
                }
                if let ripple = r.ripple { ReadoutRow(label: "Ripple", value: "\(Fmt.db(ripple, decimals: 2)) dB") }
                if let rl = r.passbandReturnLoss { ReadoutRow(label: "Return loss", value: "\(Fmt.db(rl)) dB", note: "worst within 1 dB of the peak") }
                if let d = r.delayAtPeak {
                    ReadoutRow(label: "Group delay", value: Fmt.seconds(d), note: r.delaySpread.map { "varies by \(Fmt.seconds($0)) across the 3 dB band" })
                }
            }
            .accessibilityElement(children: .combine)
        }

        @ViewBuilder
        private func width(_ name: String, _ s: Stretch?) -> some View {
            if let s {
                let text = Fmt.stretch(s)
                if s.lower == nil, s.upper == nil {
                    ReadoutRow(label: "\(name) band", value: "not reached", note: "S21 stays within \(name) of its peak across the sweep")
                } else {
                    ReadoutRow(label: "\(name) band", value: s.width.map { Fmt.hz($0, maxDecimals: 3) } ?? text.text, note: s.width == nil ? text.note : text.text)
                }
            }
        }
    }
}

// MARK: - Cable

/// The Cable tool's velocity factor, kept between launches.
final class CableSetup: ObservableObject {
    @Published var velocityFactor: Double { didSet { Prefs.store.set(velocityFactor, forKey: "velocityFactor") } }
    /// A length to work the velocity factor out from; 0 when none is given.
    @Published var knownLength = 0.0

    static let cables: [(name: String, vf: Double)] = [
        ("Solid PE (RG58, RG174, RG213)", 0.66), ("PTFE (RG316, RG142)", 0.695), ("Foam PE (LMR, Aircell)", 0.85),
        ("Ladder line", 0.91), ("Air", 1.0),
    ]

    init() { velocityFactor = Prefs.store.object(forKey: "velocityFactor") as? Double ?? 0.66 }
}

struct CableTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var setup: CableSetup

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cable").font(.headline)
                HStack(spacing: 8) {
                    Text("Velocity factor")
                    NumberField(label: "Velocity factor", value: setup.velocityFactor, range: 0.1...1, decimals: 3) { setup.velocityFactor = $0 }
                        .frame(width: 64)
                    Menu("Cable") {
                        ForEach(CableSetup.cables, id: \.name) { c in
                            Button("\(c.name): \(Fmt.field(c.vf, maxDecimals: 3))") { setup.velocityFactor = c.vf }
                        }
                    }
                    .fixedSize()
                }
                if let sweep = m.sweep, !sweep.allZero {
                    if let r = CableReading.from(sweep, velocityFactor: setup.velocityFactor) {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                            ReadoutRow(label: "Length", value: Self.metres(r.length), note: "from the phase, there and back \(Fmt.seconds(r.roundTrip))")
                            ReadoutRow(label: "Loss", value: "\(Fmt.db(r.loss, decimals: 2)) dB", note: "one way, at \(Fmt.hz(r.lossAt, maxDecimals: 3))")
                        }
                        HStack(spacing: 6) {
                            Text("Known length")
                            NumberField(label: "Known length in metres", value: setup.knownLength, range: 0...10_000, decimals: 3) { setup.knownLength = $0 }
                                .frame(width: 72)
                            Text("m")
                            if setup.knownLength > 0, let vf = CableReading.velocityFactor(roundTrip: r.roundTrip, length: setup.knownLength) {
                                Text("→ factor \(Fmt.field(vf, maxDecimals: 3))").monospacedDigit()
                                Button("Use") { setup.velocityFactor = min(max(vf, 0.1), 1) }
                                    .controlSize(.small)
                            }
                        }
                        .font(.callout)
                        .help("Measured the cable's length? Give it, and the velocity factor follows from the phase")
                    }
                    Divider()
                    if let td = TimeDomain.from(sweep, velocityFactor: setup.velocityFactor) {
                        Text("Reflections along it").font(.subheadline.weight(.semibold))
                        TimeDomainChart(td: td)
                            .frame(height: 170)
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                            ForEach(Array(td.peaks.prefix(3).enumerated()), id: \.offset) { k, p in
                                ReadoutRow(label: k == 0 ? "Strongest" : "Then", value: Self.metres(p.distance), note: "\(Fmt.db(p.level)) dB")
                            }
                        }
                        Text("It sees up to \(Self.metres(td.range)) along the cable; for further, use more points or a narrower sweep. Steps of \(Self.metres(td.resolution)).")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("The time domain needs at least 16 evenly spaced points.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Impedance along it").font(.subheadline.weight(.semibold))
                    if let p = ImpedanceProfile.from(sweep, velocityFactor: setup.velocityFactor) {
                        ImpedanceProfileChart(p: p)
                            .frame(height: 170)
                        Text("50 Ω all along is a good 50 Ω line. A step up or down is a piece of another impedance; a short bump up is an inductive spot (a connector, a kink), a dip a capacitive one (a crushed spot). It sees up to \(Self.metres(p.range)), in steps of \(Self.metres(p.resolution)).")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(ImpedanceProfile.problem(sweep) ?? "")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Sweep from \(Fmt.hz(SweepPlan.minHz))") { m.setRange(start: SweepPlan.minHz, stop: max(m.stop, 500e6)) }
                            .controlSize(.small)
                            .help("The same top frequency, from the bottom of the analyser's range: what the impedance profile needs")
                    }
                } else {
                    Text("Connect the cable to port 1, open or shorted at its far end (or with what it feeds), and sweep. The wider the sweep, the finer the time domain; the more points, the further it sees.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
    }

    static func metres(_ m: Double) -> String {
        guard m.isFinite else { return "–" }
        return abs(m) < 1 ? String(format: "%.1f cm", m * 100) : String(format: abs(m) < 100 ? "%.3f m" : "%.1f m", m)
    }
}

/// The time-domain response: level in dB against distance, with its strongest peaks marked.
struct TimeDomainChart: View {
    let td: TimeDomain

    var body: some View {
        // Out to the furthest a sweep can see; the rest of the transform repeats it.
        let count = td.distances.firstIndex { $0 > td.range } ?? td.distances.count
        let step = max(1, count / 1200)
        let idx = Array(stride(from: 0, to: count, by: step))
        let top = 0.0, bottom = max(-80, ((td.levels[..<count].min() ?? -60) / 10).rounded(.down) * 10)
        GeometryReader { geo in
            let plot = CGRect(x: 0, y: 4, width: max(geo.size.width - 40, 1), height: max(geo.size.height - 20, 1))
            let maxD = td.distances[max(count - 1, 0)]
            let x = { (d: Double) in plot.minX + CGFloat(d / max(maxD, 1e-9)) * plot.width }
            let y = { (v: Double) in plot.maxY - CGFloat((min(max(v, bottom), top) - bottom) / (top - bottom)) * plot.height }
            Canvas { context, _ in
                var grid = Path()
                for v in stride(from: bottom, through: top, by: 20) {
                    grid.move(to: CGPoint(x: plot.minX, y: y(v)))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y(v)))
                    context.draw(Text(Fmt.field(v, maxDecimals: 0).replacingOccurrences(of: "-", with: "−")).font(.caption2).foregroundStyle(.secondary),
                                 at: CGPoint(x: plot.maxX + 4, y: y(v)), anchor: .leading)
                }
                let dStep = ChartMath.niceStep(maxD, target: 4)
                for d in stride(from: 0, through: maxD, by: dStep) {
                    grid.move(to: CGPoint(x: x(d), y: plot.minY))
                    grid.addLine(to: CGPoint(x: x(d), y: plot.maxY))
                    context.draw(Text(Fmt.field(d, maxDecimals: 2) + (d == 0 ? "" : " m")).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x(d), y: plot.maxY + 9), anchor: d == 0 ? .leading : .center)
                }
                context.stroke(grid, with: .color(Brand.grid), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                context.stroke(Path(plot), with: .color(Brand.grid), lineWidth: 0.5)
                var line = Path()
                for (k, i) in idx.enumerated() {
                    let p = CGPoint(x: x(td.distances[i]), y: y(td.levels[i]))
                    if k == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                context.stroke(line, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                for (k, p) in td.peaks.prefix(3).enumerated() where p.distance <= maxD {
                    let c = CGPoint(x: x(p.distance), y: y(p.level))
                    context.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)), with: .color(Brand.swr))
                    context.draw(Text("\(k + 1)").font(.caption2.weight(.bold)), at: CGPoint(x: c.x + 6, y: c.y - 7), anchor: .leading)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Reflections along the cable")
        .accessibilityValue(td.peaks.first.map { "Strongest at \(CableTool.metres($0.distance)), \(Fmt.db($0.level)) dB" } ?? "None")
    }
}

/// The impedance along the cable: ohms against distance, with the 50 Ω a matched line reads.
struct ImpedanceProfileChart: View {
    let p: ImpedanceProfile

    var body: some View {
        let count = p.distances.count
        let step = max(1, count / 1200)
        let idx = Array(stride(from: 0, to: count, by: step))
        // 0 to 150 Ω, or higher to show a high-impedance piece; an open end runs off the top.
        let seen = p.ohms.filter(\.isFinite).sorted()
        let typical = seen.isEmpty ? 100 : seen[min(seen.count - 1, seen.count * 9 / 10)]
        let top = max(150, min(((typical * 1.2) / 50).rounded(.up) * 50, 500))
        GeometryReader { geo in
            let plot = CGRect(x: 0, y: 4, width: max(geo.size.width - 40, 1), height: max(geo.size.height - 20, 1))
            let maxD = p.distances.last ?? 1
            let x = { (d: Double) in plot.minX + CGFloat(d / max(maxD, 1e-9)) * plot.width }
            let y = { (v: Double) in plot.maxY - CGFloat(min(max(v, 0), top) / top) * plot.height }
            Canvas { context, _ in
                var grid = Path()
                let vStep = ChartMath.niceStep(top, target: 3)
                for v in stride(from: 0, through: top, by: vStep) {
                    grid.move(to: CGPoint(x: plot.minX, y: y(v)))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y(v)))
                    context.draw(Text("\(Fmt.field(v, maxDecimals: 0)) Ω").font(.caption2).foregroundStyle(.secondary),
                                 at: CGPoint(x: plot.maxX + 4, y: y(v)), anchor: .leading)
                }
                let dStep = ChartMath.niceStep(maxD, target: 4)
                for d in stride(from: 0, through: maxD, by: dStep) {
                    grid.move(to: CGPoint(x: x(d), y: plot.minY))
                    grid.addLine(to: CGPoint(x: x(d), y: plot.maxY))
                    context.draw(Text(Fmt.field(d, maxDecimals: 2) + (d == 0 ? "" : " m")).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x(d), y: plot.maxY + 9), anchor: d == 0 ? .leading : .center)
                }
                context.stroke(grid, with: .color(Brand.grid), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                context.stroke(Path(plot), with: .color(Brand.grid), lineWidth: 0.5)
                var matched = Path()
                matched.move(to: CGPoint(x: plot.minX, y: y(RF.z0)))
                matched.addLine(to: CGPoint(x: plot.maxX, y: y(RF.z0)))
                context.stroke(matched, with: .color(Brand.swr.opacity(0.6)), style: StrokeStyle(lineWidth: 0.8, dash: [5, 4]))
                var line = Path()
                for (k, i) in idx.enumerated() {
                    let q = CGPoint(x: x(p.distances[i]), y: y(p.ohms[i]))
                    if k == 0 { line.move(to: q) } else { line.addLine(to: q) }
                }
                var inner = context
                inner.clip(to: Path(plot))
                inner.stroke(line, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Impedance along the cable")
        .accessibilityValue("\(Fmt.field(p.ohms(at: 0.05), maxDecimals: 0)) ohm at the start")
    }
}

// MARK: - Component

struct ComponentTool: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Component").font(.headline)
                if let focus = m.focus, let sweep = m.sweep {
                    let c = ComponentReading.from(focus.reading.s11, at: focus.reading.freq)
                    Text("\(focus.label), \(Fmt.hz(focus.reading.freq, maxDecimals: 6))").font(.caption).foregroundStyle(.secondary)
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                        ReadoutRow(label: "Looks like", value: c.kind.rawValue.capitalized,
                                   note: c.kind == .openCircuit ? "or above \(Self.ohms(ComponentReading.openAbove)), more than a 50 Ω analyser measures well" : nil)
                        ReadoutRow(label: "Impedance", value: Fmt.impedance(c.z) + " Ω",
                                   note: c.magnitude.isFinite ? "|Z| \(Fmt.field(c.magnitude, maxDecimals: c.magnitude < 100 ? 2 : 0)) Ω at \(Fmt.field(c.phase, maxDecimals: 1).replacingOccurrences(of: "-", with: "−"))°" : nil)
                        ReadoutRow(label: "Series", value: "R " + Self.ohms(c.z.re), note: c.seriesElement.map { "with " + Fmt.element($0.kind, $0.value) })
                        ReadoutRow(label: "Parallel", value: "R " + Self.ohms(c.parallelR), note: c.parallelElement.map { "with " + Fmt.element($0.kind, $0.value) })
                        ReadoutRow(label: "Q", value: c.q.isFinite ? Fmt.field(c.q, maxDecimals: c.q < 10 ? 2 : 1) : "∞",
                                   note: c.q.isFinite && c.q > 0 ? "loss tangent \(Fmt.field(1 / c.q, maxDecimals: 4))" : nil)
                    }
                    let srf = ComponentReading.resonances(sweep)
                    if !srf.isEmpty {
                        Divider()
                        Text("Resonances in this sweep").font(.subheadline.weight(.semibold))
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                            ForEach(Array(srf.prefix(4).enumerated()), id: \.offset) { _, r in
                                ReadoutRow(label: r.series ? "Series" : "Parallel", value: Fmt.hz(r.freq, maxDecimals: 3),
                                           note: r.series ? "R \(Self.ohms(r.ohms)) there" : nil)
                            }
                        }
                        Button("Mark Them") { m.setMarkers(srf.prefix(8).map(\.freq)) }
                            .controlSize(.small)
                    }
                    Text("Read at the active marker, or at the lowest SWR without one. Values hold for this frequency: a real part's L, C and R change with it.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Put the component on port 1, as close to the calibration plane as it will go, and sweep. Its values are read at the active marker.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
    }

    static func ohms(_ r: Double) -> String {
        guard r.isFinite else { return "∞" }
        let a = abs(r)
        if a >= 1e6 { return String(format: "%.2f MΩ", r / 1e6) }
        if a >= 1e3 { return String(format: "%.2f kΩ", r / 1e3) }
        return String(format: a < 10 ? "%.3f Ω" : "%.1f Ω", r)
    }
}
