// The main window: the controls on the left, the charts in the middle, one tool at a time in
// a panel on the right, and a toolbar for what you reach for most. Either side can be hidden;
// the charts are always there.

import SwiftUI

/// What the panel on the right can show.
enum Tool: String, CaseIterable, Identifiable {
    case markers, calibration, tune, compare, limits, log, filter, cable, component

    var id: String { rawValue }

    var title: String {
        switch self {
        case .markers: return "Markers"
        case .calibration: return "Calibrate"
        case .tune: return "Tune"
        case .compare: return "Compare"
        case .limits: return "Limits"
        case .log: return "Log"
        case .filter: return "Filter"
        case .cable: return "Cable"
        case .component: return "Component"
        }
    }

    var symbol: String {
        switch self {
        case .markers: return "flag"
        case .calibration: return "checkmark.seal"
        case .tune: return "tuningfork"
        case .compare: return "square.on.square"
        case .limits: return "ruler"
        case .log: return "clock.arrow.circlepath"
        case .filter: return "camera.filters"
        case .cable: return "cable.connector"
        case .component: return "memorychip"
        }
    }
}

final class UIState: ObservableObject {
    // Restored at launch.
    /// The tool in the panel on the right, and whether each side pane is showing.
    @Published var tool: Tool { didSet { Prefs.store.set(tool.rawValue, forKey: "tool") } }
    @Published var showControls: Bool { didSet { Prefs.store.set(showControls, forKey: "showControls") } }
    @Published var showInspector: Bool { didSet { Prefs.store.set(showInspector, forKey: "showInspector") } }
    /// The calibration set being asked about before it is deleted, and the kept sweep.
    @Published var calToDelete: String?
    @Published var sweepToDelete: String?
    /// The analyser's save slot being asked about before it is overwritten.
    @Published var slotToSave: Int?

    init() {
        let d = Prefs.store
        tool = d.string(forKey: "tool").flatMap(Tool.init(rawValue:)) ?? .markers
        showControls = d.object(forKey: "showControls") as? Bool ?? true
        showInspector = d.object(forKey: "showInspector") as? Bool ?? true
    }

    /// Shows a tool, opening the panel if it's hidden.
    func show(_ tool: Tool) {
        self.tool = tool
        if !showInspector { showInspector = true }
    }

    // The guided tour (Tour.swift).
    @Published private(set) var tourStep: Int?
    private(set) var baseline = TourSnapshot()
    /// The tour has been shown once: it doesn't start by itself again.
    var welcomeShown: Bool {
        get { Prefs.store.bool(forKey: "welcomeShown") }
        set { Prefs.store.set(newValue, forKey: "welcomeShown") }
    }

    func startTour() { go(0) }

    func go(_ i: Int) {
        guard Tour.steps.indices.contains(i) else { return endTour() }
        baseline = TourSnapshot(Shared.model)
        let step = Tour.steps[i]
        if let tool = step.tool { show(tool) }
        if step.spots.contains(.toolPanel), !showInspector { showInspector = true }
        if !Set(step.spots).isDisjoint(with: [.meters, .sweep, .sweepButton, .calibration]), !showControls { showControls = true }
        tourStep = i
    }

    func endTour() {
        tourStep = nil
        welcomeShown = true
    }
}

