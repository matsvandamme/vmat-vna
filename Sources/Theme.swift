// VMAT look: brand colours (light and dark variants) and the logo.

import AppKit
import SwiftUI

enum Brand {
    /// VMAT blue, from the logo. Only for the logo: as text it's below the 4.5:1 contrast minimum.
    static let blue = Color(rgb: 0x4069FF)
    /// VMAT blue for controls, text and the S11 trace: darker in Light and lighter in Dark so it
    /// meets 4.5:1 (5.9:1 on white, 6.4:1 or more on the dark backgrounds).
    static let accent = Color.dynamic(light: 0x2F55E6, dark: 0x7C9BFF)
    /// Logo wordmark and readout digits: near-black in light mode, near-white in dark.
    static let ink = Color.dynamic(light: 0x0A0A0A, dark: 0xF2F4F8)
    /// Window background behind the front panel, and the readout cards on it.
    static let canvas = Color.dynamic(light: 0xF3F5FA, dark: 0x0F1116)
    static let card = Color.dynamic(light: 0xFFFFFF, dark: 0x1A1D25)
    // The other two traces, the same red and amber as the KA3005P app's current and power.
    // Darker in Light so lines and text keep at least 3:1 (graphics) or 4.5:1 (text).
    static let swr = Color.dynamic(light: 0xD8362F, dark: 0xF0504A)
    static let gain = Color.dynamic(light: 0xB86E00, dark: 0xF2A23A)
    /// Chart grid lines.
    static let grid = Color.dynamic(light: 0xC9CED9, dark: 0x3A3F4B)

    // The Smith chart's layers, in the colours of a printed Smith chart: resistance red,
    // reactance green, admittance violet. Lines are soft so the trace stays in front; the text
    // versions are darker in Light and lighter in Dark for 4.5:1.
    static let smithR = Color.dynamic(light: 0xE8B0AA, dark: 0x6A3C38)
    static let smithRText = Color.dynamic(light: 0xA9443B, dark: 0xEC9C94)
    static let smithX = Color.dynamic(light: 0x9CCDB8, dark: 0x2F5A4A)
    static let smithXText = Color.dynamic(light: 0x23704F, dark: 0x7ED0AE)
    static let smithG = Color.dynamic(light: 0xC2B4E6, dark: 0x4A4170)
    static let smithGText = Color.dynamic(light: 0x5F4AAE, dark: 0xBBAEF2)
    static let smithQ = Color.dynamic(light: 0xD9C08A, dark: 0x6B5A2E)
    static let smithQText = Color.dynamic(light: 0x8A6A12, dark: 0xE0C36E)
    /// The inductive (upper) and capacitive (lower) halves, barely tinted: warm and cool.
    static let inductiveTint = Color.dynamic(light: 0xFFF6EC, dark: 0x221F1B)
    static let capacitiveTint = Color.dynamic(light: 0xEFF4FF, dark: 0x1A1F2B)
}

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

// MARK: - Logo

/// The VMAT logo, drawn from the paths in vmat-logo.svg so it stays sharp at any size.
enum VMATLogo {
    /// The mark: four triangles in a 64 × 64 grid, rounded by a 3-unit round-joined stroke.
    static let mark = SVGPath("M1.5 1.5H29.5V29.5Z M34.5 1.5H62.5V29.5Z M1.5 34.5H29.5V62.5Z M34.5 34.5H62.5V62.5Z")
    static let markBounds = CGRect(x: 0, y: 0, width: 64, height: 64)
    /// The "VMAT" wordmark.
    static let wordmark = SVGPath("""
        M28.125,397.135 L0.000,327.967 L17.111,327.967 L36.609,378.611 L56.004,327.967 L72.312,327.967 L44.562,397.135 Z \
        M87.812,397.135 L87.138,396.213 L87.138,327.967 L101.522,327.967 L102.628,327.967 L125.711,363.250 \
        L149.122,327.967 L163.593,327.967 L163.593,397.135 L148.756,397.135 L148.756,354.583 L131.616,380.006 \
        L120.609,379.922 L119.360,379.922 L102.324,354.562 L102.324,397.135 Z M178.625,397.135 L178.125,397.135 \
        L204.349,327.967 L222.594,327.967 L248.875,397.135 L232.801,397.135 L227.234,384.628 L199.438,384.628 \
        L198.141,385.578 L193.444,397.135 Z M282.062,397.135 L281.124,396.474 L281.124,341.250 L258.255,341.250 \
        L258.255,327.967 L320.000,327.967 L320.000,341.249 L296.875,341.249 L296.875,397.135 Z \
        M222.897,371.648 L222.897,370.188 L213.281,344.250 L203.362,371.648 Z
        """)
    static let wordmarkBounds = CGRect(x: 0, y: 327.967, width: 320, height: 69.168)
}

