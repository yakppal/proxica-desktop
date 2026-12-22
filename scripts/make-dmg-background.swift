// Renders the DMG window background (design "A · Quiet light" on the
// Proxica design canvas) at 1x and 2x.
//
//   swift scripts/make-dmg-background.swift <out-dir> <version>
//
// Writes background.png (680x412) and background@2x.png (1360x824).
// Finder draws the two icons and their labels on top; their centers are
// fixed by package-dmg.sh at (186, 182) and (494, 182) in this image's
// coordinates, so the arrow and text here are laid out around them.

import AppKit

let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : ".")
let version = args.count > 2 ? args[2] : "0.1"
let size = NSSize(width: 680, height: 412)

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

func render(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Flipped drawing: y grows downward like the design.
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)

    color(0xFBFBFA).setFill()
    NSRect(origin: .zero, size: size).fill()

    func text(_ s: String, y: CGFloat, font: NSFont, color c: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: c, .paragraphStyle: style]
        let str = NSAttributedString(string: s, attributes: attrs)
        let h = str.size().height
        NSGraphicsContext.saveGraphicsState()
        // Text draws unflipped; flip locally around the baseline box.
        let t = NSAffineTransform()
        t.translateX(by: 0, yBy: y + h)
        t.scaleX(by: 1, yBy: -1)
        t.concat()
        str.draw(in: NSRect(x: 0, y: 0, width: size.width, height: h))
        NSGraphicsContext.restoreGraphicsState()
    }

    text("Install Proxica", y: 44, font: .systemFont(ofSize: 22, weight: .semibold), color: color(0x1F2329))

    // Dotted arrow between the icons (icon edges at x≈250 and x≈430).
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 261, y: 182))
    arrow.line(to: NSPoint(x: 405, y: 182))
    arrow.lineWidth = 3
    arrow.lineCapStyle = .round
    arrow.setLineDash([0.01, 11], count: 2, phase: 0)
    color(0xB3B9C4).setStroke()
    arrow.stroke()

    let head = NSBezierPath()
    head.move(to: NSPoint(x: 401, y: 172))
    head.line(to: NSPoint(x: 417, y: 182))
    head.line(to: NSPoint(x: 401, y: 192))
    head.lineWidth = 3
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.stroke()

    text("Drag Proxica onto the Applications folder", y: 312, font: .systemFont(ofSize: 14), color: color(0x6B7280))
    text("Version \(version) · macOS 13 or later", y: 380, font: .systemFont(ofSize: 11), color: color(0xA3A9B3))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try render(scale: 1).write(to: outDir.appendingPathComponent("background.png"))
try render(scale: 2).write(to: outDir.appendingPathComponent("background@2x.png"))
print("wrote background.png and background@2x.png to \(outDir.path)")
