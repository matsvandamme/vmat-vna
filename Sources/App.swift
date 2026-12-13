import SwiftUI

/// One model for the whole app.
enum Shared {
    static let model = VNAModel()
    static let ui = UIState()
    static let chartPrefs = ChartPrefs()
    static let hover = ChartHover()
    static let zoom = ZoomSelection()
    static let wizard = CalWizard(model)
    static let updater = FirmwareUpdater(model)
    static let analyserFiles = AnalyserFilesSheet(model)
    static let updates = UpdateChecker(model)
    static let logSetup = LogSetup()
    static let cableSetup = CableSetup()
    static let api: APIServer = {
        let api = APIServer(model: model, wizard: wizard)
        api.start()
        return api
    }()

    /// SwiftUI's openWindow, captured from a view (the AppDelegate has no environment).
    static var openWindow: OpenWindowAction?

    /// SwiftUI's openSettings, captured the same way.
    static var openSettings: (() -> Void)?

    static func openMainWindow() {
        openWindow?(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // The app follows the macOS appearance. VMATVNA_APPEARANCE=light|dark forces one (screenshots).
        if let a = ProcessInfo.processInfo.environment["VMATVNA_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua)
        }
        if let path = Prefs.snapshotPath { Snapshot.schedule(to: path) }
        _ = Shared.api
        if Prefs.snapshotPath == nil { Shared.updates.checkAtLaunch() }
    }

    /// The analyser gets its own sweep range and correction back before the app goes.
    func applicationWillTerminate(_ notification: Notification) {
        Shared.model.shutdown()
    }

    // An instrument's window is the app: closing it quits, which also hands the analyser back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// The Analyser menu.
struct AnalyserMenu: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Button("Sweep Once") { m.runSweep() }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!m.connected || m.sweeping)
        Toggle("Sweep Continuously", isOn: Binding(get: { m.continuous }, set: { m.setContinuous($0) }))
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!m.connected)
        Button("Stop Sweeping") { m.stopSweeping() }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!m.sweeping && !m.continuous)
        Toggle("Tune for \(Fmt.hz(m.tuneStart, maxDecimals: 3)) – \(Fmt.hz(m.tuneStop, maxDecimals: 3))",
               isOn: Binding(get: { m.tuning }, set: { on in
                   if on { Shared.ui.show(.tune) }
                   on ? m.startTuning() : m.stopTuning()
               }))
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!m.connected || m.calibrating)
        Divider()
        // Not a submenu: SwiftUI doesn't disable items inside a submenu in the menu bar, and an
        // unavailable command has to look unavailable.
        ForEach(Band.presets + m.bands) { band in
            Button("Go to \(band.title == "Full" ? "the Full Band" : band.title)") { m.setRange(start: band.start, stop: band.stop) }
                .disabled(!m.connected || band.start >= SweepPlan.maxHz)
        }
        Button("Keep This Range as a Band") { m.keepBand() }
            .disabled(!m.connected || m.bands.count >= VNAModel.maxBands)
        Divider()
        Picker("Points", selection: Binding(get: { m.points }, set: { m.setPoints($0) })) {
            ForEach(VNAModel.pointChoices, id: \.self) { Text("\($0) Points").tag($0) }
        }
        Divider()
        Button("New Calibration…") { Shared.wizard.open() }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(!m.connected || m.calibrating || m.updatingFirmware)
        Divider()
        Button("Files on the Analyser…") { Shared.analyserFiles.open() }
            .disabled(!m.connected || m.demo || m.identity?.kind.hasFiles != true || m.calibrating || m.updatingFirmware)
        // The firmwares it installs are the F V2's: never offered with a NanoVNA-H connected.
        Button("Update Firmware…") { Shared.updater.open() }
            .disabled(m.demo || m.calibrating || m.identity?.analyser == .h)
        Divider()
        // Two analysers plugged in: which one the app drives.
        if m.analyserPorts.count > 1 {
            Picker("Connect To", selection: Binding(get: { m.selectedPort }, set: { m.chooseAnalyser(port: $0) })) {
                ForEach(m.analyserPorts, id: \.port) { a in
                    Text("\(a.model.title) on \(a.port.replacingOccurrences(of: "/dev/cu.", with: ""))").tag(a.port)
                }
            }
            // Open while a sweep runs too: choosing then stops it (chooseAnalyser).
            .disabled(m.demo || m.calibrating || m.updatingFirmware)
            Divider()
        }
        // A simulated analyser, for trying the app without one. Not offered while a real one
        // is connected.
        Toggle("Demo Mode", isOn: Binding(get: { m.demo }, set: { m.setDemo($0) }))
            .disabled(m.connected && !m.demo)
        if m.demo {
            Picker("Simulated Device", selection: Binding(get: { m.demoDUT }, set: { m.setDemoDUT($0) })) {
                ForEach(DemoDUT.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        }
    }
}

