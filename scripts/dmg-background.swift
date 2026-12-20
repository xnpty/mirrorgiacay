// Copyright © 2026 xnpty
// Produce a point-matched backdrop for the two real installer icons.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let version = CommandLine.arguments[2]
let width = 680, height = 408

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func render(_ scale: Int) throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
        pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    let cg = graphics.cgContext
    cg.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    let canvas = CGRect(x: 0, y: 0, width: width, height: height)
    NSGradient(colors: [color(0xe8f8ff), color(0xf4f6ff), color(0xe7e4ff)])!
        .draw(in: canvas, angle: -45)
    for (x, y, r, rgb) in [(30, 393, 290, 0x69caff), (672, 12, 320, 0x9f8fff),
                            (490, 390, 290, 0xffffff), (177, 0, 290, 0xffffff)] {
        NSGradient(colors: [color(rgb, 0.30), color(rgb, 0)])!.draw(
            fromCenter: CGPoint(x: x, y: y), radius: 0,
            toCenter: CGPoint(x: x, y: y), radius: CGFloat(r), options: [])
    }
    func text(_ string: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight, tint: Int) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color(tint)
        ]
        let dim = string.size(withAttributes: attrs)
        string.draw(at: CGPoint(x: ((CGFloat(width) - dim.width) * 0.5).rounded(),
                                y: (CGFloat(height) - top - dim.height).rounded()), withAttributes: attrs)
    }
    text("Copyright © 2026 xnpty", top: 19, size: 12, weight: .medium, tint: 0x535b83)
    text("mirrorgiacay", top: 42, size: 32, weight: .bold, tint: 0x152047)
    text("Drag mirrorgiacay to Applications to install.", top: 91,
         size: 15, weight: .regular, tint: 0x303b60)

    // Coordinates in the disk layout are measured down from the top edge.
    let center = CGFloat(height - 210)
    let arrow = NSBezierPath()
    arrow.move(to: CGPoint(x: 291, y: center))
    arrow.line(to: CGPoint(x: 389, y: center))
    arrow.move(to: CGPoint(x: 370, y: center + 19))
    arrow.line(to: CGPoint(x: 389, y: center))
    arrow.line(to: CGPoint(x: 370, y: center - 19))
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 6
    color(0x5360c1).setStroke()
    arrow.stroke()
    color(0x6573ad, 0.20).setFill()
    NSBezierPath(rect: CGRect(x: 80, y: 69, width: 520, height: 1)).fill()
    text("Version \(version)    ·    macOS 13+    ·    Intel and Apple silicon", top: 358,
         size: 13, weight: .medium, tint: 0x444f77)
    graphics.flushGraphics()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}
try render(1)
try render(2)
