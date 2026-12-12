// One of the stacked charts: a quantity against frequency, with the markers on it and the
// pointer's crosshair and read-out over it.

import SwiftUI

/// Where things are inside a chart.
struct TraceLayout {
    /// The column of scale labels on the right, and the row of frequencies underneath.
    static let labelColumn: CGFloat = 44
    static let freqRow: CGFloat = 16

    let plot: CGRect
    let start: Double
    let stop: Double
    let axis: ChartAxis

    init(size: CGSize, start: Double, stop: Double, axis: ChartAxis) {
        // A few points clear at the top, so a trace on the highest grid line isn't cut in half.
        plot = CGRect(x: 0, y: 5, width: max(size.width - Self.labelColumn, 1), height: max(size.height - Self.freqRow - 5, 1))
        self.start = start
        self.stop = stop
        self.axis = axis
    }

    func x(_ f: Double) -> CGFloat {
        plot.minX + CGFloat((f - start) / max(stop - start, 1e-9)) * plot.width
    }

    /// Infinite values land one plot height outside, which the clipping hides.
    func y(_ v: Double) -> CGFloat {
        let span = max(axis.upper - axis.lower, 1e-12)
        let clamped = min(max(v, axis.lower - span), axis.upper + span)
        return plot.maxY - CGFloat((clamped - axis.lower) / span) * plot.height
    }

    func freq(at x: CGFloat) -> Double {
        start + Double(min(max((x - plot.minX) / plot.width, 0), 1)) * (stop - start)
    }
}