/// The Markers menu: everything the pointer can do with markers is also in the menu bar.
struct MarkersMenu: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Button("Add Marker") { m.addMarker() }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(m.sweep == nil || m.markers.count >= VNAModel.maxMarkers)
        Button("Mark Lowest SWR") { m.markBestMatch() }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(m.sweep == nil)
        Button("Mark the Edges of SWR 2") { m.markBandEdges(below: 2) }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(m.sweep == nil)
        Divider()
        ForEach(m.markers) { marker in
            Toggle("Marker \(marker.number)  \(Fmt.hz(marker.freq, maxDecimals: 3))",
                   isOn: Binding(get: { m.activeMarker == marker.id }, set: { if $0 { m.activeMarker = marker.id } }))
        }
        if !m.markers.isEmpty { Divider() }
        Button("Remove Active Marker") { if let id = m.activeMarker { m.removeMarker(id) } }
            .disabled(m.activeMarker == nil)
        Button("Remove All Markers") { m.removeAllMarkers() }
            .disabled(m.markers.isEmpty)
    }
}

/// File menu: keeping the sweep on the charts, and other sweeps to compare it with.
struct FileMenu: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Button("Keep Sweep to Compare") {
            Shared.ui.show(.compare)
            m.keepSweep(as: SweepStore.freeName(among: m.savedSweeps.map(\.name)))
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(m.sweep == nil || m.sweep?.allZero == true)
        Button("Open Touchstone…") {
            Shared.ui.show(.compare)
            m.importTouchstone()
        }
        .keyboardShortcut("o", modifiers: .command)
        Divider()
        Button("Export Touchstone…") { m.exportTouchstone() }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(m.sweep == nil || m.sweep?.allZero == true)
    }
}

/// View menu: the two side panes, the tools, and the charts.
/// Help menu: the manual and the tour.
struct HelpMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("VMAT VNA Help") { openWindow(id: "manual") }
            .keyboardShortcut("?", modifiers: .command)
        Button("Take the Tour") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            Shared.ui.startTour()
        }
    }
}

struct ViewMenu: View {
    @ObservedObject var ui: UIState
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        Button(ui.showControls ? "Hide Controls" : "Show Controls") { ui.showControls.toggle() }
            .keyboardShortcut("s", modifiers: [.command, .control])  // the Mac's Show Sidebar shortcut
        Button(ui.showInspector ? "Hide Tool Panel" : "Show Tool Panel") { ui.showInspector.toggle() }
            .keyboardShortcut("i", modifiers: [.command, .option])   // the Mac's Show Inspector shortcut
        Divider()
        ForEach(Array(Tool.allCases.enumerated()), id: \.offset) { i, tool in
            Button(tool.title) { ui.show(tool) }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option])
        }
        Divider()
        Toggle("Show Round Chart", isOn: $prefs.showSmith)
        Picker("Round Chart", selection: $prefs.roundChart) {
            ForEach(RoundChart.allCases) { Text($0.title).tag($0) }
        }
        Menu("Smith Chart Layers") {
            ForEach(SmithLayer.allCases) { layer in
                Toggle(layer.title, isOn: Binding(get: { prefs.smithLayers.contains(layer) },
                                                 set: { if $0 { prefs.smithLayers.insert(layer) } else { prefs.smithLayers.remove(layer) } }))
            }
            Divider()
            Button("Show All") { prefs.smithLayers = Set(SmithLayer.allCases) }
            Button("Standard Layers") { prefs.smithLayers = SmithLayer.standard }
            Button("Hide All") { prefs.smithLayers = [] }
        }
        ForEach(0..<3, id: \.self) { slot in
            Picker(["Top", "Middle", "Bottom"][slot] + " Chart", selection: Binding(get: { prefs.kinds[slot] }, set: { prefs.setKind($0, slot: slot) })) {
                ForEach(Array(TraceKind.groups.enumerated()), id: \.offset) { k, group in
                    if k > 0 { Divider() }
                    ForEach(group.kinds) { Text($0.title).tag($0) }
                }
            }
        }
        Divider()
    }
}

@main
struct VMATVNAApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("VMAT VNA", id: "main") {
            ContentView(m: Shared.model, ui: Shared.ui, wizard: Shared.wizard, updater: Shared.updater, files: Shared.analyserFiles,
                        updates: Shared.updates)
                .background(EnvironmentCapture())
        }
        .defaultSize(width: 1380, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Analyser") { AnalyserMenu(m: Shared.model) }
            CommandMenu("Markers") { MarkersMenu(m: Shared.model) }
            CommandGroup(before: .toolbar) { ViewMenu(ui: Shared.ui, prefs: Shared.chartPrefs) }
            // Where New would be: the app has one analyser to show, and saves sweeps instead.
            CommandGroup(replacing: .newItem) { FileMenu(m: Shared.model) }
            CommandGroup(replacing: .help) { HelpMenu() }
            CommandGroup(after: .appInfo) { Button("Check for Updates…") { Shared.updates.check(manual: true) } }
        }

        Window("VMAT VNA Help", id: "manual") {
            ManualView()
        }
        .defaultSize(width: 860, height: 580)

        Settings {
            SettingsView()
        }
    }
}

