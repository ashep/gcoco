// Draws the app icon: a plywood sheet with nested parts outlined in the
// app's toolpath colours. Writes Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift
//
// Needs only the Command Line Tools (CoreGraphics, iconutil).
import AppKit

let size: CGFloat = 1024

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func draw(in ctx: CGContext) {
    // macOS icon grid: an 824 pt rounded square centred on a 1024 canvas.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0.12, 0.16, 0.24))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: nil,
                        colors: [color(0.20, 0.27, 0.38), color(0.09, 0.12, 0.19)] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    // The sheet of plywood.
    let sheet = CGRect(x: 190, y: 215, width: 644, height: 594)
    let sheetPath = CGPath(roundedRect: sheet, cornerWidth: 26, cornerHeight: 26, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0, 0, 0, 0.45))
    ctx.addPath(sheetPath)
    ctx.setFillColor(color(0.89, 0.77, 0.57))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(sheetPath)
    ctx.clip()
    let wood = CGGradient(colorsSpace: nil,
                          colors: [color(0.95, 0.85, 0.66), color(0.85, 0.71, 0.50)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(wood, start: CGPoint(x: sheet.minX, y: sheet.maxY),
                           end: CGPoint(x: sheet.maxX, y: sheet.minY), options: [])
    // Grain: gentle waves across the sheet.
    ctx.setStrokeColor(color(0.62, 0.46, 0.27, 0.16))
    ctx.setLineWidth(5)
    var y = sheet.minY + 18
    var k = 0.0
    while y < sheet.maxY {
        ctx.move(to: CGPoint(x: sheet.minX, y: y))
        var x = sheet.minX
        while x <= sheet.maxX {
            ctx.addLine(to: CGPoint(x: x, y: y + 7 * sin(x / 70 + k)))
            x += 8
        }
        y += 34
        k += 1.3
    }
    ctx.strokePath()
    ctx.restoreGState()

    // Nested parts, drawn as cut paths in the app's palette.
    let blue = color(0.16, 0.47, 0.85)
    let orange = color(0.90, 0.49, 0.13)
    let green = color(0.20, 0.63, 0.36)
    let purple = color(0.58, 0.36, 0.80)
    ctx.setLineWidth(24)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)

    func part(_ path: CGPath, _ stroke: CGColor) {
        ctx.addPath(path)
        ctx.setFillColor(stroke.copy(alpha: 0.16)!)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(stroke)
        ctx.strokePath()
    }
    func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    let pad: CGFloat = 54, gap: CGFloat = 40
    let left = sheet.minX + pad, top = sheet.maxY - pad, bottom = sheet.minY + pad, right = sheet.maxX - pad

    // A wide panel along the top, with two mounting holes.
    let panel = CGRect(x: left, y: top - 200, width: right - left, height: 200)
    part(rounded(panel, 22), blue)
    for cx in [panel.minX + 62, panel.maxX - 62] {
        ctx.addEllipse(in: CGRect(x: cx - 24, y: panel.midY - 24, width: 48, height: 48))
        ctx.setStrokeColor(blue)
        ctx.strokePath()
    }

    // A tall side piece bottom left.
    let side = CGRect(x: left, y: bottom, width: 200, height: panel.minY - gap - bottom)
    part(rounded(side, 22), orange)

    // An L-shaped bracket.
    let lx = side.maxX + gap, ly = bottom
    let lw = right - lx, lh = panel.minY - gap - bottom
    let l = CGMutablePath()
    l.move(to: CGPoint(x: lx, y: ly))
    l.addLine(to: CGPoint(x: lx + lw, y: ly))
    l.addLine(to: CGPoint(x: lx + lw, y: ly + 96))
    l.addLine(to: CGPoint(x: lx + 104, y: ly + 96))
    l.addLine(to: CGPoint(x: lx + 104, y: ly + lh))
    l.addLine(to: CGPoint(x: lx, y: ly + lh))
    l.closeSubpath()
    part(l, green)

    // A round part tucked into the bracket's corner.
    let d: CGFloat = min(lw - 104 - gap, lh - 96 - gap)
    part(CGPath(ellipseIn: CGRect(x: lx + lw - d, y: ly + lh - d, width: d, height: d), transform: nil), purple)

    ctx.restoreGState()
}

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.scaleBy(x: CGFloat(px) / size, y: CGFloat(px) / size)
    draw(in: ctx)
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let resources = root.appendingPathComponent("Resources")
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
if CommandLine.arguments.count > 1 {
    // Also write a 1024 px preview, e.g. `swift scripts/make-icon.swift /tmp/icon.png`.
    try png(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
print("Wrote Resources/AppIcon.icns")
