// The Smith chart: S11 as a path through the plane of reflections, with the markers and the
// pointer's point on it.

import SwiftUI

/// Where the unit circle is inside the view.
struct SmithGeometry {
    let centre: CGPoint
    let radius: CGFloat

    init(size: CGSize) {
        centre = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = max(min(size.width, size.height) / 2 - 10, 1)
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

struct SmithChart: View {
    @ObservedObject var m: VNAModel
    let hover: ChartHover

    /// The circles of constant resistance and reactance, as multiples of 50 ohm.
    private static let circles: [Double] = [0.2, 0.5, 1, 2, 5]

    var body: some View {
        let sweep = m.sweep.flatMap { $0.allZero ? nil : $0 }
        VStack(alignment: .leading, spacing: 2) {
            SmithHeader(m: m, hover: hover)
            GeometryReader { geo in
                let g = SmithGeometry(size: geo.size)
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        grid(&context, g)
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
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Smith chart")
        .accessibilityValue(m.focus.map { "\(Fmt.impedance($0.reading.impedance)) ohm at \(Fmt.hz($0.reading.freq, maxDecimals: 3))" } ?? "No sweep yet")
    }

    private func grid(_ context: inout GraphicsContext, _ g: SmithGeometry) {
        let unit = Path(ellipseIn: CGRect(x: g.centre.x - g.radius, y: g.centre.y - g.radius, width: 2 * g.radius, height: 2 * g.radius))
        var inner = context
        inner.clip(to: unit)
        var lines = Path()
        for r in Self.circles {
            // Constant resistance: centre r/(1+r) on the real axis, radius 1/(1+r).
            let c = g.point(Complex(r / (1 + r)))
            let rad = g.radius / CGFloat(1 + r)
            lines.addEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: 2 * rad, height: 2 * rad))
            // Constant reactance ±x: centre (1, ±1/x), radius 1/x; only the part inside the chart shows.
            for sign in [1.0, -1.0] {
                let cx = g.point(Complex(1, sign / r))
                let radx = g.radius / CGFloat(r)
                lines.addEllipse(in: CGRect(x: cx.x - radx, y: cx.y - radx, width: 2 * radx, height: 2 * radx))
            }
        }
        lines.move(to: g.point(Complex(-1)))
        lines.addLine(to: g.point(Complex(1)))
        inner.stroke(lines, with: .color(Brand.grid), lineWidth: 0.5)
        context.stroke(unit, with: .color(Brand.grid), lineWidth: 1)
        // The resistance of each circle where it crosses the real axis, in ohms.
        for r in Self.circles {
            let p = g.point(Complex((r - 1) / (r + 1)))
            context.draw(Text(Fmt.field(r * RF.z0, maxDecimals: 0)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: p.x + 2, y: p.y + 7), anchor: .leading)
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

private struct SmithHeader: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var hover: ChartHover

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Smith chart").font(.caption.weight(.semibold))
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
