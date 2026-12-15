// In-app manual (Help › VMAT VNA Help). The guided tour is in Tour.swift.
//
// The text overlaps the README; when a feature changes, update both.

import SwiftUI

struct ManualTopic: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let body: String
}

enum Manual {
    static let topics: [ManualTopic] = [
        ManualTopic(id: "start", title: "Getting started", symbol: "play.circle", body: """
            1. Connect the NanoVNA-F V2 or NanoVNA-H to your Mac with its USB cable and switch it on. No driver is needed.
            2. Open VMAT VNA. It finds the analyser by its USB identity, connects, and runs a first sweep. The analyser's name appears at the top left of the toolbar, with a green dot.

            **The window.** The controls are on the left: the large read-outs, the sweep range, the bands, the calibration and the Sweep button. The charts are in the middle: a Smith chart and three stacked charts. One tool at a time is in the panel on the right, chosen with the symbols at its top: Markers, Calibrate, Tune, Compare, Limits, Log, Filter, Cable and Component. The buttons at the ends of the toolbar hide and show the controls and the panel. Messages appear in a line under the charts.

            The app only ever opens the serial port of a USB device that names itself one of the analysers it knows (SYSJOINT's NanoVNA-F V2, or the NanoVNA-H by its ChibiOS port), so other boards are left alone. While it runs it has the analyser to itself; the command-line tool and the MCP server then go through the app. With both analysers plugged in, **Analyser › Connect To** chooses which one.

            **The NanoVNA-H** sweeps 50 kHz to 1.5 GHz, 101 points at a time: longer sweeps are stitched from several, and the 2.4 GHz band is greyed. The app pauses the H's own sweeping for each of its scans and lets it run again after each single sweep (not while sweeping continuously or tuning). Its own calibration covers its 101 points and goes in one of its five slots, because hugen79's firmware works the calibration out again from the slot whenever the range changes (DiSlord's keeps it in memory); outside that slot's range the H doesn't answer zeros, so calibrate over the range you sweep. Firmware updates, point averaging and the analyser's files belong to the F V2's open firmware and aren't offered for the H.

            **No analyser at hand?** Click **Try Demo Mode** (or **Analyser › Demo Mode**). A simulated analyser is connected to an antenna, a filter, a cable, a load or nothing; choose with the **Demo** badge. Nothing real is measured in demo mode.

            When the app quits, it gives the analyser back as it found it: its own sweep range, its own correction switched on.
            """),
        ManualTopic(id: "notice", title: "Before you connect something", symbol: "exclamationmark.triangle", body: """
            - **Never connect anything that sends out power** (a transmitter, a signal generator, an amplifier's output, a powered antenna feed) to either port without an attenuator that brings it well below the analyser's maximum input level, given in SYSJOINT's manual. Too much power damages the receiver.
            - **Discharge cables and circuits** before connecting them: a charged cable or capacitor can damage the ports.
            - **Readings are only as good as the calibration.** Calibrate with the cables and adapters you will measure through, over the frequencies you will measure, and check the result with a standard you know.
            - VMAT VNA is provided as is, without warranty of any kind, under the MIT License. NanoVNA-F is a product of SYSJOINT; this project isn't affiliated with or endorsed by SYSJOINT.
            """),
        ManualTopic(id: "sweep", title: "Sweeps", symbol: "waveform.path", body: """
            **The range.** Type a start and stop, or a centre and span, and press Return. A number without a unit is in megahertz; k, M and G work too. The analyser covers 50 kHz to 3 GHz. Nothing is swept while you type; Esc forgets what you typed.

            **Bands.** The band buttons jump to 433 MHz, 868 MHz, 2.4 GHz or the full range. The **+** button keeps the range being swept as a band of your own (up to four); right-click one to remove it.

            **Points.** 51 to 1601. More points show narrower features and take longer: about 15 ms a point. The analyser takes at most 301 points at a time, so longer sweeps are stitched from several scans without a seam.

            **Sweep once** with the Sweep button or ⌘R; **sweep continuously** with ⇧⌘R or the toolbar's loop button. While a sweep runs the Sweep button reads Stop; it, or ⌘., stops at once, and the charts keep the sweep before. (With the open firmware from 0.4.1 the analyser stops within a point; the stock firmware finishes the part it is measuring first, so the next sweep can take a moment to begin.)

            **Averaging** shows the mean of the last 2 to 16 sweeps: less noise, slower to follow a change. Any change of settings starts it over, and so does a sweep that reads very differently from the one before, as when another standard or antenna goes on the port.

            **Zeros.** Outside the range of the analyser's own calibration it answers zero for every point. The app says so: choose a calibration kept on this Mac, or calibrate the analyser for that range.
            """),
        ManualTopic(id: "charts", title: "Charts and markers", symbol: "chart.xyaxis.line", body: """
            **The Smith chart** shows S11 as impedance: the centre is a perfect 50 Ω match, the right edge an open, the left edge a short. The upper half is inductive, the lower half capacitive.

            **The stacked charts** each show one quantity against frequency: return loss, SWR, S21 gain, S11 phase, resistance, reactance, S21 phase or S21 group delay. Click a chart's title to choose.

            **Hover** over any chart for the exact readings at that frequency; the same point is shown on every chart.

            **Markers.** Click or drag on a chart to move the active marker there; the first click adds marker 1. The large read-outs follow the active marker; without one they show the lowest SWR. ⇧⌘M adds a marker, ⌘L puts it on the lowest SWR, ⌘B puts two on the edges of the stretch below SWR 2. The Markers tool lists them with their readings; type a frequency to move one.

            **Scale and zoom.** Right-click a chart for a fixed vertical scale, to zoom out, or to go back to the range before. Hold ⌥ (Option) and drag across a chart to sweep that range.

            **The sweep summary** under the Smith chart gives the lowest SWR, how wide the stretch below SWR 2 and 1.5 is, and for a transmission the peak and its 3 dB width.
            """),
        ManualTopic(id: "calibration", title: "Calibration", symbol: "checkmark.seal", body: """
            A calibration measures known standards on port 1, so the analyser's own errors can be taken out of every sweep after it. It holds for the frequencies it was made over, and for the cables and adapters that were on port 1 at the time.

            **On this Mac** (Analyser › New Calibration…, ⇧⌘K). Give it a name, a range (the whole band serves any narrower sweep) and a number of points, then put the OPEN, the SHORT and the LOAD on port 1 in turn when asked. With a through, the isolation and a cable from port 1 to port 2 follow, for S21. Each standard is swept twice; while the two still disagree, as a connector just fitted can for a minute, it is measured again by itself, up to four times; then the app says how well they agree, and asks when a reading doesn't look like the standard it should be. Sets are kept on disk and shared with the command-line tool. Choose the one in use under Calibration on the left. A set belongs to the analyser it was measured on, and on the NanoVNA-H to its firmware too: after changing the H's firmware, measure the sets again.

            **In the analyser.** The same sheet, set to "In the analyser", makes the analyser's own calibration: it then corrects inside the analyser, on its own screen too, but only over one range of up to 301 points. With a through it takes the isolation too, as on this Mac, where the firmware has that step (the open firmware and the NanoVNA-H do; SYSJOINT's stock firmware doesn't). It can be kept in one of the analyser's seven save slots (0 to 6; slot 0 is the one it starts with). The Calibrate tool recalls a slot or saves into one. The analyser can't show what a slot holds without loading it, and recalling an empty slot changes nothing.

            **Port extension.** With a cable between the calibration plane and what you measure, the readings include the cable: a short at its end turns round the Smith chart as the frequency rises. The Calibrate tool's port extension takes the cable's delay and loss out. Give its length (with the velocity factor set in the Cable tool) or its delay, or put an open or a short at its end, sweep, and click **Set From an Open or Short at Its End**.
            """),
        ManualTopic(id: "antenna", title: "Tuning an antenna", symbol: "tuningfork", body: """
            **Tune** (⌘T). Give the band the antenna has to work over, for example 863 to 870 MHz. The app then sweeps quickly and narrowly around it, again and again, and shows the highest SWR in the band, where the dip is, how far that is from the band's centre, and how far it has moved since you started. A dip below the band means a wire antenna is too long; above it, too short. Stopping (⌘.) brings back the sweep you had before. With a calibration kept on this Mac, the tuning sweep stays inside its range.

            **Compare.** File › Keep Sweep to Compare (⌘S) keeps the sweep on the charts under a name. Kept sweeps are drawn behind the live one, up to four at once, each in its own colour and line pattern, and the read-out at the pointer gives their values too. File › Open Touchstone… (⌘O) adds .s1p and .s2p files from elsewhere.

            **Limits.** Rules such as "SWR below 2 from 863 to 870 MHz" or "S21 above −3 dB from 430 to 438 MHz". Each is drawn on its chart, hatched on the side the trace must keep out of, and every sweep passes or fails; the verdict shows under the large read-outs. A limit passes only when the sweep covers its whole band.
            """),
        ManualTopic(id: "log", title: "Logging over time", symbol: "clock.arrow.circlepath", body: """
            The Log tool records a reading over time: at one frequency, or at the dip wherever it moves. A reading is taken from every sweep, or one every so often. With one frequency, the sweep can be narrowed around it for several readings a second; the sweep there was comes back when the log stops.

            The timeline shows SWR, return loss, resistance, reactance, S21 or the dip's frequency, with the lowest, highest, mean and latest value. Hover for the reading at a moment.

            Every reading is written to a CSV file as it comes, in ~/Library/Application Support/VMAT VNA/logs, so a long log survives the app. **Export CSV…** saves a copy elsewhere.
            """),
        ManualTopic(id: "measure", title: "Filters, cables and components", symbol: "camera.filters", body: """
            **Filter.** Connect the filter between port 1 and port 2 and sweep across it, with a calibration that has a through (or the analyser's own). The Filter tool reads S21: the kind of filter, its insertion loss, centre, the bands within 3, 6, 20, 40 and 60 dB of the peak, Q, shape factor, ripple, return loss in the passband and group delay. **Show Its Charts** sets the stacked charts to S21 gain, group delay and return loss.

            **Cable.** Connect the cable to port 1, open or shorted at its far end. The Cable tool gives its length from the phase, for a velocity factor (0.66 for solid polyethylene, 0.85 for foam, 1 for air), its one-way loss, and the reflections along it in the time domain: a fault or connector shows as a peak at its distance. A wider sweep resolves more finely; more points see further. Give a known length to find the velocity factor instead. With a sweep that starts at the bottom of the range (50 kHz), it also shows the impedance along the cable in ohms: 50 all along for a good 50 Ω line, a step to another impedance where a different piece starts, a bump up at an inductive spot and a dip at a capacitive one.

            **Component.** Put the part on port 1, as close to the calibration plane as it will go. The Component tool reads it at the active marker: its impedance, the series and the parallel equivalents with their L or C, Q, and the resonances in the sweep. Above about 2 kΩ a 50 Ω analyser can't tell a part from an open.
            """),
        ManualTopic(id: "files", title: "Files", symbol: "doc", body: """
            - **File › Export Touchstone…** (⌘E) saves the sweep on the charts as .s1p, or .s2p with S21. S12 and S22 are written as zeros: the analyser doesn't measure them.
            - **Analyser › Files on the Analyser…** lists the sweeps the analyser saved on its own drive (with the open firmware from 0.5.3: on the analyser, Menu › More › Save sweep, as SWEEP001.S1P or .S2P). Keep one to compare against, export it, or delete it; the analyser keeps room for about ten sweeps of 801 points and always enough for a firmware update. Sweeping stops while the sheet is open.
            - **Calibration sets**, **kept sweeps** and **logs** are in ~/Library/Application Support/VMAT VNA, in the folders calibrations, sweeps and logs. Show in Finder in each tool opens them.
            """),
        ManualTopic(id: "firmware", title: "Updating the firmware", symbol: "arrow.down.circle", body: """
            **Analyser › Update Firmware…** installs an update.bin on the analyser. Choose the file; the sheet says which version is in it.

            **Over USB.** With the open firmware from 0.5.1 the file goes over the USB cable and the analyser restarts to install it: no button to hold, about 15 seconds. The analyser's screen shows the progress; don't switch it off until it has started again. Sweeping stops meanwhile.

            **Through the analyser's drive.** Any other firmware (the stock one included) installs from the analyser's own drive. Switch it off, hold the middle button and switch it on until it shows "Bootloader V2.0": its drive, NO NAME, appears on the Mac. The app recognises it, copies the file, checks it and ejects the drive; then switch the analyser off and on again without the button. This is also the way back to any firmware, whatever is on the analyser.

            **The NanoVNA-H.** Its firmware goes in through the chip's DFU mode, with dfu-util (in Terminal: brew install dfu-util). With the H connected, the app puts it in DFU mode itself; or put it there from its menu (CONFIG › DFU), or hold the jog switch in while switching it on. Before writing, the app reads the H's whole flash back twice and keeps it in ~/Library/Application Support/VMAT VNA/NanoVNA-H backups; choosing such a backup in the sheet puts the old firmware back, its slots too. The app writes only the H's open firmware or a whole-flash backup: either keeps a way back to DFU, which on the H otherwise means opening its case.

            **VMAT VNA › Check for Updates…** asks GitHub for the latest release (and once a day by itself, unless switched off in Settings). A newer app opens its download page; a newer open firmware is downloaded, checked against the release's checksums, and handed to Update Firmware.

            Either way the sheet shows the version the analyser comes back with. Never copy a file larger than about 1.9 MB to the analyser's drive: its chip holds 2 MB, though the drive says 16.
            """),
        ManualTopic(id: "integrations", title: "Command line, API and AI assistants", symbol: "terminal", body: """
            **Command line.** vna.py (inside the app, or in the project's folder) sweeps, saves Touchstone, makes calibrations, recalls and saves the analyser's slots, takes screenshots of its screen, and lists, copies and deletes the sweeps the analyser saved on its drive. While the app runs it goes through the app.

            **Local API.** While it runs, the app serves JSON on http://127.0.0.1:53006, reachable from this Mac only. Settings › Integrations lists the endpoints; the README says what each takes.

            **AI assistants.** The MCP server included in the app lets Claude, Codex and other assistants run sweeps, read them, tune, log, make a calibration step by step, and fetch the sweeps the analyser saved on its drive. Settings › Integrations adds it to an assistant with one click. An assistant can't see your bench, so it asks you to connect each calibration standard and waits for your answer.
            """),
        ManualTopic(id: "trouble", title: "Troubleshooting", symbol: "wrench.and.screwdriver", body: """
            **"Looking for the analyser…" stays.** Check that it is switched on and that the USB cable carries data (some charging cables don't). The app keeps looking and connects as soon as it appears.

            **"In use by another program".** Only one program can use the analyser's port at a time: quit the other one (a terminal, another copy of the app).

            **Every reading is zero.** The range is outside the analyser's own calibration. Choose a calibration kept on this Mac, or calibrate the analyser for this range.

            **A calibration is refused for this range.** A set kept on this Mac holds only over its own range. Sweep inside it, choose another set, or make a new one.

            **The readings jump about.** Check the connectors are tight, keep hands and cables still, and try averaging.
            """),
    ]
}

/// Help › VMAT VNA Help.
final class ManualSelection: ObservableObject {
    @Published var topic: String? = Manual.topics.first?.id
}

struct ManualView: View {
    @StateObject private var selection = ManualSelection()

    var body: some View {
        NavigationSplitView {
            List(Manual.topics, selection: $selection.topic) { t in
                Label(t.title, systemImage: t.symbol).tag(t.id)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            if let t = Manual.topics.first(where: { $0.id == selection.topic }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(t.title, systemImage: t.symbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Brand.accent)
                        ForEach(Array(t.body.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, para in
                            Text(markdown(para)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .tint(Brand.accent)
    }

    private func markdown(_ s: String) -> AttributedString {
        // Inline markdown only: show "- " list items as bullets.
        let text = s.components(separatedBy: "\n")
            .map { $0.hasPrefix("- ") ? "•  " + $0.dropFirst(2) : $0 }
            .joined(separator: "\n")
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