struct ContentView: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var ui: UIState
    @ObservedObject var wizard: CalWizard
    @ObservedObject var updater: FirmwareUpdater
    @ObservedObject var files: AnalyserFilesSheet
    @ObservedObject var updates: UpdateChecker

    static let controlsWidth: CGFloat = 370

    var body: some View {
        HStack(spacing: 0) {
            if ui.showControls {
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView { ControlPanel(m: m).padding(16) }
                    VMATLockup(height: 14)
                        .opacity(0.6)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .accessibilityHidden(true)
                }
                .frame(width: Self.controlsWidth)
                // Not up under the toolbar: it stays one bar across the window.
                .background(Brand.canvas, ignoresSafeAreaEdges: .bottom)
                Divider()
            }
            ChartPane(m: m, prefs: Shared.chartPrefs, ui: ui, hover: Shared.hover)
                .tourSpot(.charts)
                .frame(minWidth: 520)
        }
        .frame(minHeight: 640)
        .inspector(isPresented: $ui.showInspector) {
            ToolPanel(m: m, ui: ui)
                .inspectorColumnWidth(min: 300, ideal: 340, max: 480)
        }
        .toolbar { MainToolbar(m: m, ui: ui, prefs: Shared.chartPrefs) }
        .modifier(NoTitleInToolbar())
        .sheet(isPresented: $wizard.showing) { CalibrationWizardView(w: wizard, m: m).tint(Brand.accent) }
        .sheet(isPresented: $updater.showing) { FirmwareUpdateView(u: updater, m: m).tint(Brand.accent) }
        .sheet(isPresented: $files.showing) { AnalyserFilesView(s: files).tint(Brand.accent) }
        .sheet(isPresented: $updates.showing) { UpdateView(u: updates, m: m).tint(Brand.accent) }
        .overlayPreferenceValue(TourAnchors.self) { anchors in
            TourOverlay(m: m, ui: ui, anchors: anchors)
        }
        .animation(.easeInOut(duration: 0.2), value: ui.tourStep)
        .onAppear {
            // VMATVNA_TOUR_STEP=n opens the tour at step n (screenshots); a picture of the window
            // otherwise never has it. On the first launch it starts by itself.
            if let n = ProcessInfo.processInfo.environment["VMATVNA_TOUR_STEP"].flatMap(Int.init) {
                ui.go(n)
            } else if Prefs.snapshotPath == nil, !ui.welcomeShown, ui.tourStep == nil {
                ui.startTour()
            }
        }
        .tint(Brand.accent)
    }
}

// MARK: - Toolbar

/// The toolbar says what's connected; the app's name beside that adds nothing. (The window
/// keeps its title for the Window menu and Mission Control. Before macOS 15 it stays visible.)
private struct NoTitleInToolbar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

struct MainToolbar: ToolbarContent {
    let m: VNAModel
    let ui: UIState
    let prefs: ChartPrefs

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { ControlsToggle(ui: ui) }
        ToolbarItem(placement: .navigation) { ConnectionStatus(m: m) }
        ToolbarItemGroup(placement: .principal) {
            SweepToolbarButtons(m: m)
            SmithToggle(prefs: prefs)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            MarkerToolbarButtons(m: m)
            ToolPanelToggle(ui: ui)
        }
    }
}

private struct ControlsToggle: View {
    @ObservedObject var ui: UIState

    var body: some View {
        Button { ui.showControls.toggle() } label: { Label("Controls", systemImage: "sidebar.leading") }
            .help(ui.showControls ? "Hide the controls" : "Show the controls")
    }
}

private struct ToolPanelToggle: View {
    @ObservedObject var ui: UIState

    var body: some View {
        Button { ui.showInspector.toggle() } label: { Label("Tools", systemImage: "sidebar.trailing") }
            .help(ui.showInspector ? "Hide the tool panel" : "Show the tool panel: Markers, Calibrate, Tune, Compare, Limits, Log, Filter, Cable, Component")
    }
}

/// Whether the analyser is connected, and demo mode's controls.
struct ConnectionStatus: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(m.connected ? Color.green : (m.connecting ? Color.orange : Color.secondary))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            if m.demo {
                Menu {
                    Picker("Simulated Device", selection: Binding(get: { m.demoDUT }, set: { m.setDemoDUT($0) })) {
                        ForEach(DemoDUT.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button(m.analyserFound ? "Connect to the Analyser" : "Exit Demo Mode") { m.setDemo(false) }
                } label: {
                    Label("Demo", systemImage: "theatermasks")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold))
                }
                .menuStyle(.button)
                .fixedSize()
                .help("A simulated analyser: nothing real is being measured. Click to choose what it's connected to, or to leave demo mode.")
                .accessibilityLabel("Demo mode, simulated analyser")
            } else if !m.connected, !m.connecting, !m.analyserFound {
                Button("Try Demo Mode") { m.setDemo(true) }
                    .help("Try the app with a simulated analyser")
            }
        }
        .padding(.horizontal, 6)
        // Connecting is automatic; this only says where, or what went wrong.
        .help(tip)
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        if let identity = m.identity { return identity.title + (m.demo ? " DEMO" : "") }
        if m.connecting { return "Connecting…" }
        return m.analyserFound ? "Not connected" : "Looking for the analyser…"
    }

    private var tip: String {
        if m.demo { return "Simulated analyser" }
        if !m.connected, let error = m.error { return error }
        guard let identity = m.identity else { return "Connect the NanoVNA-F V2 or NanoVNA-H over USB and switch it on" }
        var parts = ["Serial \(identity.serial)", m.selectedPort.replacingOccurrences(of: "/dev/cu.", with: "")]
        if let battery = m.battery { parts.append(String(format: "battery %.2f V", battery)) }
        return parts.joined(separator: " · ")
    }
}

