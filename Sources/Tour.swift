// The guided tour: dims the window except the part being shown, explains it in a callout,
// and invites you to try it there (the highlighted area stays clickable). Shown once, on the
// first launch, and again from Help › Take the Tour.

import SwiftUI

/// Parts of the window the tour can highlight.
enum TourSpot: Hashable {
    case meters, sweep, sweepButton, calibration, charts, toolPanel
}

struct TourAnchors: PreferenceKey {
    static var defaultValue: [TourSpot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourSpot: Anchor<CGRect>], nextValue: () -> [TourSpot: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func tourSpot(_ spot: TourSpot) -> some View {
        anchorPreference(key: TourAnchors.self, value: .bounds) { [spot: $0] }
    }
}

/// What a step's "Try it" compares against: the state when the step began.
struct TourSnapshot {
    var start = 0.0, stop = 0.0
    var sweepTaken: Date?
    var markers = 0

    init() {}
    init(_ m: VNAModel) {
        (start, stop, sweepTaken, markers) = (m.start, m.stop, m.sweep?.taken, m.markers.count)
    }
}

struct TourStep {
    var spots: [TourSpot] = []
    /// The tool to show in the panel on the right for this step.
    var tool: Tool?
    let title: String
    let text: String
    var tryIt: String?
    /// Whether the "Try it" has been done since the step began.
    var done: ((VNAModel, TourSnapshot) -> Bool)?
}

enum Tour {
    static let steps: [TourStep] = [
        TourStep(title: "Welcome to VMAT VNA",
                 text: "This tour shows the main parts of the window in about a minute. Each step highlights one part, which you can try out. Skip it if you like; Help › Take the Tour shows it again."),
        TourStep(title: "Connection",
                 text: "The app finds the NanoVNA-F V2 or NanoVNA-H by itself whenever it's plugged in over USB and switched on, and runs a first sweep. When it's connected, its name shows at the top left with a green dot. No analyser at hand? Try Demo Mode there.",
                 tryIt: "Check that the dot at the top left is green.",
                 done: { m, _ in m.connected }),
        TourStep(spots: [.meters], title: "Read-outs",
                 text: "SWR, return loss and impedance at the active marker, or at the lowest SWR when there is no marker. Under them, the frequency, and the series inductance or capacitance the reactance amounts to."),
        TourStep(spots: [.sweep], title: "The sweep",
                 text: "The range as start and stop, or centre and span, and the number of points. A number without a unit is in megahertz. Values apply when you press Return. The band buttons jump to a band; + keeps the range as a band of your own.",
                 tryIt: "Click one of the band buttons.",
                 done: { m, b in m.start != b.start || m.stop != b.stop }),
        TourStep(spots: [.sweepButton], title: "Sweeping",
                 text: "One sweep with this button or ⌘R. To watch a change as you make it, sweep continuously with ⇧⌘R or the loop button in the toolbar. While a sweep runs this button stops it, as ⌘. does.",
                 tryIt: "Click SWEEP.",
                 done: { m, b in m.sweep?.taken != b.sweepTaken }),
        TourStep(spots: [.charts], title: "Charts and markers",
                 text: "The Smith chart shows the impedance; the stacked charts show one quantity each against frequency (click a title to choose). Hover for exact readings. Click a chart to put a marker there. Right-click for the scale and zoom; ⌥-drag to sweep a range.",
                 tryIt: "Click a chart to place a marker.",
                 done: { m, b in m.markers.count != b.markers }),
        TourStep(spots: [.calibration, .toolPanel], tool: .calibration, title: "Calibration",
                 text: "Readings are only as good as the calibration. Choose the one in use on the left. The Calibrate tool lists the sets kept on this Mac and makes new ones (⇧⌘K): open, short and load on port 1, one at a time. It also makes the analyser's own calibration, and moves the reference plane to the end of a cable."),
        TourStep(spots: [.toolPanel], tool: .tune, title: "Tuning an antenna",
                 text: "The panel on the right holds one tool at a time, chosen with the symbols at its top. Tune sweeps quickly around the band an antenna must cover and shows its worst SWR there, where the dip is, and which way to trim."),
        TourStep(spots: [.toolPanel], tool: .compare, title: "Compare and limits",
                 text: "Compare keeps sweeps (⌘S) and draws them behind the live one, so before and after can be seen together. Limits, the next tool, judge every sweep against rules such as SWR below 2 across a band, with pass or fail."),
        TourStep(spots: [.toolPanel], tool: .log, title: "More tools",
                 text: "Log records a reading over time, into a CSV file. Filter, Cable and Component read a sweep as a filter (bandwidths, Q, delay), a cable (length, loss, faults along it) or a part (R, L or C, Q)."),
        TourStep(title: "Tour complete",
                 text: "File › Export Touchstone (⌘E) saves a sweep. Settings (⌘,) connects the app to AI assistants and has the local API's address. Help › VMAT VNA Help (⌘?) describes every feature, and Help › Take the Tour shows this tour again."),
    ]
}

// MARK: - Overlay

/// The whole window with a rounded hole over the highlighted area.
struct SpotlightShape: Shape {
    let hole: CGRect?

    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        if let hole { p.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10)) }
        return p
    }
}

