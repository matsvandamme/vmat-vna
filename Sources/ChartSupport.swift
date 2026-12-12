// What the charts share: where the pointer is, which quantity each chart shows, the colours,
// and the read-out that follows the pointer.

import SwiftUI

extension TraceKind {
    var color: Color {
        switch self {
        case .s11dB, .phase, .impedance, .conductance, .mismatchLoss: return Brand.accent
        case .swr, .resistance, .impedancePhase, .q, .powerDelivered: return Brand.swr
        case .s21dB, .reactance, .s21Phase, .groupDelay, .inductance, .capacitance, .susceptance: return Brand.gain
        }
    }
}

/// How the kept sweeps are drawn behind the live one: each in its own colour and its own line
/// pattern, so they can be told apart without the colour. None is green or red, which say
/// pass and fail.
enum ReferenceStyle {
    static let colors = [
        Color.dynamic(light: 0x8E44C9, dark: 0xC08CFF),  // purple
        Color.dynamic(light: 0x0B8493, dark: 0x45C8D6),  // teal
        Color.dynamic(light: 0xC2338B, dark: 0xFF7AC0),  // magenta
        Color.dynamic(light: 0x6B7F12, dark: 0xB5CC4A),  // olive
    ]
    private static let dashes: [[CGFloat]] = [[6, 3], [2, 3], [8, 3, 2, 3], [1, 2.5]]

    static func color(_ style: Int) -> Color { colors[abs(style) % colors.count] }

    static func stroke(_ style: Int, width: CGFloat = 1.2) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineJoin: .round, dash: dashes[abs(style) % dashes.count])
    }
}

/// A short piece of a kept sweep's line, for the lists and the legend.
struct ReferenceSwatch: View {
    let style: Int

    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: 0, y: 5))
            p.addLine(to: CGPoint(x: 24, y: 5))
        }
        .stroke(ReferenceStyle.color(style), style: ReferenceStyle.stroke(style, width: 2))
        .frame(width: 24, height: 10)
        .accessibilityHidden(true)
    }
}

/// How limits and their verdicts look: a colour, and a symbol that says the same.
enum LimitStyle {
    static let pass = Color.dynamic(light: 0x1B8A4B, dark: 0x4CCB7F)
    static let fail = Color.dynamic(light: 0xC62828, dark: 0xFF6B60)

    static func color(_ state: LimitResult.State?) -> Color {
        switch state {
        case .pass: return pass
        case .fail: return fail
        default: return .secondary
        }
    }

    /// For drawing on a chart.
    static func mark(_ state: LimitResult.State?) -> String {
        switch state {
        case .pass: return "✓"
        case .fail: return "✕"
        default: return "?"
        }
    }

    static func symbol(_ state: LimitResult.State?) -> String {
        switch state {
        case .pass: return "checkmark.circle.fill"
        case .fail: return "xmark.circle.fill"
        default: return "questionmark.circle"
        }
    }
}

/// PASS or FAIL for all the limits together. Nothing when no limit is switched on.
struct VerdictBadge: View {
    let verdict: Verdict

    var body: some View {
        if verdict != .none {
            let (title, symbol, color): (String, String, Color) = {
                switch verdict {
                case .pass: return ("PASS", "checkmark.circle.fill", LimitStyle.pass)
                case .fail: return ("FAIL", "xmark.circle.fill", LimitStyle.fail)
                default: return ("NOT JUDGED", "questionmark.circle", .secondary)
                }
            }()
            Label(title, systemImage: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(color)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(color.opacity(0.15)))
                .accessibilityLabel("Limits: \(title.lowercased())")
        }
    }
}