/// An absolute-coordinate SVG path (M, L, H, V, Z: all the logo uses).
struct SVGPath {
    let path: Path

    init(_ d: String) {
        var p = Path()
        var cmd: Character = "M"
        var nums: [CGFloat] = []
        var current = CGPoint.zero
        func flush() {
            switch cmd {
            case "M", "L":
                var i = 0
                while i + 1 < nums.count {
                    current = CGPoint(x: nums[i], y: nums[i + 1])
                    if cmd == "M" && i == 0 { p.move(to: current) } else { p.addLine(to: current) }
                    i += 2
                }
            case "H": for x in nums { current.x = x; p.addLine(to: current) }
            case "V": for y in nums { current.y = y; p.addLine(to: current) }
            case "Z": p.closeSubpath()
            default: break
            }
            nums = []
        }
        var token = ""
        func endNumber() {
            if let v = Double(token) { nums.append(CGFloat(v)) }
            token = ""
        }
        for ch in d {
            if "MLHVZ".contains(ch) {
                endNumber()
                flush()
                cmd = ch
                if ch == "Z" {
                    flush()
                    cmd = " "  // closed: don't close again at the next command
                }
            } else if ch == " " || ch == "," || ch == "\n" {
                endNumber()
            } else {
                token.append(ch)
            }
        }
        endNumber()
        flush()
        path = p
    }
}

/// Scales an SVGPath from its own coordinate box into the frame, keeping its proportions.
struct SVGShape: Shape {
    let svg: SVGPath
    let bounds: CGRect

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width / bounds.width, rect.height / bounds.height)
        let t = CGAffineTransform(translationX: rect.midX - bounds.midX * s, y: rect.midY - bounds.midY * s)
            .scaledBy(x: s, y: s)
        return svg.path.applying(t)
    }
}

/// Mark and wordmark side by side, for the window header.
struct VMATLockup: View {
    var height: CGFloat = 22

    var body: some View {
        HStack(spacing: height * 0.35) {
            // Fill plus a round-joined stroke gives the logo's rounded triangle corners.
            let mark = SVGShape(svg: VMATLogo.mark, bounds: VMATLogo.markBounds)
            ZStack {
                mark.fill(Brand.blue)
                mark.stroke(Brand.blue, style: StrokeStyle(lineWidth: height * 3 / 64, lineJoin: .round))
            }
            .frame(width: height, height: height)
            SVGShape(svg: VMATLogo.wordmark, bounds: VMATLogo.wordmarkBounds)
                .fill(Brand.ink)
                .frame(width: height * 0.55 * 320 / 69.168, height: height * 0.55)
        }
        .accessibilityElement()
        .accessibilityLabel("VMAT")
    }
}

// MARK: - Glass look

/// The glass look: Apple's Liquid Glass on buttons, readouts and the labels over the charts,
/// laid out by the rules of liquidglass.onemorethink.dev (glass on controls only, 8 pt between
/// controls, 12 between rows, 16 inside a pane). Switched off, or before macOS 26, cards and
/// buttons are drawn plainly. Views that change with it observe `Look.shared`, so the switch
/// redraws only them.
final class Look: ObservableObject {
    static let shared = Look()

    /// Liquid Glass exists from macOS 26.
    static var available: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// The Settings switch. On unless turned off.
    @Published var preferred: Bool { didSet { Prefs.store.set(preferred, forKey: "glassLook") } }

    var glass: Bool { preferred && Self.available }

    private init() {
        // VMATVNA_GLASS=0 starts without it, whatever the setting (pictures of the window can't show glass).
        preferred = ProcessInfo.processInfo.environment["VMATVNA_GLASS"] == "0"
            ? false : Prefs.store.object(forKey: "glassLook") as? Bool ?? true
    }
}

extension View {
    /// A Liquid Glass background in `shape` when `on`, else what `otherwise` gives (the 3.2 look).
    @ViewBuilder
    func glass<S: Shape, F: View>(_ on: Bool, in shape: S, tint: Color? = nil,
                                  otherwise: (Self) -> F) -> some View {
        if on, #available(macOS 26, *) {
            glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            otherwise(self)
        }
    }

    /// A glass button when `on`; else the button keeps the style it had.
    @ViewBuilder
    func glassButton(_ on: Bool, prominent: Bool = false) -> some View {
        if on, #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                // Plain glass: under the window's accent tint, .glass fills every button with it.
                buttonStyle(.glass).tint(nil)
            }
        } else {
            self
        }
    }
}

/// Glass shapes closer than `spacing` blend into one body, as a row of buttons should; without
/// the glass look, just the content.
struct GlassGroup<Content: View>: View {
    let on: Bool
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if on, #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}
