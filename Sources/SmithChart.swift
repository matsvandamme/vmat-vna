// The Smith chart: S11 as a path through the plane of reflections, with the markers and the
// pointer's point on it.

import SwiftUI

/// Where the unit circle is inside the view.
struct SmithGeometry {
    let centre: CGPoint
    let radius: CGFloat

    init(size: CGSize) {
        centre = CGPoint(x: size.width / 2, y: size.height / 2)
        // Room outside the rim for the reactance labels.
        radius = max(min(size.width, size.height) / 2 - 24, 1)
    }

    func point(_ g: Complex) -> CGPoint {
        CGPoint(x: centre.x + CGFloat(g.re) * radius, y: centre.y - CGFloat(g.im) * radius)
    }

    /// The point of the sweep nearest a place in the view, if one is within reach of the pointer.
    func nearest(_ sweep: Sweep, to p: CGPoint, within reach: CGFloat = 36) -> Int? {
        var best: Int?
        var bestDistance = reach * reach
        for i in sweep.s11.indices {
            let q = point(sweep.s11[i])
            let d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
            if d < bestDistance {
                bestDistance = d
                best = i
            }
        }
        return best
    }
}

/// The layers of the Smith chart's background, each switched on and off from its legend and from
/// View › Smith Chart Layers.
enum SmithLayer: String, CaseIterable, Identifiable {
    case halves, resistance, reactance, conductance, susceptance, swr, returnLoss, q

    var id: String { rawValue }
    static let standard: Set<SmithLayer> = [.halves, .resistance, .reactance, .swr]

    /// Layers kept under names that have since changed: "admittance" was conductance and
    /// susceptance together.
    static func stored(_ name: String) -> [SmithLayer] {
        name == "admittance" ? [.conductance, .susceptance] : SmithLayer(rawValue: name).map { [$0] } ?? []
    }

    var title: String {
        switch self {
        case .halves: return "Inductive / capacitive"
        case .resistance: return "Resistance"
        case .reactance: return "Reactance"
        case .conductance: return "Conductance"
        case .susceptance: return "Susceptance"
        case .swr: return "SWR"
        case .returnLoss: return "Return loss"
        case .q: return "Q"
        }
    }

    var help: String {
        switch self {
        case .halves:
            return "The upper half (warm) is inductive: the device acts like a coil there. The lower half (cool) is capacitive. On the horizontal line it is purely resistive."
        case .resistance:
            return "Red circles of constant resistance, in ohms. Every point on one circle has the same R; the 50 Ω circle runs through the centre."
        case .reactance:
            return "Green arcs of constant reactance, in ohms at the rim: +j above the line (inductive), −j below (capacitive)."
        case .swr:
            return "Dashed circles of constant SWR round the centre: 1.5, 2 and 3. Inside the SWR 2 circle a match counts as acceptable."
        case .conductance:
            return "Violet dashed circles of constant conductance, in millisiemens: the admittance grid's resistance circles. A resistor in shunt (across the line) moves a point along these."
        case .susceptance:
            return "Violet dashed arcs of constant susceptance: the admittance grid's reactance arcs. A coil or capacitor in shunt moves a point along these; a series part moves along the red and green grid."
        case .returnLoss:
            return "Dotted circles of constant return loss round the centre: 6, 10, 15 and 20 dB. 20 dB means 1 % of the power comes back."
        case .q:
            return "Arcs of constant Q (|X| / R): 0.5, 1, 2 and 5. A matching network that stays inside a low-Q arc works over a wide band; a high Q means a narrow one."
        }
    }

    var color: Color {
        switch self {
        case .halves: return Brand.gain
        case .resistance: return Brand.smithRText
        case .reactance: return Brand.smithXText
        case .swr, .returnLoss: return Color.secondary
        case .conductance, .susceptance: return Brand.smithGText
        case .q: return Brand.smithQText
        }
    }
}

