// What the charts share: where the pointer is, which quantity each chart shows, the colours,
// and the read-out that follows the pointer.

import SwiftUI

extension TraceKind {
    var color: Color {
        switch self {
        case .s11dB, .phase: return Brand.accent
        case .swr, .resistance: return Brand.swr
        case .s21dB, .reactance: return Brand.gain
        }
    }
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

    init() {
        let saved = (Prefs.store.stringArray(forKey: "chartKinds") ?? []).compactMap(TraceKind.init(rawValue:))
        kinds = saved.count == 3 ? saved : Self.defaults
        showSmith = Prefs.store.object(forKey: "showSmith") as? Bool ?? true
    }

    func setKind(_ kind: TraceKind, slot: Int) {
        guard kinds.indices.contains(slot), kinds[slot] != kind else { return }
        kinds[slot] = kind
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