struct TraceChart: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var prefs: ChartPrefs
    let hover: ChartHover
    @ObservedObject var zoom = Shared.zoom
    let slot: Int
    /// The band being tuned for is shaded on the chart.
    var showBand = false

    var body: some View {
        let kind = prefs.kinds[slot]
        let sweep = m.sweep.flatMap { $0.allZero ? nil : $0 }
        let values = sweep.map { s in s.freqs.indices.map { kind.value(s, $0) } } ?? []
        let missing = kind.needsS21 && sweep?.hasS21 == false
        let (from, to) = (sweep?.start ?? m.start, sweep?.stop ?? m.stop)
        // The kept sweeps that have this quantity, and the limits on it that are in view.
        let references = missing ? [] : m.references.filter { !kind.needsS21 || $0.sweep.hasS21 }.map { r in
            TracedReference(name: r.name, style: r.style, freqs: r.sweep.freqs, values: r.sweep.freqs.indices.map { kind.value(r.sweep, $0) })
        }
        let limits = missing ? [] : m.limits.filter { $0.enabled && $0.quantity.kind == kind && $0.start <= to && $0.stop >= from }
        // The axis has room for all of them.
        let inView = references.flatMap { r in r.freqs.indices.filter { r.freqs[$0] >= from && r.freqs[$0] <= to }.map { r.values[$0] } }
        // (A limit gets a little of the side it forbids, so its line isn't on the chart's edge.)
        let beyond = limits.map { $0.value + ($0.side == .below ? 1 : -1) * (kind == .swr ? 0.25 : 3) }
        let axis = prefs.scales[slot] ?? ChartMath.axis(kind, values: missing ? [] : values + inView + beyond)
        VStack(alignment: .leading, spacing: 2) {
            TraceHeader(m: m, prefs: prefs, hover: hover, slot: slot)
            GeometryReader { geo in
                let layout = TraceLayout(size: geo.size, start: from, stop: to, axis: axis)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        grid(&context, layout, kind)
                        if showBand { band(&context, layout) }
                        for r in references {
                            trace(&context, layout, r.freqs, r.values, ReferenceStyle.color(r.style), ReferenceStyle.stroke(r.style))
                        }
                        for limit in limits { line(&context, layout, limit) }
                        if let sweep, !missing {
                            trace(&context, layout, sweep.freqs, values, kind.color, StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                            markers(&context, layout, sweep, values, kind.color)
                        }
                    }
                    if missing {
                        Text("No S21: the calibration in use has no through")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(width: layout.plot.width, height: layout.plot.height)
                            .offset(y: layout.plot.minY)
                    } else if let sweep {
                        TraceHover(m: m, hover: hover, slot: slot, kind: kind, sweep: sweep, layout: layout, references: references)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(p):
                        hover.set(p.x <= layout.plot.maxX ? sweep?.index(nearest: layout.freq(at: p.x)) : nil, slot: slot)
                    case .ended:
                        hover.clear()
                    }
                }
                // Click or drag: the active marker goes there (the first click adds marker 1).
                // ⌥-drag: pick a range to sweep.
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    if zoom.slot == slot || (zoom.slot == nil && NSEvent.modifierFlags.contains(.option) && drag.translation == .zero) {
                        zoom.slot = slot
                        zoom.from = drag.startLocation.x
                        zoom.to = drag.location.x
                        return
                    }
                    guard let sweep, let i = sweep.index(nearest: layout.freq(at: drag.location.x)) else { return }
                    m.placeMarker(at: sweep.freqs[i])
                }.onEnded { drag in
                    guard zoom.slot == slot else { return }
                    zoom.slot = nil
                    guard abs(drag.location.x - drag.startLocation.x) > 6 else { return }
                    m.zoom(to: layout.freq(at: drag.startLocation.x), layout.freq(at: drag.location.x))
                })
                .overlay(alignment: .topLeading) {
                    if zoom.slot == slot {
                        let a = min(zoom.from, zoom.to), b = max(zoom.from, zoom.to)
                        Rectangle()
                            .fill(Brand.accent.opacity(0.12))
                            .overlay(Rectangle().stroke(Brand.accent.opacity(0.6), lineWidth: 1))
                            .frame(width: max(b - a, 1), height: layout.plot.height)
                            .offset(x: a, y: layout.plot.minY)
                            .allowsHitTesting(false)
                    }
                }
                .contextMenu { ChartMenu(m: m, prefs: prefs, slot: slot) }
                .help("Click to place the active marker. ⌥-drag to sweep a range. Right-click for the scale and zoom.")
            }
            .frame(minHeight: 96)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.title + " chart")
        .accessibilityValue(spoken(kind))
    }

    private func grid(_ context: inout GraphicsContext, _ l: TraceLayout, _ kind: TraceKind) {
        var lines = Path()
        for tick in l.axis.ticks {
            let y = l.y(tick)
            lines.move(to: CGPoint(x: l.plot.minX, y: y))
            lines.addLine(to: CGPoint(x: l.plot.maxX, y: y))
            context.draw(Text(label(tick, step: l.axis.step)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: l.plot.maxX + 6, y: y), anchor: .leading)
        }
        let (scale, unit) = Fmt.unit(for: l.stop)
        let ticks = ChartMath.frequencyTicks(start: l.start, stop: l.stop, width: Double(l.plot.width))
        for tick in ticks {
            let x = l.x(tick)
            lines.move(to: CGPoint(x: x, y: l.plot.minY))
            lines.addLine(to: CGPoint(x: x, y: l.plot.maxY))
            // Labels stay inside the plot's width, so the last one doesn't run into the unit.
            guard x > 14, x < l.plot.maxX - 14 else { continue }
            context.draw(Text(Fmt.field(tick / scale, maxDecimals: 6)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: x, y: l.plot.maxY + 9), anchor: .center)
        }
        context.stroke(lines, with: .color(Brand.grid), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
        context.stroke(Path(l.plot), with: .color(Brand.grid), lineWidth: 0.5)
        context.draw(Text(unit).font(.caption2).foregroundStyle(.secondary),
                     at: CGPoint(x: l.plot.maxX + 6, y: l.plot.maxY + 9), anchor: .leading)
    }

    private func label(_ v: Double, step: Double) -> String {
        Fmt.field(v, maxDecimals: step < 1 ? 2 : 0).replacingOccurrences(of: "-", with: "−")
    }

    private func trace(_ context: inout GraphicsContext, _ l: TraceLayout, _ freqs: [Double], _ values: [Double],
                       _ color: Color, _ style: StrokeStyle) {
        var path = Path()
        var pen = false
        for i in values.indices {
            // A kept sweep can run on far outside the range in view: only what is near it is drawn.
            let x = l.x(freqs[i])
            guard !values[i].isNaN, x > l.plot.minX - 2000, x < l.plot.maxX + 2000 else { pen = false; continue }
            let p = CGPoint(x: x, y: l.y(values[i]))
            if pen { path.addLine(to: p) } else { path.move(to: p) }
            pen = true
        }
        var inner = context
        inner.clip(to: Path(l.plot))
        inner.stroke(path, with: .color(color), style: style)
    }

    /// The band being tuned for: a light stripe from top to bottom.
    private func band(_ context: inout GraphicsContext, _ l: TraceLayout) {
        let (a, b) = (l.x(m.tuneStart), l.x(m.tuneStop))
        guard b >= l.plot.minX, a <= l.plot.maxX else { return }
        var inner = context
        inner.clip(to: Path(l.plot))
        let stripe = CGRect(x: a, y: l.plot.minY, width: max(b - a, 1), height: l.plot.height)
        inner.fill(Path(stripe), with: .color(Brand.accent.opacity(0.09)))
        var edges = Path()
        for x in [a, b] {
            edges.move(to: CGPoint(x: x, y: l.plot.minY))
            edges.addLine(to: CGPoint(x: x, y: l.plot.maxY))
        }
        inner.stroke(edges, with: .color(Brand.accent.opacity(0.35)), lineWidth: 1)
    }

    /// A limit: a line across its band at its value, hatched on the side the trace must keep
    /// out of, with a flag that says whether it does.
    private func line(_ context: inout GraphicsContext, _ l: TraceLayout, _ limit: Limit) {
        let y = l.y(limit.value)
        guard y >= l.plot.minY - 0.5, y <= l.plot.maxY + 0.5 else { return }  // off this chart's scale
        let state = m.limitResults[limit.id]?.state
        let color = LimitStyle.color(state)
        let a = max(l.x(limit.start), l.plot.minX)
        let b = max(min(l.x(limit.stop), l.plot.maxX), a + 3)
        let away: CGFloat = limit.side == .below ? -1 : 1  // towards what isn't allowed
        var inner = context
        inner.clip(to: Path(l.plot.insetBy(dx: 0, dy: -1)))
        var hatch = Path()
        for x in stride(from: a, through: b - 2, by: 6) {
            hatch.move(to: CGPoint(x: x, y: y))
            hatch.addLine(to: CGPoint(x: x + 4, y: y + away * 5))
        }
        inner.stroke(hatch, with: .color(color.opacity(0.75)), lineWidth: 1)
        var rule = Path()
        rule.move(to: CGPoint(x: a, y: y))
        rule.addLine(to: CGPoint(x: b, y: y))
        inner.stroke(rule, with: .color(color), lineWidth: 2)
        // The flag sits on the allowed side, clear of the hatching.
        let mark = context.resolve(Text(LimitStyle.mark(state)).font(.caption2.weight(.bold)).foregroundStyle(Color.white))
        let size = mark.measure(in: CGSize(width: 40, height: 20))
        var flag = CGRect(x: a, y: away < 0 ? y + 3 : y - 3 - size.height - 2, width: size.width + 8, height: size.height + 2)
        flag.origin.x = min(flag.origin.x, l.plot.maxX - flag.width)
        flag.origin.y = min(max(flag.origin.y, l.plot.minY), l.plot.maxY - flag.height)
        context.fill(Path(roundedRect: flag, cornerRadius: 3), with: .color(color))
        context.draw(mark, at: CGPoint(x: flag.midX, y: flag.midY), anchor: .center)
    }

    private func markers(_ context: inout GraphicsContext, _ l: TraceLayout, _ sweep: Sweep, _ values: [Double], _ color: Color) {
        for marker in m.markers {
            guard let r = m.reading(for: marker) else { continue }
            let active = marker.id == m.activeMarker
            let x = l.x(r.freq)
            var line = Path()
            line.move(to: CGPoint(x: x, y: l.plot.minY))
            line.addLine(to: CGPoint(x: x, y: l.plot.maxY))
            context.stroke(line, with: .color(active ? Brand.accent.opacity(0.8) : Color.secondary.opacity(0.5)), lineWidth: 1)
            let v = values[r.index]
            if !v.isNaN {
                let y = min(max(l.y(v), l.plot.minY), l.plot.maxY)
                let dot = CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: dot), with: .color(color))
                context.stroke(Path(ellipseIn: dot), with: .color(Brand.card), lineWidth: 1)
            }
            // The marker's number, in a small flag at the top of its line.
            let number = context.resolve(Text("\(marker.number)").font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(active ? Color.white : Color.primary))
            let size = number.measure(in: CGSize(width: 40, height: 20))
            let flag = CGRect(x: x + 3, y: l.plot.minY + 2, width: size.width + 8, height: size.height + 2)
            context.fill(Path(roundedRect: flag, cornerRadius: 3), with: .color(active ? Brand.accent : Color.secondary.opacity(0.35)))
            context.draw(number, at: CGPoint(x: flag.midX, y: flag.midY), anchor: .center)
        }
    }

    /// What VoiceOver reads for the chart: its value at the point the large read-outs are about.
    private func spoken(_ kind: TraceKind) -> String {
        guard let sweep = m.sweep, let focus = m.focus, sweep.freqs.indices.contains(focus.reading.index) else { return "No sweep yet" }
        return "\(kind.text(kind.value(sweep, focus.reading.index))) at \(Fmt.hz(focus.reading.freq, maxDecimals: 3))"
    }
}

