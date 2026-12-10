// Renders the app icon (a white Smith chart on a VMAT-blue rounded square)
// into an .iconset folder. Usage: make_icon <output.iconset>
//
// The chart is drawn from paths rather than taken from an SF Symbol, so it renders
// the same in a headless build.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [CGFloat(hex >> 16 & 0xFF) / 255, CGFloat(hex >> 8 & 0xFF) / 255,
                                           CGFloat(hex & 0xFF) / 255, alpha])!
}

func render(_ px: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // macOS icon grid: 824 pt body centred on a 1024 canvas.
    let body = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.3))
    ctx.addPath(body)
    ctx.setFillColor(color(0x2443C9))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: sRGB, colors: [color(0x5C80FF), color(0x2443C9)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // A small Smith chart: the unit circle, the 50 ohm circle, the real axis and the two
    // unit-reactance arcs, in white strokes.
    let centre = CGPoint(x: 512, y: 512), radius: CGFloat = 270
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0x0B1A66, 0.45))
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineCap(.round)
    ctx.setLineWidth(34)
    ctx.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
    ctx.strokePath()
    // Everything else stays inside the unit circle.
    ctx.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
    ctx.clip()
    ctx.setLineWidth(24)
    ctx.move(to: CGPoint(x: centre.x - radius, y: centre.y))
    ctx.addLine(to: CGPoint(x: centre.x + radius, y: centre.y))
    // Resistance 1: centre halfway to the right edge, half the radius.
    ctx.addEllipse(in: CGRect(x: centre.x, y: centre.y - radius / 2, width: radius, height: radius))
    // Reactance +1 and -1: centres straight above and below the right edge, the full radius.
    for sign: CGFloat in [1, -1] {
        ctx.addEllipse(in: CGRect(x: centre.x, y: centre.y + sign * radius - radius, width: 2 * radius, height: 2 * radius))
    }
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, render(base * scale), nil)
        CGImageDestinationFinalize(dest)
    }
}