struct SmithChart: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var prefs: ChartPrefs
    let hover: ChartHover
    /// The chart's side: square, whatever room the legend above it takes.
    var side: CGFloat?

    /// The labelled circles of constant resistance and reactance, as multiples of 50 ohm, and
    /// the finer ones between them.
    private static let circles: [Double] = [0.2, 0.5, 1, 2, 5]
    private static let minor: [Double] = [0.1, 0.3, 0.7, 1.5, 3, 10]
    /// SWR circles: |Γ| = (SWR − 1) / (SWR + 1).
    private static let swrCircles: [Double] = [1.5, 2, 3]
    /// Return-loss circles: |Γ| = 10^(−RL / 20).
    private static let returnLossCircles: [Double] = [6, 10, 15, 20]
    /// Q arcs: |X| / R = Q, the circle through ±1 with its centre at (0, ±1/Q).
    private static let qArcs: [Double] = [0.5, 1, 2, 5]

    var body: some View {
        let sweep = m.sweep.flatMap { $0.allZero ? nil : $0 }
        VStack(alignment: .leading, spacing: 2) {
            SmithHeader(m: m, prefs: prefs, hover: hover)
            SmithLegend(prefs: prefs)
            GeometryReader { geo in
                let g = SmithGeometry(size: geo.size)
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        grid(&context, g, prefs.smithLayers)
                        for r in m.references {
                            trace(&context, g, r.sweep, size, ReferenceStyle.color(r.style), ReferenceStyle.stroke(r.style))
                        }
                        if let sweep {
                            trace(&context, g, sweep, size, Brand.accent, StrokeStyle(lineWidth: 2, lineJoin: .round))
                            markers(&context, g)
                        }
                    }
                    if let sweep { SmithHover(m: m, hover: hover, sweep: sweep, geometry: g, size: geo.size) }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(p): hover.set(sweep.flatMap { g.nearest($0, to: p) }, slot: ChartHover.smith)
                    case .ended: hover.clear()
                    }
                }
                // Click or drag: the active marker goes to the nearest point of the trace.
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard let sweep, let i = g.nearest(sweep, to: drag.location, within: 60) else { return }
                    m.placeMarker(at: sweep.freqs[i])
                })
            }
            .frame(minWidth: 200, minHeight: 200)
            .frame(width: side, height: side)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Smith chart")
        .accessibilityValue(m.focus.map { "\(Fmt.impedance($0.reading.impedance)) ohm at \(Fmt.hz($0.reading.freq, maxDecimals: 3))" } ?? "No sweep yet")
    }

    /// A circle in the Γ plane: centre and radius in units of the chart's radius.
    private func ring(_ g: SmithGeometry, _ centre: Complex, _ radius: Double) -> Path {
        let c = g.point(centre)
        let r = g.radius * CGFloat(radius)
        return Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    private func grid(_ context: inout GraphicsContext, _ g: SmithGeometry, _ layers: Set<SmithLayer>) {
        let unit = ring(g, Complex(0), 1)
        var inner = context
        inner.clip(to: unit)

        // The halves: inductive above the line, capacitive below.
        if layers.contains(.halves) {
            let top = CGRect(x: g.centre.x - g.radius, y: g.centre.y - g.radius, width: 2 * g.radius, height: g.radius)
            inner.fill(Path(top), with: .color(Brand.inductiveTint))
            inner.fill(Path(top.offsetBy(dx: 0, dy: g.radius)), with: .color(Brand.capacitiveTint))
        }
        // Admittance: constant conductance g (centre −g/(1+g)) and susceptance b (centre (−1, ±1/b)).
        if layers.contains(.conductance) {
            var cond = Path()
            for v in Self.circles { cond.addPath(ring(g, Complex(-v / (1 + v)), 1 / (1 + v))) }
            inner.stroke(cond, with: .color(Brand.smithG), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
        }
        if layers.contains(.susceptance) {
            var sus = Path()
            for v in Self.circles { for sign in [1.0, -1.0] { sus.addPath(ring(g, Complex(-1, sign / v), 1 / v)) } }
            inner.stroke(sus, with: .color(Brand.smithG), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
        }
        // Q: |X| / R = Q is the circle through ±1 centred at (0, ±1/Q), radius √(1 + 1/Q²).
        if layers.contains(.q) {
            var arcs = Path()
            for q in Self.qArcs { for sign in [1.0, -1.0] { arcs.addPath(ring(g, Complex(0, sign / q), (1 + 1 / (q * q)).squareRoot())) } }
            inner.stroke(arcs, with: .color(Brand.smithQ), style: StrokeStyle(lineWidth: 0.9, dash: [7, 3]))
        }
        // Constant resistance: centre r/(1+r) on the line, radius 1/(1+r). Constant reactance ±x:
        // centre (1, ±1/x), radius 1/x; only the part inside the chart shows.
        func impedanceGrid(_ values: [Double], width: CGFloat) {
            if layers.contains(.resistance) {
                var r = Path()
                for v in values { r.addPath(ring(g, Complex(v / (1 + v)), 1 / (1 + v))) }
                inner.stroke(r, with: .color(Brand.smithR), lineWidth: width)
            }
            if layers.contains(.reactance) {
                var x = Path()
                for v in values { for sign in [1.0, -1.0] { x.addPath(ring(g, Complex(1, sign / v), 1 / v)) } }
                inner.stroke(x, with: .color(Brand.smithX), lineWidth: width)
            }
        }
        impedanceGrid(Self.minor, width: 0.4)
        impedanceGrid(Self.circles, width: 0.9)
        if layers.contains(.resistance) {
            var axis = Path()
            axis.move(to: g.point(Complex(-1)))
            axis.addLine(to: g.point(Complex(1)))
            inner.stroke(axis, with: .color(Brand.smithR), lineWidth: 0.9)
        }
        // SWR: circles round the centre.
        if layers.contains(.swr) {
            for s in Self.swrCircles {
                let m = (s - 1) / (s + 1)
                context.stroke(ring(g, Complex(0), m), with: .color(.secondary.opacity(0.7)), style: StrokeStyle(lineWidth: 0.9, dash: [5, 4]))
                let p = g.point(Complex.polar(m, 0.62 * .pi))
                context.draw(Text("SWR \(Fmt.field(s, maxDecimals: 1))").font(.caption2.weight(.medium)).foregroundStyle(.secondary),
                             at: CGPoint(x: p.x - 2, y: p.y - 6), anchor: .bottomTrailing)
            }
        }
        // Return loss: circles round the centre, labelled on the right, where the SWR labels aren't.
        if layers.contains(.returnLoss) {
            for rl in Self.returnLossCircles {
                let m = pow(10, -rl / 20)
                context.stroke(ring(g, Complex(0), m), with: .color(.secondary.opacity(0.6)), style: StrokeStyle(lineWidth: 0.8, dash: [1.5, 3]))
                // Lower right, where no other layer labels anything.
                let p = g.point(Complex.polar(m, -0.22 * .pi))
                context.draw(Text("\(Fmt.field(rl, maxDecimals: 0)) dB").font(.caption2.weight(.medium)).foregroundStyle(.secondary),
                             at: CGPoint(x: p.x + 3, y: p.y + 2), anchor: .topLeading)
            }
        }
        context.stroke(unit, with: .color(.primary.opacity(0.55)), lineWidth: 1.2)

        // Labels: resistance where each circle crosses the line, reactance where each arc meets the rim.
        if layers.contains(.resistance) {
            for r in Self.circles {
                let p = g.point(Complex((r - 1) / (r + 1)))
                context.draw(Text(Fmt.field(r * RF.z0, maxDecimals: 0)).font(.caption2.monospacedDigit()).foregroundStyle(Brand.smithRText),
                             at: CGPoint(x: p.x + 2, y: p.y + 7), anchor: .leading)
            }
        }
        if layers.contains(.reactance) {
            for x in Self.circles {
                for sign in [1.0, -1.0] {
                    let z = Complex(0, sign * x)
                    let gamma = (z - Complex(1)) / (z + Complex(1))
                    // Just outside the rim: a fixed 12 points, so the labels at the top and bottom stay in view.
                    let a = atan2(gamma.im, gamma.re)
                    let p = CGPoint(x: g.centre.x + (g.radius + 12) * CGFloat(cos(a)), y: g.centre.y - (g.radius + 12) * CGFloat(sin(a)))
                    context.draw(Text("\(sign > 0 ? "+" : "−")j\(Fmt.field(x * RF.z0, maxDecimals: 0))")
                        .font(.caption2.monospacedDigit()).foregroundStyle(Brand.smithXText), at: p)
                }
            }
        }
        if layers.contains(.conductance) {
            for v in Self.circles {
                let p = g.point(Complex(-(v - 1) / (v + 1)))
                context.draw(Text("\(Fmt.field(v / RF.z0 * 1000, maxDecimals: 0)) mS").font(.caption2.monospacedDigit()).foregroundStyle(Brand.smithGText),
                             at: CGPoint(x: p.x - 2, y: p.y - 7), anchor: .trailing)
            }
        }
        if layers.contains(.q) {
            // Where each arc is highest inside the chart: on the unit circle's top, at x = 0's left.
            for q in Self.qArcs {
                let c = Complex(0, 1 / q), r = (1 + 1 / (q * q)).squareRoot()
                // The arc's top point inside the chart: straight up from its centre, if that is inside; else near the rim.
                let top = Complex(0, c.im - r)  // the lower crossing of x = 0 (inside the unit circle)
                let p = g.point(Complex(top.re + 0.04, -top.im))
                context.draw(Text("Q \(Fmt.field(q, maxDecimals: 1))").font(.caption2.weight(.medium)).foregroundStyle(Brand.smithQText),
                             at: CGPoint(x: p.x, y: p.y + 2), anchor: .topLeading)
            }
        }
        // The landmarks: short at the left, open at the right.
        context.draw(Text("short").font(.caption2.weight(.semibold)).foregroundStyle(.secondary),
                     at: CGPoint(x: g.centre.x - g.radius + 4, y: g.centre.y - 8), anchor: .leading)
        context.draw(Text("open").font(.caption2.weight(.semibold)).foregroundStyle(.secondary),
                     at: CGPoint(x: g.centre.x + g.radius - 4, y: g.centre.y - 8), anchor: .trailing)
        if layers.contains(.halves) {
            context.draw(Text("inductive").font(.caption2.weight(.semibold)).foregroundStyle(Brand.gain.opacity(0.9)),
                         at: CGPoint(x: g.centre.x - g.radius * 0.72, y: g.centre.y - g.radius * 0.80), anchor: .center)
            context.draw(Text("capacitive").font(.caption2.weight(.semibold)).foregroundStyle(Brand.accent.opacity(0.8)),
                         at: CGPoint(x: g.centre.x - g.radius * 0.72, y: g.centre.y + g.radius * 0.80), anchor: .center)
        }
    }

    private func trace(_ context: inout GraphicsContext, _ g: SmithGeometry, _ sweep: Sweep, _ size: CGSize,
                       _ color: Color, _ style: StrokeStyle) {
        var path = Path()
        var pen = false
        var lo = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity), hi = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
        var sum = CGPoint.zero
        var count = 0
        for s in sweep.s11 {
            guard s.re.isFinite, s.im.isFinite else { pen = false; continue }
            let p = g.point(s)
            if pen { path.addLine(to: p) } else { path.move(to: p) }
            pen = true
            lo = CGPoint(x: min(lo.x, p.x), y: min(lo.y, p.y))
            hi = CGPoint(x: max(hi.x, p.x), y: max(hi.y, p.y))
            sum = CGPoint(x: sum.x + p.x, y: sum.y + p.y)
            count += 1
        }
        guard count > 0 else { return }
        var inner = context
        inner.clip(to: Path(CGRect(origin: .zero, size: size)))
        // A trace that stays on one spot (a good open, short or load through a calibration) is a
        // line of no length, which draws nothing: it is shown as a dot instead.
        if hi.x - lo.x < 6 && hi.y - lo.y < 6 {
            let c = CGPoint(x: sum.x / CGFloat(count), y: sum.y / CGFloat(count))
            let dot = Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
            inner.fill(dot, with: .color(color))
            inner.stroke(dot, with: .color(Brand.card), lineWidth: 1.5)
            return
        }
        // A halo in the chart's own colour underneath, so a trace along the outer circle or a grid
        // line (an open or a short, a cable's spiral) stands out from it.
        var halo = style
        halo.lineWidth = style.lineWidth + 3
        halo.lineCap = .round
        halo.lineJoin = .round
        halo.dash = []
        inner.stroke(path, with: .color(Brand.card), style: halo)
        var line = style
        line.lineCap = .round
        inner.stroke(path, with: .color(color), style: line)
    }

    private func markers(_ context: inout GraphicsContext, _ g: SmithGeometry) {
        for marker in m.markers {
            guard let r = m.reading(for: marker) else { continue }
            let active = marker.id == m.activeMarker
            let p = g.point(r.s11)
            let dot = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot), with: .color(active ? Brand.accent : Color.secondary))
            context.stroke(Path(ellipseIn: dot), with: .color(Brand.card), lineWidth: 1)
            context.draw(Text("\(marker.number)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.primary),
                         at: CGPoint(x: p.x + 7, y: p.y - 7), anchor: .leading)
        }
    }
}