/// One sweep, and sweeping continuously.
private struct SweepToolbarButtons: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        if m.sweeping, !m.continuous {
            Button { m.stopSweeping() } label: { Label("Stop", systemImage: "stop.fill") }
                .help("Stop this sweep (⌘.)")
        } else {
            Button { m.runSweep() } label: { Label("Sweep Once", systemImage: "play.fill") }
                .disabled(!m.connected || m.sweeping)
                .help("Run one sweep (⌘R)")
        }
        Toggle(isOn: Binding(get: { m.continuous }, set: { m.setContinuous($0) })) {
            Label("Continuous", systemImage: "repeat")
        }
        .disabled(!m.connected)
        .help(m.continuous ? "Sweeping continuously. Click to stop (⌘.)." : "Sweep again and again, for watching a change as you make it")
        Toggle(isOn: Binding(get: { m.tuning }, set: { on in
            if on { Shared.ui.show(.tune) }
            on ? m.startTuning() : m.stopTuning()
        })) {
            Label("Tune", systemImage: "tuningfork")
        }
        .disabled(!m.connected || m.calibrating)
        .help(m.tuning ? "Tuning: a quick sweep around the band, again and again. Click to stop (⌘.)."
                       : "Tune an antenna: a quick sweep around \(Fmt.hz(m.tuneStart, maxDecimals: 3)) – \(Fmt.hz(m.tuneStop, maxDecimals: 3)), again and again (⌘T)")
    }
}

private struct SmithToggle: View {
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        Toggle(isOn: $prefs.showSmith) { Label("Smith Chart", systemImage: "circle.grid.cross") }
            .help(prefs.showSmith ? "Hide the Smith chart" : "Show the Smith chart")
    }
}

private struct MarkerToolbarButtons: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Button { m.addMarker() } label: { Label("Add Marker", systemImage: "flag") }
            .disabled(m.sweep == nil || m.markers.count >= VNAModel.maxMarkers)
            .help("Add a marker (⇧⌘M). Click a chart to move the active marker.")
        Button { m.markBestMatch() } label: { Label("Mark Lowest SWR", systemImage: "arrow.down.to.line") }
            .disabled(m.sweep == nil)
            .help("Put the active marker on the lowest SWR in the sweep")
    }
}

// MARK: - Tool panel

struct ToolPanel: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var ui: UIState

    var body: some View {
        VStack(spacing: 0) {
            // Symbols: the names don't fit side by side. Each has its name as help and for VoiceOver.
            Picker("Tool", selection: $ui.tool) {
                ForEach(Tool.allCases) { tool in
                    Image(systemName: tool.symbol)
                        .help(tool.title)
                        .accessibilityLabel(tool.title)
                        .tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 10)
            Text(ui.tool.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            Divider()
            Group {
                switch ui.tool {
                case .markers: MarkersTool(m: m)
                case .calibration: CalibrationTool(m: m, ui: ui)
                case .tune: TuneTool(m: m)
                case .compare: CompareTool(m: m, ui: ui)
                case .limits: LimitsTool(m: m)
                case .log: LogTool(m: m, setup: Shared.logSetup)
                case .filter: FilterTool(m: m)
                case .cable: CableTool(m: m, setup: Shared.cableSetup)
                case .component: ComponentTool(m: m)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tourSpot(.toolPanel)
    }
}