/// Under the charts while kept sweeps are shown: which line is which.
struct ReferenceLegend: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        if !m.references.isEmpty {
            HStack(spacing: 14) {
                Text("Compared with").font(.caption).foregroundStyle(.secondary)
                ForEach(m.references) { reference in
                    HStack(spacing: 5) {
                        ReferenceSwatch(style: reference.style)
                        Text(reference.name).font(.caption).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }
}

/// A frequency range being picked with ⌥-drag on a chart, to sweep it.
final class ZoomSelection: ObservableObject {
    @Published var slot: Int?
    @Published var from: CGFloat = 0
    @Published var to: CGFloat = 0
}

/// The point of the sweep under the pointer, on whichever chart it is over. Every chart shows
/// it, so a dip on one can be found on the others and on the Smith chart.
final class ChartHover: ObservableObject {
    /// The Smith chart's place among the charts.
    static let smith = -1

    @Published private(set) var index: Int?
    /// The chart the pointer is over: 0 to 2 for the stacked charts.
    @Published private(set) var slot: Int?

    func set(_ index: Int?, slot: Int) {
        if self.index != index { self.index = index }
        let s = index == nil ? nil : slot
        if self.slot != s { self.slot = s }
    }

    func clear() { set(nil, slot: 0) }
}

/// Which quantity each of the three stacked charts shows, and whether the Smith chart is there.
final class ChartPrefs: ObservableObject {
    static let defaults: [TraceKind] = [.s11dB, .swr, .s21dB]

    @Published private(set) var kinds: [TraceKind]
    @Published var showSmith: Bool { didSet { Prefs.store.set(showSmith, forKey: "showSmith") } }
    /// What the round chart shows: the Smith chart, or S11 or S21 on polar axes.
    @Published var roundChart: RoundChart { didSet { Prefs.store.set(roundChart.rawValue, forKey: "roundChart") } }
    /// The Smith chart's layers that show (its legend switches them).
    @Published var smithLayers: Set<SmithLayer> {
        didSet { Prefs.store.set(smithLayers.map(\.rawValue).sorted(), forKey: "smithLayers") }
    }
    /// A fixed vertical scale per chart, or nil for automatic. Goes back to automatic when
    /// the chart is given another quantity.
    @Published private(set) var scales: [ChartAxis?] = [nil, nil, nil]

    init() {
        let saved = (Prefs.store.stringArray(forKey: "chartKinds") ?? []).compactMap(TraceKind.init(rawValue:))
        kinds = saved.count == 3 ? saved : Self.defaults
        showSmith = Prefs.store.object(forKey: "showSmith") as? Bool ?? true
        roundChart = Prefs.store.string(forKey: "roundChart").flatMap(RoundChart.init(rawValue:)) ?? .smith
        smithLayers = (Prefs.store.stringArray(forKey: "smithLayers")).map { Set($0.flatMap(SmithLayer.stored)) }
            ?? SmithLayer.standard
        let stored = Prefs.store.stringArray(forKey: "chartScales") ?? []
        scales = (0..<3).map { i in
            guard i < stored.count else { return nil }
            let parts = stored[i].split(separator: ",").compactMap { Double($0) }
            return parts.count == 2 && parts[1] > parts[0] ? ChartMath.fixedAxis(parts[0], parts[1]) : nil
        }
    }

    func setScale(_ range: (Double, Double)?, slot: Int) {
        guard scales.indices.contains(slot) else { return }
        scales[slot] = range.map { ChartMath.fixedAxis($0.0, $0.1) }
        Prefs.store.set(scales.map { $0.map { "\($0.lower),\($0.upper)" } ?? "auto" }, forKey: "chartScales")
    }

    /// The charts a filter is read from.
    func showFilterCharts() {
        for (slot, kind) in [TraceKind.s21dB, .groupDelay, .s11dB].enumerated() { setKind(kind, slot: slot) }
    }

    func setKind(_ kind: TraceKind, slot: Int) {
        guard kinds.indices.contains(slot), kinds[slot] != kind else { return }
        kinds[slot] = kind
        setScale(nil, slot: slot)
        Prefs.store.set(kinds.map(\.rawValue), forKey: "chartKinds")
    }
}

/// The read-out beside the pointer: the frequency, this chart's value, and the rest of what
/// that point says.
struct HoverCard: View {
    let reading: PointReading
    /// The value this chart plots, in its colour; nil on the Smith chart.
    var value: (text: String, color: Color)?
    let hasS21: Bool
    /// The same quantity in the kept sweeps shown, at this frequency.
    var others: [(name: String, text: String, style: Int)] = []
    @ObservedObject private var look = Look.shared

    static let width: CGFloat = 214

    var body: some View {
        let z = reading.impedance
        VStack(alignment: .leading, spacing: 2) {
            Text(Fmt.hz(reading.freq, maxDecimals: 6))
                .font(.caption2).foregroundStyle(.secondary)
            if let value {
                Text(value.text)
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(value.color)
            } else {
                Text(Fmt.impedance(z) + " Ω")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Brand.accent)
            }
            Text("SWR \(Fmt.swr(reading.swr))   RL \(Fmt.db(reading.returnLoss)) dB")
                .font(.caption.monospacedDigit())
            Text(detail(z))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            ForEach(others, id: \.name) { other in
                HStack(spacing: 5) {
                    ReferenceSwatch(style: other.style)
                    Text(other.text).font(.caption.monospacedDigit())
                    Text(other.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(look.glass ? 10 : 8)
        .frame(width: Self.width, alignment: .leading)
        .glass(look.glass, in: RoundedRectangle(cornerRadius: 12)) {
            $0.background(RoundedRectangle(cornerRadius: 6).fill(Brand.card))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        }
    }

    /// The impedance and its series element, or the gain where the impedance is already shown.
    private func detail(_ z: Complex) -> String {
        var parts: [String] = []
        if value != nil { parts.append(Fmt.impedance(z) + " Ω") }
        if let e = RF.seriesElement(reactance: z.im, at: reading.freq) { parts.append(Fmt.element(e.kind, e.value)) }
        if hasS21, value == nil { parts.append("S21 \(Fmt.db(RF.db(reading.s21))) dB") }
        return parts.joined(separator: "   ")
    }
}

/// A marker's number, in a small flag.
struct MarkerFlag: View {
    let number: Int
    let active: Bool

    var body: some View {
        Text("\(number)")
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(active ? Brand.accent : Color.secondary.opacity(0.35)))
    }
}