/// A chart's right-click menu: its vertical scale, and zooming out.
private struct ChartMenu: View {
    let m: VNAModel
    let prefs: ChartPrefs
    let slot: Int

    var body: some View {
        let kind = prefs.kinds[slot]
        Picker("Scale", selection: Binding(get: { prefs.scales[slot].map { "\($0.lower),\($0.upper)" } ?? "auto" },
                                           set: { tag in
                                               let p = tag.split(separator: ",").compactMap { Double($0) }
                                               prefs.setScale(p.count == 2 ? (p[0], p[1]) : nil, slot: slot)
                                           })) {
            Text("Automatic").tag("auto")
            ForEach(kind.scalePresets, id: \.0) { lo, hi in
                Text("\(kind.text(lo)) to \(kind.text(hi))").tag("\(lo),\(hi)")
            }
        }
        Divider()
        Button("Zoom Out") { m.zoomOut() }
        Button("Back to the Range Before") { m.zoomBack() }
            .disabled(!m.canZoomBack)
    }
}

/// A kept sweep as one chart draws it: the quantity the chart shows, at each of its points.
struct TracedReference {
    let name: String
    let style: Int
    let freqs: [Double]
    let values: [Double]
}

/// The chart's title, which is also the menu that chooses what it shows, and the value at the
/// pointer or at the point the large read-outs are about.
private struct TraceHeader: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var prefs: ChartPrefs
    @ObservedObject var hover: ChartHover
    let slot: Int

    var body: some View {
        let kind = prefs.kinds[slot]
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Menu {
                ForEach(TraceKind.groups, id: \.title) { group in
                    Section(group.title) {
                        Picker(group.title, selection: Binding(get: { kind }, set: { prefs.setKind($0, slot: slot) })) {
                            ForEach(group.kinds) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
            } label: {
                Text(kind.title).font(.caption.weight(.semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose what this chart shows")
            if let sweep = m.sweep, !sweep.allZero, !(kind.needsS21 && !sweep.hasS21),
               let i = hover.index ?? m.focus?.reading.index, sweep.freqs.indices.contains(i) {
                Text(kind.text(kind.value(sweep, i)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)  // the plot below speaks for the whole chart
    }
}

/// The crosshair: a line at the pointer's frequency on every chart with a dot on the trace,
/// and on the chart under the pointer the read-out. Nothing is here while the pointer is elsewhere.
private struct TraceHover: View {
    let m: VNAModel
    @ObservedObject var hover: ChartHover
    let slot: Int
    let kind: TraceKind
    let sweep: Sweep
    let layout: TraceLayout
    let references: [TracedReference]

    var body: some View {
        if let i = hover.index, sweep.freqs.indices.contains(i), let reading = m.reading(at: i) {
            let l = layout
            let v = kind.value(sweep, i)
            let x = l.x(sweep.freqs[i])
            let y = min(max(l.y(v), l.plot.minY), l.plot.maxY)
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.move(to: CGPoint(x: x, y: l.plot.minY))
                    p.addLine(to: CGPoint(x: x, y: l.plot.maxY))
                }
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                if !v.isNaN {
                    Circle().fill(kind.color).frame(width: 7, height: 7).position(x: x, y: y)
                }
                if hover.slot == slot {
                    // Beside the line, on whichever side has room.
                    let left = x + 12 + HoverCard.width <= l.plot.maxX ? x + 12 : max(x - 12 - HoverCard.width, l.plot.minX)
                    // The kept sweeps' values at the same frequency, where they reach it.
                    let others = references.compactMap { r in
                        Analysis.value(freqs: r.freqs, values: r.values, at: sweep.freqs[i]).map { (name: r.name, text: kind.text($0), style: r.style) }
                    }
                    HoverCard(reading: reading, value: (kind.text(v), kind.color), hasS21: sweep.hasS21, others: others)
                        .offset(x: left, y: l.plot.minY + 4)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
