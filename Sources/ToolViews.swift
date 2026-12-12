// The tools in the panel on the right: Markers and Calibration. (Tune, Compare and Limits are
// in AntennaTools.swift.)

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
                    Button("SWR 2 Edges") { m.markBandEdges(below: 2) }
                        .disabled(m.sweep == nil)
                        .help("Put markers where the SWR crosses 2 on each side of the best match: the bandwidth, marked (⌘B)")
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
    @ObservedObject var ui: UIState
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
                    Button("New…") {
                        Shared.wizard.onDevice = false
                        Shared.wizard.open()
                    }
                    .glassButton(look.glass)
                    .controlSize(.small)
                    .disabled(!m.connected)
                    .help("Make a calibration: measure an open, a short and a load on port 1 (⇧⌘K)")
                }
                if m.calSets.isEmpty {
                    Text("None yet. A calibration made here corrects on this Mac, over any range and number of points, and leaves the analyser's own calibration alone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(m.calSets) { set in
                        CalSetRow(m: m, ui: ui, set: set)
                    }
                }
                HStack(spacing: 8) {
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: CalibrationStore.directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(CalibrationStore.directory)
                    }
                    Button("Refresh") { m.refreshCalSets() }
                        .help("Look again for calibration sets in the folder, for example ones made with vna.py")
                }
                .controlSize(.small)

                Divider()

                PortExtensionSection(m: m, cable: Shared.cableSetup)

                Divider()

                HStack {
                    Text("In the analyser").font(.headline)
                    Spacer()
                    Button("New…") {
                        Shared.wizard.onDevice = true
                        Shared.wizard.open()
                    }
                    .glassButton(look.glass)
                    .controlSize(.small)
                    .disabled(!m.connected || m.identity?.kind.hasOwnCalibration == false)
                    .help("Make the analyser's own calibration: it then corrects inside the analyser, on its screen too, over one range of up to 301 points")
                }
                Text(deviceCalText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if m.identity?.kind.hasSlots != false {
                HStack(spacing: 8) {
                    Menu("Recall Slot") {
                        ForEach(Array(DeviceCal.slots), id: \.self) { slot in
                            Button("Slot \(slot)") { m.recallSlot(slot) }
                        }
                    }
                    .fixedSize()
                    .help("Load one of the analyser's save slots: its calibration and the range it holds for. The app then uses it.")
                    Menu("Save to Slot") {
                        ForEach(Array(DeviceCal.slots), id: \.self) { slot in
                            Button("Slot \(slot)…") { ui.slotToSave = slot }
                        }
                    }
                    .fixedSize()
                    .help("Keep the analyser's own calibration in one of its save slots")
                }
                .controlSize(.small)
                .disabled(!m.connected || m.calibrating || m.tuning)
                }
            }
            .padding(12)
        }
        .confirmationDialog("Save the analyser's calibration in slot \(ui.slotToSave ?? 0)?",
                            isPresented: Binding(get: { ui.slotToSave != nil }, set: { if !$0 { ui.slotToSave = nil } })) {
            Button("Save in Slot \(ui.slotToSave ?? 0)", role: .destructive) {
                if let slot = ui.slotToSave { m.saveSlot(slot) }
                ui.slotToSave = nil
            }
        } message: {
            Text("Whatever the slot holds now is replaced. The analyser can't show what a slot holds without loading it.")
        }
        .confirmationDialog("Delete the calibration “\(ui.calToDelete ?? "")”?",
                            isPresented: Binding(get: { ui.calToDelete != nil }, set: { if !$0 { ui.calToDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let name = ui.calToDelete { m.deleteCalibration(name) }
                ui.calToDelete = nil
            }
        } message: {
            Text("Its file is removed from this Mac. This can't be undone.")
        }
    }

    private var inUse: String {
        switch m.calSource {
        case .device:
            if m.demo { return "The simulated analyser's own calibration is perfect." }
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
    @ObservedObject var ui: UIState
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
        .onTapGesture { m.setCalSource(.set(set.name)) }
        .contextMenu {
            Button("Use This Calibration") { m.setCalSource(.set(set.name)) }
                .disabled(active)
            Divider()
            Button("Delete…", role: .destructive) { ui.calToDelete = set.name }
        }
        .help("Click to use this calibration. Right-click to delete it.")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Moving the reference plane out to the end of a cable: its delay and loss taken out.
private struct PortExtensionSection: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var cable: CableSetup

    var body: some View {
        let ext = m.portExtension
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Port extension").font(.headline)
                Spacer()
                if ext.isOn {
                    Button("Off") { m.setPortExtension(PortExtension()) }
                        .controlSize(.small)
                }
            }
            Text("With a cable after the calibration plane, readings are of the cable and what is at its end: a short turns round the Smith chart as the frequency rises. Taking the cable's delay out puts the plane at its end.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Length")
                    NumberField(label: "Extension length in metres", value: ext.length(velocityFactor: cable.velocityFactor), range: -10...200, decimals: 4) { len in
                        var e = ext
                        e.delay = PortExtension.delay(length: len, velocityFactor: cable.velocityFactor)
                        m.setPortExtension(e)
                    }
                    .frame(width: 84)
                    Text("m at velocity factor \(Fmt.field(cable.velocityFactor, maxDecimals: 3))").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Delay")
                    NumberField(label: "Extension delay in nanoseconds", value: ext.delay * 1e9, range: -100...1000, decimals: 4) { ns in
                        var e = ext
                        e.delay = ns * 1e-9
                        m.setPortExtension(e)
                    }
                    .frame(width: 84)
                    Text("ns one way").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Loss")
                    NumberField(label: "Extension loss in dB at 1 GHz", value: ext.lossAt1GHz, range: 0...30, decimals: 3) { db in
                        var e = ext
                        e.lossAt1GHz = db
                        m.setPortExtension(e)
                    }
                    .frame(width: 84)
                    Text("dB one way at 1 GHz").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Set From an Open or Short at Its End") {
                if let problem = m.portExtensionFromSweep() { m.message = problem }
            }
            .controlSize(.small)
            .disabled(m.sweep == nil)
            .help("Put an open or a short at the end of the cable and sweep; this reads the cable's delay and loss from that sweep")
        }
    }
}

extension CalibrationTool {
    /// What the analyser holds of its own, and what its firmware can keep: the stock firmware and
    /// the open firmware's images differ.
    var deviceCalText: String {
        let kind = m.identity?.kind
        if let image = kind?.openImage, kind?.hasOwnCalibration == false {
            return "This firmware (open image \(image)) has no calibration of its own: use one kept on this Mac."
        }
        let loaded = m.deviceCal.isEmpty ? "The analyser has no calibration of its own loaded."
                                         : "Loaded: \(m.deviceCal.joined(separator: ", "))."
        if m.identity?.analyser == .h {
            return loaded + " The NanoVNA-H works its calibration out from the slot saved or recalled last whenever the range changes, so the one in use is that slot's; it starts with its default slot, usually 0."
        }
        guard let kind, kind.isOpen else {
            return loaded + (m.deviceCal.isEmpty ? "" : " Slots keep it when the analyser is switched off; it starts with the slot it recalled last.")
        }
        if !kind.hasSlots {
            return loaded + " This firmware keeps it until the analyser is switched off: it has no save slots."
        }
        return loaded + " Slots 0 to 6 hold the open firmware's own calibrations, and slot 0 loads at start-up. The stock firmware's slots look empty here: they are still there, and come back when the stock firmware is put back. Saving into a slot replaces the stock calibration in it."
    }
}
