// Copyright © 2026 xnpty
// Draw the two phones from our welcome illustration at every macOS icon size.
// Run from the repository root with swift tools/generate-icon.swift.
import AppKit
import Foundation

private func ink(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

private func gradient(_ path: NSBezierPath, _ colors: [NSColor], _ angle: CGFloat = -90) {
    NSGradient(colors: colors)!.draw(in: path, angle: angle)
}

private func outline(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
    color.setStroke()
    path.lineWidth = width
    path.stroke()
}

private func shaded(_ path: NSBezierPath, color: NSColor, blur: CGFloat, lift: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = CGSize(width: 0, height: -lift)
    shadow.set()
    color.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
}

private func render(_ side: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let scale = CGFloat(side) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let box = CGRect(x: 101, y: 101, width: 822, height: 822)
    let base = NSBezierPath(roundedRect: box, xRadius: 194, yRadius: 194)
    shaded(base, color: ink(0x141545, 0.36), blur: 24 * scale, lift: 12 * scale)
    gradient(base, [ink(0x90e2ff), ink(0x678ffc), ink(0x7962ed)], -79)
    outline(base, ink(0x4a508b, 0.26), 5)
    let rim = NSBezierPath(roundedRect: box.insetBy(dx: 7, dy: 7), xRadius: 187, yRadius: 187)
    outline(rim, ink(0xffffff, 0.34), 8)
    let back = NSBezierPath(roundedRect: CGRect(x: 308, y: 308, width: 268, height: 504),
                            xRadius: 55, yRadius: 55)
    shaded(back, color: ink(0x22265e, 0.3), blur: 16 * scale, lift: 10 * scale)
    gradient(back, [ink(0x15223c), ink(0x303064), ink(0x5148ac)])
    outline(back, ink(0xe2edff, 0.42), 6)
    let front = NSBezierPath(roundedRect: CGRect(x: 448, y: 206, width: 268, height: 504),
                             xRadius: 55, yRadius: 55)
    shaded(front, color: ink(0x2c207c, 0.48), blur: 42 * scale, lift: 12 * scale)
    gradient(front, [ink(0xffffff), ink(0xe7edff), ink(0xc3bafa)], -70)
    outline(front, ink(0xffffff, 0.88), 8)
    if side >= 32 {
        let dotSize: CGFloat = 55
        for row in 0..<3 {
            for col in 0..<(row < 2 ? 3 : 2) {
                let rect = CGRect(x: 481 + col * 73, y: 614 - row * 74, width: Int(dotSize), height: Int(dotSize))
                ink(0x504c8e, 0.28 - 0.04 * CGFloat(row)).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 13, yRadius: 13).fill()
            }
        }
        for i in 0..<3 {
            ink(0x4e4a98, 0.34).setFill()
            NSBezierPath(roundedRect: CGRect(x: 481 + i * 73, y: 240, width: 55, height: 55),
                         xRadius: 13, yRadius: 13).fill()
        }
    }
    context.flushGraphics()
    return bitmap.representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: "mirrorgiacay/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = "icon_\(size)x\(size)\(factor == 2 ? "@2x" : "").png"
        try render(size * factor).write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