/// Hands SwiftUI's window-opening actions to code that has no environment of its own.
private struct EnvironmentCapture: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear.onAppear {
            Shared.openWindow = openWindow
            Shared.openSettings = { openSettings() }
        }
    }
}

/// Which pane of Settings is showing.
final class SettingsState: ObservableObject {
    // VMATVNA_SETTINGS=integrations: Settings opens at that pane, and is what a snapshot shows.
    @Published var pane = ProcessInfo.processInfo.environment["VMATVNA_SETTINGS"] ?? "general"
}

struct SettingsView: View {
    @StateObject private var state = SettingsState()

    var body: some View {
        TabView(selection: $state.pane) {
            GeneralPane().tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            IntegrationsPane(m: Shared.model).tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }.tag("integrations")
        }
        .frame(width: 560)
        .tint(Brand.accent)
    }
}

private struct GeneralPane: View {
    @ObservedObject private var look = Look.shared
    @ObservedObject private var updates = Shared.updates

    var body: some View {
        Form {
            Toggle("Check for updates once a day", isOn: $updates.automatic)
            Text("Asks GitHub for the latest release of the app and the open firmware; nothing else is sent.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Glass look", isOn: $look.preferred)
                .disabled(!Look.available)
            Text(Look.available ? "Liquid Glass on the buttons, the read-outs and the labels over the charts."
                                : "Liquid Glass needs macOS 26 or later.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// VMATVNA_SNAPSHOT: writes the main window as a picture, for screenshots and for checking
/// the layout where the screen can't be recorded.
enum Snapshot {
    static func schedule(to path: String) {
        let delay = Double(ProcessInfo.processInfo.environment["VMATVNA_SNAPSHOT_DELAY"] ?? "") ?? 3
        DispatchQueue.main.asyncAfter(deadline: .now() + delay - 1) {
            for f in Prefs.startMarkers { Shared.model.addMarker(at: f) }
        }
        // VMATVNA_TOOL=tune|compare|limits: the tool the panel shows. VMATVNA_TUNE=1, in a demo
        // copy: tuning starts once the first sweep is in.
        if let tool = ProcessInfo.processInfo.environment["VMATVNA_TOOL"].flatMap(Tool.init(rawValue:)) { Shared.ui.show(tool) }
        if Prefs.testCopy, let tune = ProcessInfo.processInfo.environment["VMATVNA_TUNE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Shared.model.startTuning() }
            // VMATVNA_TUNE=stop: and stops again, to check that the sweep there was comes back.
            if tune == "stop" { DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { Shared.model.stopTuning() } }
        }
        if ProcessInfo.processInfo.environment["VMATVNA_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Shared.openSettings?() }
        }
        // VMATVNA_LOG=dip|<frequency>, in a demo copy: a log starts once the first sweep is in.
        if Prefs.testCopy, let what = ProcessInfo.processInfo.environment["VMATVNA_LOG"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                Shared.model.startLogging(what == "dip" ? .dip : .frequency(Fmt.parseHz(what) ?? 868e6), interval: 0, narrow: false)
            }
        }
        // VMATVNA_WIZARD=auto|show, in a demo copy: the calibration wizard runs by itself.
        if Prefs.testCopy, let mode = ProcessInfo.processInfo.environment["VMATVNA_WIZARD"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Shared.wizard.autoRun(stopEarly: mode == "show") }
        }
        // VMATVNA_FIRMWARE=/path/update.bin, in a test copy: the firmware sheet, with that file chosen.
        if Prefs.testCopy, let file = ProcessInfo.processInfo.environment["VMATVNA_FIRMWARE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                Shared.updater.open()
                Shared.updater.take(URL(fileURLWithPath: file))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { take(to: path) }
    }

    private static func take(to path: String) {
        // A sheet is a window of its own: when one is up, it is what there is to see.
        let settings = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
        guard let main = settings ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && !$0.isSheet }),
              let view = (main.attachedSheet ?? main).contentView.map({ $0.superview ?? $0 }),
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
        if ProcessInfo.processInfo.environment["VMATVNA_SNAPSHOT_QUIT"] == "1" {
            // An open sheet holds the app back from quitting: close it first.
            if Shared.wizard.showing { Shared.wizard.cancel() }
            if Shared.updater.showing { Shared.updater.close() }
            if Shared.analyserFiles.showing { Shared.analyserFiles.close() }
            if Shared.updates.showing { Shared.updates.showing = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
    }
}
