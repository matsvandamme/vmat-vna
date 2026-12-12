// The polar chart: S11 or S21 as magnitude and angle on round axes, in the Smith chart's place.
// For S11 it shows the same points as the Smith chart without the impedance grid; for S21 it is the
// natural picture of a transmission: how much comes through, and turned by how much.

import SwiftUI

/// What the round chart beside the stacked charts shows.
enum RoundChart: String, CaseIterable, Identifiable {
    case smith, polarS11, polarS21

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smith: return "Smith chart"
        case .polarS11: return "Polar S11"
        case .polarS21: return "Polar S21"
        }
    }
}

/// The title of the round chart, which is also the menu that chooses it.
struct RoundChartTitle: View {
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        Menu {
            Picker("Show", selection: $prefs.roundChart) {
                ForEach(RoundChart.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(prefs.roundChart.title).font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose the round chart: the Smith chart, or S11 or S21 on polar axes")
    }
}

struct PolarChart: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var prefs: ChartPrefs
    @ObservedObject var hover: ChartHover
    /// The chart's side: square, under its title.
    var side: CGFloat?

    private var transmission: Bool { prefs.roundChart == .polarS21 }

    private func values(_ sweep: Sweep) -> [Complex] { transmission ? sweep.s21 : sweep.s11 }

    /// The outer ring's magnitude: 1 for S11; for S21 the next round value above the largest, so
    /// an amplifier's gain (above 1) fits as well as a filter's loss.
    private func outer(_ sweep: Sweep?) -> Double {
        guard transmission, let sweep else { return 1 }
        let top = sweep.s21.map(\.magnitude).filter(\.isFinite).max() ?? 1
        guard top > 0 else { return 1 }
        let step = ChartMath.niceStep(top, target: 4)
        return max((top / step).rounded(.up) * step, step)
    }

    var body: some View {
        let sweep = m.sweep.flatMap { $0.allZero ? nil : $0 }
        let shown = sweep.flatMap { transmission && !$0.hasS21 ? nil : $0 }
        let rmax = outer(shown)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RoundChartTitle(prefs: prefs)
                if let s = shown, let i = hover.index ?? m.focus?.reading.index, s.freqs.indices.contains(i) {
                    Text(Self.reading(values(s)[i], transmission: transmission))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text(transmission ? "|S21| and its angle; rings to \(Fmt.field(rmax, maxDecimals: 2))" : "|S11| (0 to 1) and its angle")
                .font(.caption2).foregroundStyle(.secondary)
            GeometryReader { geo in
                let g = SmithGeometry(size: geo.size)
                ZStack {
                    Canvas { context, _ in
                        grid(&context, g, rmax)
                        guard let s = shown else { return }
                        for r in m.references where !(transmission && !r.sweep.hasS21) {
                            trace(&context, g, values(r.sweep), rmax, ReferenceStyle.color(r.style), ReferenceStyle.stroke(r.style))
                        }
                        trace(&context, g, values(s), rmax, transmission ? Brand.gain : Brand.accent, StrokeStyle(lineWidth: 2, lineJoin: .round))
                        for marker in m.markers {
                            guard let i = m.reading(for: marker)?.index, s.freqs.indices.contains(i) else { continue }
                            let p = g.point(values(s)[i] * (1 / rmax))
                            let active = marker.id == m.activeMarker
                            let dot = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
                            context.fill(Path(ellipseIn: dot), with: .color(active ? Brand.accent : Color.secondary))
                            context.stroke(Path(ellipseIn: dot), with: .color(Brand.card), lineWidth: 1)
                            context.draw(Text("\(marker.number)").font(.caption2.weight(.bold).monospacedDigit()),
                                         at: CGPoint(x: p.x + 7, y: p.y - 7), anchor: .leading)
                        }
                        if let i = hover.index, s.freqs.indices.contains(i) {
                            let p = g.point(values(s)[i] * (1 / rmax))
                            let dot = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
                            context.fill(Path(ellipseIn: dot), with: .color(Brand.accent))
                            context.stroke(Path(ellipseIn: dot), with: .color(Brand.card), lineWidth: 1.5)
                        }
                    }
                    if sweep != nil, shown == nil {
                        Text("No S21 in this sweep: connect port 2, and calibrate with a through for corrected S21.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(24)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(p): hover.set(shown.flatMap { nearest(g, values($0), rmax, to: p, within: 36) }, slot: ChartHover.smith)
                    case .ended: hover.clear()
                    }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard let s = shown, let i = nearest(g, values(s), rmax, to: drag.location, within: 60) else { return }
                    m.placeMarker(at: s.freqs[i])
                })
            }
            .frame(minWidth: 200, minHeight: 200)
            .frame(width: side, height: side)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(prefs.roundChart.title)
    }

    static func reading(_ v: Complex, transmission: Bool) -> String {
        let angle = String(format: "%.1f°", v.phase * 180 / .pi).replacingOccurrences(of: "-", with: "−")
        let mag = transmission ? "\(Fmt.db(RF.db(v), decimals: 2)) dB" : String(format: "|Γ| %.3f", v.magnitude)
        return "\(mag) ∠ \(angle)"
    }

    private func nearest(_ g: SmithGeometry, _ v: [Complex], _ rmax: Double, to p: CGPoint, within reach: CGFloat) -> Int? {
        var best: Int?
        var bestDistance = reach * reach
        for i in v.indices where v[i].re.isFinite && v[i].im.isFinite {
            let q = g.point(v[i] * (1 / rmax))
            let d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
            if d < bestDistance {
                bestDistance = d
                best = i
            }
        }
        return best
    }

    private func grid(_ context: inout GraphicsContext, _ g: SmithGeometry, _ rmax: Double) {
        let step = ChartMath.niceStep(rmax, target: 5)
        var ring = step
        while ring <= rmax + step * 1e-6 {
            let r = g.radius * CGFloat(ring / rmax)
            let path = Path(ellipseIn: CGRect(x: g.centre.x - r, y: g.centre.y - r, width: 2 * r, height: 2 * r))
            let outer = abs(ring - rmax) < step * 1e-6
            context.stroke(path, with: .color(.primary.opacity(outer ? 0.55 : 0.18)), lineWidth: outer ? 1.2 : 0.7)
            // Along 105°, between the spokes, where no angle label is.
            let a = 0.585 * Double.pi
            context.draw(Text(Fmt.field(ring, maxDecimals: 2)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: g.centre.x + r * CGFloat(cos(a)), y: g.centre.y - r * CGFloat(sin(a))), anchor: .bottomTrailing)
            ring += step
        }
        // Spokes every 30°, labelled just outside the rim.
        for k in 0..<12 {
            let a = Double(k) * .pi / 6
            var spoke = Path()
            spoke.move(to: g.centre)
            spoke.addLine(to: CGPoint(x: g.centre.x + g.radius * CGFloat(cos(a)), y: g.centre.y - g.radius * CGFloat(sin(a))))
            context.stroke(spoke, with: .color(.primary.opacity(k % 3 == 0 ? 0.3 : 0.14)), lineWidth: 0.7)
            let deg = k <= 6 ? k * 30 : k * 30 - 360
            let p = CGPoint(x: g.centre.x + (g.radius + 13) * CGFloat(cos(a)), y: g.centre.y - (g.radius + 13) * CGFloat(sin(a)))
            context.draw(Text("\(deg)°".replacingOccurrences(of: "-", with: "−")).font(.caption2.monospacedDigit()).foregroundStyle(.secondary), at: p)
        }
    }

    private func trace(_ context: inout GraphicsContext, _ g: SmithGeometry, _ v: [Complex], _ rmax: Double, _ color: Color, _ style: StrokeStyle) {
        var path = Path()
        var pen = false
        for s in v {
            guard s.re.isFinite, s.im.isFinite else { pen = false; continue }
            let p = g.point(s * (1 / rmax))
            if pen { path.addLine(to: p) } else { path.move(to: p) }
            pen = true
        }
        var halo = style
        halo.lineWidth = style.lineWidth + 3
        halo.dash = []
        context.stroke(path, with: .color(Brand.card), style: halo)
        context.stroke(path, with: .color(color), style: style)
    }
}
