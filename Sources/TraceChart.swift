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
    let slot: Int

    var body: some View {
        let kind = prefs.kinds[slot]
        let sweep = m.sweep.flatMap { $0.allZero ? nil : $0 }
        let values = sweep.map { s in s.freqs.indices.map { kind.value(s, $0) } } ?? []
        let missing = kind.needsS21 && sweep?.hasS21 == false
        let axis = ChartMath.axis(kind, values: missing ? [] : values)
        VStack(alignment: .leading, spacing: 2) {
            TraceHeader(m: m, prefs: prefs, hover: hover, slot: slot)
            GeometryReader { geo in
                let layout = TraceLayout(size: geo.size, start: sweep?.start ?? m.start, stop: sweep?.stop ?? m.stop, axis: axis)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        grid(&context, layout, kind)
                        if let sweep, !missing {
                            trace(&context, layout, sweep, values, kind.color)
                            markers(&context, layout, sweep, values, kind.color)
                        }
                    }
                    if missing {
                        Text("No S21: the calibration in use has no through")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(width: layout.plot.width, height: layout.plot.height)
                            .offset(y: layout.plot.minY)
                    } else if let sweep {
                        TraceHover(m: m, hover: hover, slot: slot, kind: kind, sweep: sweep, layout: layout)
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
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard let sweep, let i = sweep.index(nearest: layout.freq(at: drag.location.x)) else { return }
                    m.placeMarker(at: sweep.freqs[i])
                })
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

    private func trace(_ context: inout GraphicsContext, _ l: TraceLayout, _ sweep: Sweep, _ values: [Double], _ color: Color) {
        var path = Path()
        var pen = false
        for i in values.indices {
            guard !values[i].isNaN else { pen = false; continue }
            let p = CGPoint(x: l.x(sweep.freqs[i]), y: l.y(values[i]))
            if pen { path.addLine(to: p) } else { path.move(to: p) }
            pen = true
        }
        var inner = context
        inner.clip(to: Path(l.plot))
        inner.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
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
                Picker("Show", selection: Binding(get: { kind }, set: { prefs.setKind($0, slot: slot) })) {
                    ForEach(TraceKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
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
                    HoverCard(reading: reading, value: (kind.text(v), kind.color), hasS21: sweep.hasS21)
                        .offset(x: left, y: l.plot.minY + 4)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
