// Renders Proxica's app icon into an asset catalog app icon set.
// Usage: swift scripts/make-icon.swift <output .appiconset dir>
//
// Artwork: the Proxica logo from proxica.ai (app-icon.svg): a graphite
// plate, a soft blue glow, and a tapered blue beam arcing like a horizon.
// Refinement "A · Brighter" (Proxica design canvas, Icon refinement page):
// beam 1.7x thicker, brighter blue with a light center, stronger glow.
// Adapted to the macOS icon grid (824 pt plate inset in a 1024 canvas, with
// the standard drop shadow). Small sizes thicken the beam so it stays
// visible; at 16 px the original 10-unit beam would be a third of a pixel.

import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Proxica/Assets/Proxica.xcassets/Proxica.appiconset")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

// Beam contour from app-icon.svg (512 viewBox): 81 points along the top
// edge left to right, then 81 along the bottom edge right to left.
let beamPath = """
M 71.9 289.8 L 76.4 287.2 L 80.9 284.6 L 85.5 282.1 L 90 279.6 L 94.5 277.3 L 99 274.9 L 103.6 272.7 L 108.1 270.5 L 112.7 268.3 L 117.2 266.2 L 121.8 264.2 L 126.4 262.3 L 130.9 260.4 L 135.5 258.6 L 140.1 256.8 L 144.7 255.1 L 149.3 253.5 L 153.8 251.9 L 158.5 250.5 L 163.1 249 L 167.7 247.7 L 172.3 246.4 L 176.9 245.2 L 181.5 244 L 186.2 242.9 L 190.8 241.9 L 195.4 241 L 200.1 240.1 L 204.7 239.3 L 209.4 238.5 L 214 237.9 L 218.7 237.3 L 223.3 236.7 L 228 236.3 L 232.7 235.9 L 237.3 235.6 L 242 235.3 L 246.7 235.1 L 251.3 235 L 256 235 L 260.7 235 L 265.3 235.1 L 270 235.3 L 274.7 235.6 L 279.3 235.9 L 284 236.3 L 288.7 236.7 L 293.3 237.3 L 298 237.9 L 302.6 238.5 L 307.3 239.3 L 311.9 240.1 L 316.6 241 L 321.2 241.9 L 325.8 242.9 L 330.5 244 L 335.1 245.2 L 339.7 246.4 L 344.3 247.7 L 348.9 249 L 353.5 250.5 L 358.2 251.9 L 362.7 253.5 L 367.3 255.1 L 371.9 256.8 L 376.5 258.6 L 381.1 260.4 L 385.6 262.3 L 390.2 264.2 L 394.8 266.2 L 399.3 268.3 L 403.9 270.5 L 408.4 272.7 L 413 274.9 L 417.5 277.3 L 422 279.6 L 426.5 282.1 L 431.1 284.6 L 435.6 287.2 L 440.1 289.8 L 439.9 290.2 L 435.2 287.9 L 430.5 285.6 L 425.9 283.5 L 421.2 281.4 L 416.5 279.3 L 411.8 277.3 L 407.2 275.4 L 402.5 273.5 L 397.9 271.7 L 393.2 270 L 388.6 268.3 L 384 266.7 L 379.3 265.2 L 374.7 263.7 L 370.1 262.2 L 365.5 260.9 L 360.9 259.6 L 356.2 258.3 L 351.7 257.1 L 347.1 256 L 342.5 254.9 L 337.9 253.9 L 333.3 252.9 L 328.7 252 L 324.2 251.1 L 319.6 250.3 L 315 249.6 L 310.5 248.9 L 305.9 248.3 L 301.4 247.7 L 296.8 247.2 L 292.3 246.7 L 287.7 246.3 L 283.2 246 L 278.7 245.7 L 274.1 245.4 L 269.6 245.2 L 265.1 245.1 L 260.5 245 L 256 245 L 251.5 245 L 246.9 245.1 L 242.4 245.2 L 237.9 245.4 L 233.3 245.7 L 228.8 246 L 224.3 246.3 L 219.7 246.7 L 215.2 247.2 L 210.6 247.7 L 206.1 248.3 L 201.5 248.9 L 197 249.6 L 192.4 250.3 L 187.8 251.1 L 183.3 252 L 178.7 252.9 L 174.1 253.9 L 169.5 254.9 L 164.9 256 L 160.3 257.1 L 155.8 258.3 L 151.1 259.6 L 146.5 260.9 L 141.9 262.2 L 137.3 263.7 L 132.7 265.2 L 128 266.7 L 123.4 268.3 L 118.8 270 L 114.1 271.7 L 109.5 273.5 L 104.8 275.4 L 100.2 277.3 L 95.5 279.3 L 90.8 281.4 L 86.1 283.5 L 81.5 285.6 L 76.8 287.9 L 72.1 290.2 Z
"""