struct TourOverlay: View {
    @ObservedObject var m: VNAModel
    @ObservedObject var ui: UIState
    let anchors: [TourSpot: Anchor<CGRect>]
    @ObservedObject private var look = Look.shared
    @Environment(\.openWindow) private var openWindow

    private let calloutWidth: CGFloat = 330
    private let calloutHeight: CGFloat = 250

    var body: some View {
        if let i = ui.tourStep {
            let step = Tour.steps[i]
            GeometryReader { proxy in
                let rects = step.spots.compactMap { anchors[$0].map { proxy[$0] } }
                let hole = rects.dropFirst().reduce(rects.first) { $0?.union($1) }?.insetBy(dx: -8, dy: -8)
                let shape = SpotlightShape(hole: hole)
                ZStack(alignment: .topLeading) {
                    // Dims everything but the hole, and swallows clicks outside it; clicks in the
                    // hole reach the app, so the highlighted part can be tried.
                    shape
                        .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                        .contentShape(shape, eoFill: true)
                        .onTapGesture {}
                    if let hole {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Brand.accent, lineWidth: 2)
                            .frame(width: hole.width, height: hole.height)
                            .offset(x: hole.minX, y: hole.minY)
                            .allowsHitTesting(false)
                    }
                    callout(step, index: i)
                        .frame(width: calloutWidth)
                        .position(position(for: hole, in: proxy.size))
                }
            }
            .transition(.opacity)
        }
    }

    private func callout(_ step: TourStep, index i: Int) -> some View {
        let last = i == Tour.steps.count - 1
        let done = step.done?(m, ui.baseline) ?? false
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(i + 1) of \(Tour.steps.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !last {
                    Button("Skip Tour") { ui.endTour() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .keyboardShortcut(.cancelAction)  // Esc
                }
            }
            Text(step.title).font(.title3.weight(.semibold))
            Text(step.text).fixedSize(horizontal: false, vertical: true)
            if let tryIt = step.tryIt {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: done ? "checkmark.circle.fill" : "hand.point.right.fill")
                        .foregroundStyle(done ? Color.green : Brand.accent)
                    Text(done ? "Done. " + tryIt : "Try it: " + tryIt)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: look.glass ? 12 : 8).fill(Brand.accent.opacity(0.1)))
            }
            HStack {
                if i > 0 { Button("Back") { ui.go(i - 1) } }
                Spacer()
                if last {
                    Button("Open Help") {
                        ui.endTour()
                        openWindow(id: "manual")
                    }
                }
                Button(last ? "Finish" : (i == 0 ? "Start Tour" : "Next")) { ui.go(i + 1) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .glass(look.glass, in: RoundedRectangle(cornerRadius: 20)) {
            $0.background(RoundedRectangle(cornerRadius: 14).fill(Brand.card))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
        }
    }

    /// Beside the hole where there's room (right, then left, then below or above), else centred.
    private func position(for hole: CGRect?, in size: CGSize) -> CGPoint {
        let w = calloutWidth, h = calloutHeight, gap: CGFloat = 18
        guard let hole else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, h / 2 + 12), size.height - h / 2 - 12) }
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, w / 2 + 12), size.width - w / 2 - 12) }
        if size.width - hole.maxX >= w + gap + 8 {
            return CGPoint(x: hole.maxX + gap + w / 2, y: clampY(hole.minY + h / 2))
        }
        if hole.minX >= w + gap + 8 {
            return CGPoint(x: hole.minX - gap - w / 2, y: clampY(hole.minY + h / 2))
        }
        if size.height - hole.maxY >= h + 2 * gap {
            return CGPoint(x: clampX(hole.midX), y: hole.maxY + gap + h / 2)
        }
        return CGPoint(x: clampX(hole.midX), y: clampY(hole.minY - gap - h / 2))
    }
}