/// The Smith chart's legend: one switch per layer, in the layer's colour, each with an
/// explanation on hover.
private struct SmithLegend: View {
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        WrappingRow(spacing: 6, lineSpacing: 4) {
            ForEach(SmithLayer.allCases) { layer in
                let on = prefs.smithLayers.contains(layer)
                Button {
                    if on { prefs.smithLayers.remove(layer) } else { prefs.smithLayers.insert(layer) }
                } label: {
                    HStack(spacing: 4) {
                        swatch(layer).opacity(on ? 1 : 0.35)
                        Text(layer.title).font(.caption2).foregroundStyle(on ? .primary : .secondary)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().strokeBorder(on ? Color.secondary.opacity(0.35) : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(layer.help + (on ? " Click to hide." : " Click to show."))
                .accessibilityLabel("\(layer.title) \(on ? "shown" : "hidden")")
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func swatch(_ layer: SmithLayer) -> some View {
        switch layer {
        case .halves:
            VStack(spacing: 0) {
                Rectangle().fill(Brand.gain.opacity(0.55))
                Rectangle().fill(Brand.accent.opacity(0.45))
            }
            .frame(width: 10, height: 10).clipShape(Circle())
        case .swr, .returnLoss, .conductance, .susceptance, .q:
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in Rectangle().fill(layer.color).frame(width: 3, height: 2) }
            }
        default:
            Circle().strokeBorder(layer.color, lineWidth: 1.5).frame(width: 10, height: 10)
        }
    }
}

private struct SmithHeader: View {
    @ObservedObject var m: VNAModel
    let prefs: ChartPrefs
    @ObservedObject var hover: ChartHover

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            RoundChartTitle(prefs: prefs)
            if let r = hover.index.flatMap(m.reading(at:)) ?? m.focus?.reading {
                Text(Fmt.impedance(r.impedance) + " Ω")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The pointer's point on the trace, and the read-out when the pointer is over this chart.
private struct SmithHover: View {
    let m: VNAModel
    @ObservedObject var hover: ChartHover
    let sweep: Sweep
    let geometry: SmithGeometry
    let size: CGSize

    var body: some View {
        if let i = hover.index, sweep.freqs.indices.contains(i), let reading = m.reading(at: i) {
            let p = geometry.point(sweep.s11[i])
            ZStack(alignment: .topLeading) {
                Circle().stroke(Brand.card, lineWidth: 1.5).background(Circle().fill(Brand.accent))
                    .frame(width: 9, height: 9).position(p)
                if hover.slot == ChartHover.smith {
                    // Beside the point, on whichever side has room, and never over the edge.
                    let left = p.x + 12 + HoverCard.width <= size.width ? p.x + 12 : max(p.x - 12 - HoverCard.width, 0)
                    HoverCard(reading: reading, value: nil, hasS21: sweep.hasS21)
                        .offset(x: left, y: min(max(p.y - 30, 0), max(size.height - 84, 0)))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Its children in rows, as many to a row as fit, the next row below.
struct WrappingRow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : spacing + size.width
            if !rows[rows.count - 1].items.isEmpty && rows[rows.count - 1].width + extra > width { rows.append(Row()) }
            let k = rows.count - 1
            rows[k].width += rows[k].items.isEmpty ? size.width : spacing + size.width
            rows[k].height = max(rows[k].height, size.height)
            rows[k].items.append(i)
        }
        return rows
    }
}