let numbers = beamPath.split(whereSeparator: { " MLZ\n".contains($0) }).compactMap { Double($0) }
precondition(numbers.count == 324, "expected 162 points, got \(numbers.count / 2)")
let points = stride(from: 0, to: numbers.count, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
let top = Array(points[0..<81])
let bottom = Array(points[81..<162].reversed())

// Guard against a mistyped digit: both edges must be smooth curves.
for edge in [top, bottom] {
    for i in 1..<(edge.count - 1) {
        let bend = edge[i - 1].y - 2 * edge[i].y + edge[i + 1].y
        precondition(abs(bend) < 0.6, "beam contour not smooth at point \(i): \(edge[i])")
    }
}

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

/// Beam thickness relative to the site logo.
let baseBeamScale: CGFloat = 1.7

/// Beam thickness multiplier per rendered pixel size: the design's 1.7x,
/// or more at small sizes where a thin beam would disappear.
func beamScale(_ px: Int) -> CGFloat {
    let small: CGFloat
    switch px {
    case ...16: small = 3.2
    case ...32: small = 2.2
    default: small = 1
    }
    return max(baseBeamScale, small)
}

let beamBlue: UInt32 = 0x2A9DFF
let beamCenter: UInt32 = 0x6CC6FF

func render(size px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // SVG coordinates (y down) inside the 1024 canvas.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: s / 1024, y: -s / 1024)

    // Plate on the macOS grid, with the standard soft shadow.
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(platePath)
    ctx.setFillColor(color(0x1E1E21))
    ctx.fillPath()
    ctx.restoreGState()

    // Artwork from the 512 viewBox mapped onto the plate.
    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.clip()
    ctx.translateBy(x: 100, y: 100)
    ctx.scaleBy(x: 824 / 512, y: 824 / 512)

    // Background glow: ellipse rx 210, ry 115; gradient radius 45% of its
    // 420 x 230 box, i.e. 189 x 103.5.
    ctx.saveGState()
    ctx.translateBy(x: 256, y: 256)
    ctx.scaleBy(x: 1, y: 115.0 / 210.0)
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(beamBlue, 0.24), color(beamBlue, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 189,
                           options: [])
    ctx.restoreGState()

    // Beam, thickened for small sizes around its center line.
    let k = beamScale(px)
    let beam = CGMutablePath()
    var upper: [CGPoint] = [], lower: [CGPoint] = []
    for (t, b) in zip(top, bottom) {
        let mid = (t.y + b.y) / 2, half = (b.y - t.y) / 2 * k
        upper.append(CGPoint(x: t.x, y: mid - half))
        lower.append(CGPoint(x: b.x, y: mid + half))
    }
    beam.addLines(between: upper + lower.reversed())
    beam.closeSubpath()
    ctx.addPath(beam)
    ctx.clip()
    let beamGradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [color(beamBlue, 0.3), color(beamBlue, 0.95), color(beamCenter, 1),
                                           color(beamBlue, 0.95), color(beamBlue, 0.3)] as CFArray,
                                  locations: [0, 0.3, 0.5, 0.7, 1])!
    // SVG gradient spans the path's bounding box horizontally.
    ctx.drawLinearGradient(beamGradient, start: CGPoint(x: 71.9, y: 0), end: CGPoint(x: 440.1, y: 0), options: [])
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let slots: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for (pt, scale) in slots {
    let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
    try render(size: pt * scale).write(to: outDir.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: outDir.appendingPathComponent("Contents.json"))
print("wrote \(slots.count) icon sizes to \(outDir.path)")
