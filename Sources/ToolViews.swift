// The tools in the panel on the right: Markers and Calibration.

import SwiftUI

// MARK: - Markers

struct MarkersTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Markers").font(.headline)
                    Spacer()
                    Button("Lowest SWR") { m.markBestMatch() }
                        .disabled(m.sweep == nil)
                        .help("Put the active marker on the lowest SWR in the sweep")
                    Button("Add") { m.addMarker() }
                        .disabled(m.sweep == nil || m.markers.count >= VNAModel.maxMarkers)
                        .help("Add a marker at the point the large read-outs show")
                }
                .glassButton(look.glass)
                .controlSize(.small)

                if m.markers.isEmpty {
                    Text("Click a chart to place a marker. The large read-outs then follow it; without a marker they show the lowest SWR in the sweep.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(m.markers) { marker in
                        MarkerRow(m: m, marker: marker)
                    }
                    Button("Remove All Markers", role: .destructive) { m.removeAllMarkers() }
                        .controlSize(.small)
                }
            }
            .padding(12)
        }
    }
}

/// One marker: its frequency, which can be typed, and what the sweep says there.
private struct MarkerRow: View {
    @ObservedObject var m: VNAModel
    let marker: Marker

    var body: some View {
        let active = marker.id == m.activeMarker
        let reading = m.reading(for: marker)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                MarkerFlag(number: marker.number, active: active)
                FrequencyField(label: "Marker \(marker.number) frequency", value: marker.freq) { m.moveMarker(marker.id, to: $0) }
                Spacer(minLength: 0)
                Button { m.removeMarker(marker.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Remove marker \(marker.number)")
                    .accessibilityLabel("Remove marker \(marker.number)")
            }
            if let r = reading {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                    GridRow {
                        value("SWR", Fmt.swr(r.swr))
                        value("Return loss", Fmt.db(r.returnLoss) + " dB")
                    }
                    GridRow {
                        value("Impedance", Fmt.impedance(r.impedance) + " Ω")
                        value("Series", RF.seriesElement(reactance: r.impedance.im, at: r.freq).map { Fmt.element($0.kind, $0.value) } ?? "–")
                    }
                    if m.sweep?.hasS21 == true {
                        GridRow {
                            value("S21", Fmt.db(RF.db(r.s21), decimals: 2) + " dB")
                            value("At", Fmt.hz(r.freq, maxDecimals: 3))
                        }
                    }
                }
            } else {
                Text(m.sweep == nil ? "No sweep yet" : "Outside the sweep")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(active ? Brand.accent.opacity(0.10) : Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? Brand.accent.opacity(0.5) : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { m.activeMarker = marker.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Marker \(marker.number)\(active ? ", active" : "")")
    }

    private func value(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(text).font(.callout.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Calibration

struct CalibrationTool: View {
    @ObservedObject var m: VNAModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Calibration in use").font(.headline)
                CalibrationPicker(m: m)
                Text(inUse)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                HStack {
                    Text("Kept on this Mac").font(.headline)
                    Spacer()
                    Button("Refresh") { m.refreshCalSets() }
                        .glassButton(look.glass)
                        .controlSize(.small)
                        .help("Look again for calibration sets in the calibrations folder")
                }
                if m.calSets.isEmpty {
                    Text("None yet.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(m.calSets) { set in
                        CalSetRow(m: m, set: set)
                    }
                }
                Text("For now, sets are made with the command-line tool that comes with the app:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("python3 vna.py cal measure NAME")
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Button("Show the Calibrations Folder") {
                    try? FileManager.default.createDirectory(at: CalibrationStore.directory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(CalibrationStore.directory)
                }
                .controlSize(.small)
            }
            .padding(12)
        }
    }

    private var inUse: String {
        switch m.calSource {
        case .device:
            if m.demo { return "The simulated analyser is calibrated already." }
            let done = m.deviceCal.isEmpty ? "nothing measured" : m.deviceCal.joined(separator: ", ")
            return "Applied inside the analyser (\(done)). It only holds for the range it was made for: outside it, the analyser answers zeros."
        case let .set(name):
            guard let set = m.calSets.first(where: { $0.name == name }) else { return "This set is no longer in the folder." }
            return "Applied on this Mac to raw readings. Covers \(set.summary)\(set.hasThrough ? "" : "; no through, so S11 only")."
        }
    }
}

private struct CalSetRow: View {
    @ObservedObject var m: VNAModel
    let set: CalInfo

    var body: some View {
        let active = m.calSource == .set(set.name)
        let covers = set.start <= m.start && m.stop <= set.stop
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(active ? Brand.accent : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(set.name).font(.callout.weight(.medium))
                Text(set.summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text((set.hasThrough ? "Open, short, load, through" : "Open, short, load") + " · " + set.created.replacingOccurrences(of: "T", with: " "))
                    .font(.caption).foregroundStyle(.secondary)
                if !covers {
                    Text("Doesn't cover the range being swept")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(active ? Brand.accent.opacity(0.10) : Color.primary.opacity(0.04)))
        .contentShape(Rectangle())
        .onTapGesture { if !m.demo { m.setCalSource(.set(set.name)) } }
        .help(m.demo ? "Calibration sets are for a real analyser" : "Use this calibration")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
