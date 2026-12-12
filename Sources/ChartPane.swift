// The chart pane, always in view: the Smith chart beside the three stacked charts, and the
// status line under them.

import SwiftUI

struct ChartPane: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var prefs: ChartPrefs
    @ObservedObject var ui: UIState
    let hover: ChartHover

    var body: some View {
        // The band tuned for shows while tuning, and while the Tune tool is open to set it.
        let showBand = m.tuning || (ui.tool == .tune && ui.showInspector)
        VStack(spacing: 0) {
            GeometryReader { geo in
                HStack(alignment: .top, spacing: 16) {
                    if prefs.showSmith {
                        // Square, at the top, and never more than half the pane: the stacked
                        // charts need the width. (42 points more for its title and legend.)
                        let side = max(min(geo.size.width * 0.44, geo.size.height - 42), 200)
                        VStack(alignment: .leading, spacing: 14) {
                            Group {
                                if prefs.roundChart == .smith {
                                    SmithChart(m: m, prefs: prefs, hover: hover, side: side)
                                } else {
                                    PolarChart(m: m, prefs: prefs, hover: hover, side: side)
                                }
                            }
                            .frame(width: side)
                            SweepSummary(m: m)
                                .frame(width: side, alignment: .leading)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<3, id: \.self) { slot in
                            TraceChart(m: m, prefs: prefs, hover: hover, slot: slot, showBand: showBand)
                        }
                    }
                }
            }
            .overlay { EmptyCharts(m: m) }
            .padding(12)
            ReferenceLegend(m: m)
            StatusLine(m: m)
        }
    }
}

/// Under the Smith chart: what the sweep says as a whole. Where the match is best and how
/// wide it is; for a transmission, the peak and its width.
struct SweepSummary: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        if let sweep = m.sweep, !sweep.allZero, let best = sweep.bestMatch {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Lowest SWR", ("\(Fmt.swr(RF.swr(sweep.s11[best]))) at \(Fmt.hz(sweep.freqs[best], maxDecimals: 3))", nil))
                row("SWR below 2", Fmt.stretch(Analysis.matchBand(sweep, below: 2)))
                row("SWR below 1.5", Fmt.stretch(Analysis.matchBand(sweep, below: 1.5)))
                // A transmission worth describing: something comes through.
                if let peak = Analysis.peakGain(sweep), RF.db(sweep.s21[peak]) > -40 {
                    row("Highest S21", ("\(Fmt.db(RF.db(sweep.s21[peak]), decimals: 2)) dB at \(Fmt.hz(sweep.freqs[peak], maxDecimals: 3))", nil))
                    row("Within 3 dB of it", Fmt.stretch(Analysis.passband(sweep)))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sweep summary")
        }
    }

    private func row(_ label: String, _ value: (text: String, note: String?)) -> some View {
        GridRow {
            Text(label).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(value.text).font(.callout.monospacedDigit()).textSelection(.enabled)
                if let note = value.note {
                    Text(note).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// What the charts say before there is a sweep, or when a sweep came back empty.
private struct EmptyCharts: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        if m.sweep == nil {
            ContentUnavailableView {
                Label(m.sweeping ? "Sweeping…" : "No Sweep Yet", systemImage: "chart.xyaxis.line")
            } description: {
                Text(m.connected ? "The first sweep appears here when it's done."
                                 : "Sweeps appear here once the analyser is connected.")
            } actions: {
                if !m.connected, !m.connecting, !m.demo, !m.analyserFound {
                    Button("Try Demo Mode") { m.setDemo(true) }
                }
            }
        } else if m.sweep?.allZero == true {
            ContentUnavailableView {
                Label("Outside the Analyser's Calibration", systemImage: "exclamationmark.triangle")
            } description: {
                Text("The analyser answers zero for every point of this range. Choose a calibration kept on this Mac, or calibrate the analyser for this range.")
            } actions: {
                if !m.calSets.isEmpty {
                    Button("Show Calibrations") { Shared.ui.show(.calibration) }
                }
            }
        }
    }
}

// MARK: - Status line

extension View {
    /// The band a status line sits on: tinted with its colour, or in the glass look a floating
    /// capsule of glass with the chart margins around it.
    @ViewBuilder
    func statusBar(_ color: Color, glass: Bool) -> some View {
        if glass {
            padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glass(true, in: Capsule(), tint: color == .secondary ? nil : color.opacity(0.2)) { $0 }
                .padding([.horizontal, .bottom], 12)
        } else {
            padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(color.opacity(0.10))
        }
    }
}

/// Under the charts: a warning, or word that something was done. Warnings stay until
/// dismissed; "done" messages go away by themselves. A symbol tells them apart as well as the colour.
struct StatusLine: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        if let notice = m.notice {
            switch notice.kind {
            case .done: line("checkmark.circle.fill", .green, notice.text, dismiss: nil) {}
            case .warning: line("exclamationmark.circle.fill", .orange, notice.text, dismiss: "Dismiss") { m.notice = nil }
            }
        } else if !m.connected, !m.demo, let error = m.error {
            line("bolt.horizontal.circle", .secondary, error, dismiss: nil) {}
        }
    }

    private func line(_ symbol: String, _ color: Color, _ text: String, dismiss: String?, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(.callout).lineLimit(3).textSelection(.enabled)
            Spacer(minLength: 8)
            if let dismiss {
                Button(dismiss, action: action).controlSize(.small)
            }
        }
        .statusBar(color, glass: look.glass)
        .accessibilityElement(children: .combine)
    }
}
