// make-icon.swift — draws the SShailer app icon and builds App.icns (no artwork file needed).
//
//   swift scripts/make-icon.swift <App.icns>
//
// The tile follows the macOS icon grid: an 824 pt squircle on a 1024 canvas. The squircle is a
// superellipse (n = 5), a close match for the system's continuous-corner shape. The drawing is a
// navy-to-charcoal gradient, an amber glow and the terminal prompt ">_" as two stroked paths.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 2 else {
    FileHandle.standardError.write("usage: swift scripts/make-icon.swift <App.icns>\n".data(using: .utf8)!)
    exit(1)
}
let canvas: CGFloat = 1024
let side: CGFloat = 824
let tile = CGRect(x: (canvas - side) / 2, y: (canvas - side) / 2, width: side, height: side)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

/// Points given as fractions of the tile, y measured from the top.
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: tile.minX + x * side, y: tile.maxY - y * side)
}

/// Superellipse |x|^n + |y|^n = 1 around the tile's center.
func squircle() -> CGPath {
    let path = CGMutablePath()
    let n = 5.0, steps = 360, half = Double(side) / 2
    for i in 0...steps {
        let t = Double(i) / Double(steps) * 2 * Double.pi
        let c = cos(t), s = sin(t)
        let vertex = CGPoint(x: tile.midX + half * pow(abs(c), 2 / n) * (c < 0 ? -1 : 1),
                             y: tile.midY + half * pow(abs(s), 2 / n) * (s < 0 ? -1 : 1))
        if i == 0 { path.move(to: vertex) } else { path.addLine(to: vertex) }
    }
    path.closeSubpath()
    return path
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: colors as CFArray,
               locations: colors.indices.map { CGFloat($0) / CGFloat(colors.count - 1) })!
}

/// Background: navy at the top left, charcoal at the bottom right, an amber glow behind the glyph.
/// Drawn at 1/8 resolution and scaled up: CoreGraphics dithers gradients, and the dither noise does not
/// compress, so a full-resolution gradient costs about 700 KB per icon size in the 12 MB budget.
func drawBackground() -> CGImage? {
    let factor: CGFloat = 8
    let pixels = Int(canvas / factor)
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.scaleBy(x: 1 / factor, y: 1 / factor)
    context.drawLinearGradient(gradient([CGColor(red: 0.15, green: 0.21, blue: 0.35, alpha: 1),
                                         CGColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)]),
                               start: point(0, 0), end: point(1, 1), options: [])
    // Opaque colours throughout (a screen blend instead of an alpha glow).
    context.setBlendMode(.screen)
    context.drawRadialGradient(gradient([CGColor(red: 0.42, green: 0.26, blue: 0.08, alpha: 1),
                                         CGColor(red: 0, green: 0, blue: 0, alpha: 1)]),
                               startCenter: point(0.51, 0.55), startRadius: 0, endCenter: point(0.51, 0.55),
                               endRadius: side * 0.5, options: [])
    return context.makeImage()
}

func draw(in context: CGContext) {
    context.saveGState()
    context.addPath(squircle())
    context.clip()
    if let backdrop = drawBackground() {
        context.interpolationQuality = .high
        context.draw(backdrop, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))
    }

    // The prompt: ">" and "_", stroked with round caps and filled with an amber gradient.
    let glyph = CGMutablePath()
    glyph.move(to: point(0.27, 0.30))
    glyph.addLine(to: point(0.49, 0.51))
    glyph.addLine(to: point(0.27, 0.72))
    glyph.move(to: point(0.57, 0.72))
    glyph.addLine(to: point(0.75, 0.72))
    context.saveGState()
    context.addPath(glyph)
    context.setLineWidth(side * 0.105)
    context.setLineJoin(.round)
    context.setLineCap(.round)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(gradient([CGColor(red: 1, green: 0.76, blue: 0.33, alpha: 1),
                                         CGColor(red: 0.94, green: 0.50, blue: 0.10, alpha: 1)]),
                               start: point(0, 0.25), end: point(0, 0.78), options: [])
    context.restoreGState()
    context.restoreGState()
}

func render(_ pixels: Int) -> CGImage? {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    context.interpolationQuality = .high
    draw(in: context)
    return context.makeImage()
}

func write(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot write \(url.path)"])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "cannot encode \(url.path)"])
    }
}

// iconutil needs exactly these files (points, then the @2x variants).
let entries: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
let output = URL(fileURLWithPath: args[1])
let iconset = output.deletingPathExtension().appendingPathExtension("iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for entry in entries {
    guard let image = render(entry.pixels) else {
        FileHandle.standardError.write("cannot render \(entry.name)\n".data(using: .utf8)!)
        exit(1)
    }
    try write(image, to: iconset.appendingPathComponent("\(entry.name).png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(iconutil.terminationStatus) }
try? FileManager.default.removeItem(at: iconset)
print("wrote \(output.path)")
