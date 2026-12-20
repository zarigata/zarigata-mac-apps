// Renders assets/AppIcon.icns: Mac node, three brass packet ticks, drive node,
// on the app's warm graphite. Run: swift scripts/make-icon.swift
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024 // design on a 1024 grid

    // Squircle tile per the macOS icon grid (824 pt tile, 100 pt margin).
    let tile = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s),
                            xRadius: 185 * s, yRadius: 185 * s)
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    NSGradient(starting: rgb(0x2B2927), ending: rgb(0x1B1A18))!.draw(in: tile, angle: -90)
    NSShadow().set()
    rgb(0xFFFFFF, 0.08).setStroke(); tile.lineWidth = 3 * s; tile.stroke()

    // Two nodes, inset boxes with hairlines, like the in-app LinkIndicator.
    func node(x: CGFloat, symbol: String) {
        let box = NSBezierPath(roundedRect: NSRect(x: x * s, y: 402 * s, width: 220 * s, height: 220 * s),
                               xRadius: 48 * s, yRadius: 48 * s)
        rgb(0x171614).setFill(); box.fill()
        rgb(0xFFFFFF, 0.14).setStroke(); box.lineWidth = 4 * s; box.stroke()
        let cfg = NSImage.SymbolConfiguration(pointSize: 112 * s, weight: .regular)
            .applying(.init(paletteColors: [rgb(0xECEAE6)])).applying(.preferringMonochrome())
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
        img.draw(in: NSRect(x: (x + 110) * s - img.size.width / 2, y: 512 * s - img.size.height / 2,
                            width: img.size.width, height: img.size.height))
    }
    node(x: 176, symbol: "laptopcomputer")
    node(x: 628, symbol: "externaldrive")

    // Three brass packet ticks travelling right, fading in.
    for (i, alpha) in [0.35, 0.65, 1.0].enumerated() {
        rgb(0xC9A227, alpha).setFill()
        NSBezierPath(roundedRect: NSRect(x: (424 + CGFloat(i) * 62) * s, y: 500 * s, width: 44 * s, height: 24 * s),
                     xRadius: 8 * s, yRadius: 8 * s).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    try! render(pt).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
    try! render(pt * 2).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
}
let out = root.appendingPathComponent("assets/AppIcon.icns")
try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
precondition(p.terminationStatus == 0, "iconutil failed")
print("Wrote \(out.path)")
