import AppKit
import CoreImage
import CoreMedia

// The window's look: shaped like the phone, with a bar that shows on hover, a frosted-glass screen while it
// connects, and the picture sharpening in when it arrives.

// MARK: - The screen's corners

extension DeviceSpec {
    /// How round the screen's corners are, in the device's own points. Home-button models have square screens.
    var screenCornerRadius: CGFloat {
        let w = screenPoints.width
        switch kind {
        case .pad:
            // Home-button iPads (9.7, 10.2, 10.5-inch and the older Pros) have square screens; the rest are round.
            return [768, 810].contains(w) || (w == 834 && screenPoints.height == 1112) ? 0 : 18
        case .phone:
            switch cutout {
            case .none: return 0
            case .notch(let notch):
                if w == 375 { return notch == 226 || notch == 180 ? 44 : 39 }   // 12 and 13 mini; X, XS, 11 Pro
                if w == 414 { return notch == 230 ? 41.5 : 39 }                 // XR, 11; XS Max, 11 Pro Max
                return 47.33                                                    // 12 to 14, 16e
            case .island:
                return w >= 402 && w != 430 ? 62 : 55                           // 16 Pro and later; 14 Pro to 16
            }
        }
    }

    /// The corner radius of the window's phone, in Mac points, for a picture `short` points on its short side.
    /// Square-screen models (home-button SE, older iPads) report a 0 radius, so they fall to the floor.
    func windowCornerRadius(forShortSide short: CGFloat) -> CGFloat {
        let shortScreen = max(1, min(screenPoints.width, screenPoints.height))
        let scale = short / shortScreen
        // Floor for square-screen phones: a crisp, modern corner — the iPhone 15's screen-corner proportion,
        // about 5.6% of the LONG edge — not the old 12%-of-the-SHORT-edge floor, which on a wide home-button
        // body like the SE swelled into a fat lozenge. Round phones keep their own, larger, measured radius.
        let long = short * max(screenPoints.width, screenPoints.height) / shortScreen
        return max(screenCornerRadius * scale, long * 0.0556)
    }
}

// MARK: - The waiting screen's background

/// What's behind "Connecting to…": the iPhone's iOS version's default wallpaper, Light (iOS 18's blue, iOS 26's Sky,
/// iOS 27's Celosia), the way the system shows one while it connects. The version is the last one the phone
/// reported (newest until then).
///
/// Each built-in background uses an 8 x 16 grid of colours,
/// smoothed into a soft gradient. If the real image is on this Mac, in Application Support/mirrorgiacay/Wallpapers as
/// iOS18, iOS26 or iOS27 (.png, .jpg or .heic), that's shown instead.
enum PhoneWallpaper {
    static let versionKey = "lastProductVersion"

    struct Look {
        let image: CGImage
        /// Dark text reads better on it than white.
        let isLight: Bool
    }

    /// The look for the last-seen phone's iOS version.
    static func current() -> Look { look(iOSVersion: UserDefaults.standard.string(forKey: versionKey)) }

    static func look(iOSVersion: String?) -> Look {
        let major = iOSVersion.flatMap { Int($0.split(separator: ".").first ?? "") } ?? 26
        let version = major >= 27 ? 27 : major >= 26 ? 26 : 18
        lock.lock(); defer { lock.unlock() }
        if let look = made[version] { return look }
        let look = exact(version) ?? make(grids[version]!)
        made[version] = look
        return look
    }

    private static let lock = NSLock()
    private static var made: [Int: Look] = [:]

    /// Rows top to bottom, sRGB hex.
    private static let grids: [Int: [String]] = [
        27: [
            "7a5842 86644f 9f816e 9f897b 644d41 685042 917b6d ccc0b7",
            "785235 815b40 a27f66 bda697 745c4e 6c5040 a08879 dacfc7",
            "915f32 9c6d46 bd9b7d b5a091 694e3f 785847 b9a292 ddd5cd",
            "b47c44 c59b72 b59880 7b5c48 765440 a88873 d6c7bc 9f968e",
            "c39769 b68f6c 895b36 8f6748 b3937d d5c5b9 988b83 5b4c43",
            "c19f80 b18660 9e795b 967d6b 7a685b 635044 746054 a09186",
            "a88c74 7d5d41 694b34 6d523d 7f6755 a0897a c4b3a7 ded5ce",
            "8a6f5d a1806d aa8874 ac8d79 b69c89 c5b1a2 d3c6ba cec2b8",
            "826455 a37e6e af8a7b b39284 b59a8c b7a195 b8a69a a08f82",
            "71554a 886961 917571 99817d 9f8b85 a39188 98867b 998a7e",
            "5c4742 6c5657 776364 806c6c 897772 8c7d73 928379 b1a69c",
            "45393a 52444c 594c57 665a61 766b6b 897e78 8a7c71 c2bab1",
            "393137 3d3545 494256 615a6c 786f77 726460 92867e c5beb5",
            "2c2630 332e42 46415c 615e79 5d5763 6d656a a39b98 c6c0ba",
            "231f29 2c273c 3d3956 4f4f6d 4a4d5e 686b7b 9c9aa3 bbb6b9",
            "1e1a25 272336 332e47 3f3f5b 3f4559 4a576c 727d8f 979aa7",
        ],
        26: [
            "afd1d9 a3cad4 9ec8d2 4e7197 18305e 122850 071740 021034",
            "b9d8df afd2db a1cad5 4b73b5 2e549b 244788 193679 0c1e5c",
            "b3d5de afd3dc 9ec6d7 4f7ac7 4c77c5 436fbf 3057ab 1b3793",
            "b1d3dc b7d7df a8ccda 5f8bd6 5682d2 3967be 3562ba 2343a9",
            "b0ced7 bfd8df b9d4dc 6a95db 638fdb 4272cb 2f5fbc 2446b0",
            "b3cfd3 c2d6dc c9dae0 9cbbdf 6793df 5585d8 3a6bc9 284bb8",
            "b2e0d7 b3dbd6 bad6d6 b7cbd5 93b3df 719ce3 4a7ad1 2747b5",
            "aedfd6 b1e0d8 aeddd5 afd4ce bbcbd0 a8bdd5 5883d0 2b48b1",
            "a9dcd3 aaddd4 aedfd6 a8dcd1 b6d5ce d1d7d6 cbd4db 9db2d3",
            "a8dcd2 afdfd6 aaddd3 a8dcd2 9fd7cb bad3c9 d2dbe0 bed4e8",
            "bae3dc aeded6 b6e2da aaddd4 a1d9cf 92ccbf c1d4e2 bdd5ea",
            "b4e0da b6e2da b2e0d8 b3e1d8 a6dbd3 77bec2 9bbecc b4d2eb",
            "95d0cf a3d8d5 added9 a6dad6 85c7d2 65b4c7 79adc0 a4cbea",
            "73b8c2 74b9c1 81c0c8 70b7d1 55a6c8 4897b9 64a0bf 91c4e8",
            "4587ad 417ca8 396da4 3975af 3a7cb8 336ca8 5486b2 87c0e7",
            "264993 23418e 203b8a 1d3888 1d3c8f 1f4196 5481b4 82c0e6",
        ],
        18: [
            "9ed7f7 9ad6f7 94d1f3 8dc9ef 87c5ef 83c3f1 77b7ee 6eabea",
            "9ed7f7 9ad6f7 94d1f3 8dc9ef 87c5ef 83c3f1 77b7ee 6eabea",
            "87cbf1 84c8f1 7dc5f1 78bff1 71b9ee 5c9fe6 4f8fde 4e8fdd",
            "7bbfec 76beeb 72baea 6eb6ea 5da0e6 4580d9 447fd6 4580d5",
            "76b8e6 74b7e6 70b6e5 6eb3e3 437eda 3c73d2 3c74d1 417bd2",
            "79b7e5 77b7e5 76b6e1 74b4e0 396fd8 366cd3 437acd 467bb9",
            "81b6e4 81b6e4 80b6e2 80b4df 376dce 376ab8 3664aa 325da4",
            "8ab6e2 8bb5e2 8fb3dc b4cce5 2a58a3 224990 244a8f 274d91",
            "9bb6d9 9bb5d9 b1bed7 adc0d5 133479 153373 163778 1a3a7c",
            "aeb8cf b5b8cd c4cad7 526592 08215b 09225b 0b2561 0f2963",
            "bcbbc5 c1bdc6 9fa5b6 142457 031344 041447 05164a 071a4d",
            "c7bcbf ada5af 393b5b 010830 01072f 020933 020c37 030e39",
            "bdadaf 433f55 040524 00011e 010220 000422 000526 000628",
            "4a4257 00001a 000016 000016 000116 000117 00001a 00001b",
            "03021c 000015 000015 000015 000115 000116 000016 000015",
            "000113 000014 000015 000015 000115 000115 000115 000113",
        ],
    ]

    static var folder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("mirrorgiacay/Wallpapers")
    }

    /// The real wallpaper, if it's on this Mac, frosted (blurred, a little richer in colour) as it is behind iPhone
    /// Mirroring's "Connecting": the picture sharpens in over it when it comes.
    private static func exact(_ version: Int) -> Look? {
        guard let folder else { return nil }
        for ext in ["png", "jpg", "jpeg", "heic"] {
            let url = folder.appendingPathComponent("iOS\(version).\(ext)")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 700,   // plenty, frosted
                      kCGImageSourceCreateThumbnailWithTransform: true,
                  ] as CFDictionary) else { continue }
            // Its colours on the same 8 x 16 grid, to choose the text colour.
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(data: nil, width: 8, height: 16, bitsPerComponent: 8, bytesPerRow: 32, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 16))
            guard let data = ctx.data else { continue }
            let px = data.assumingMemoryBound(to: UInt8.self)
            // In memory, the first row is the image's top.
            var rows: [[UInt32]] = []
            for y in 0..<16 {
                rows.append((0..<8).map { x in
                    let i = y * 32 + x * 4
                    return UInt32(px[i]) << 16 | UInt32(px[i + 1]) << 8 | UInt32(px[i + 2])
                })
            }
            Log.info("waiting screen: the real iOS \(version) wallpaper, from \(url.lastPathComponent)")
            return Look(image: frosted(image) ?? image, isLight: isLight(rows))
        }
        return nil
    }

    /// Blurred to about a fortieth of its height, with a touch more colour, like iOS's frosted glass.
    private static func frosted(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: Double(extent.height) / 40)
        let rich = blurred.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.2,
                                                                          kCIInputBrightnessKey: 0.02])
        return StillRenderer.context
            .createCGImage(rich.cropped(to: extent), from: extent, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Light or dark where the text goes (a little above the middle): rows 4-9, columns 2-5 of an 8 x 16 grid.
    private static func isLight(_ colors: [[UInt32]]) -> Bool {
        var sum = 0.0, count = 0.0
        for row in colors[4...9] {
            for c in row[2...5] {
                let r = Double(c >> 16 & 0xff) / 255, g = Double(c >> 8 & 0xff) / 255, b = Double(c & 0xff) / 255
                sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                count += 1
            }
        }
        return sum / count > 0.62
    }

    private static func make(_ rows: [String]) -> Look {
        let colors = rows.map { $0.split(separator: " ").map { UInt32($0, radix: 16) ?? 0 } }
        typealias Color = SIMD3<Float>
        let samples = colors.map { row in
            row.map { c in Color(Float((c >> 16) & 0xff), Float((c >> 8) & 0xff), Float(c & 0xff)) }
        }
        // Separable cubic B-spline interpolation across the colour samples. The
        // result stays smooth at Retina sizes without evaluating any CI filters
        // on the video path, including on Macs that have no working Metal device.
        func interpolate(_ values: [Color], _ t: Float) -> Color {
            let index = Int(floor(t))
            let x = t - Float(index), y = 1 - x
            func at(_ offset: Int) -> Color { values[max(0, min(values.count - 1, index + offset))] }
            let a = at(-1) * (y * y * y)
            let b = at(0) * (4 - 6 * x * x + 3 * x * x * x)
            let c = at(1) * (4 - 6 * y * y + 3 * y * y * y)
            let d = at(2) * (x * x * x)
            return (a + b + c + d) / 6
        }
        let width = 256, height = 512
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for x in 0..<width {
            let u = (Float(x) + 0.5) * Float(samples[0].count) / Float(width) - 0.5
            let column = samples.map { interpolate($0, u) }
            for y in 0..<height {
                let v = (Float(y) + 0.5) * Float(samples.count) / Float(height) - 0.5
                let rgb = interpolate(column, v)
                let i = (y * width + x) * 4
                // One level of ordered dithering keeps long, low-contrast ramps smooth.
                let fraction = Float((x * 13 + y * 7 + x * y * 3) & 15) / 16
                for k in 0..<3 { bytes[i + k] = UInt8(clamping: Int(rgb[k] + fraction)) }
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return Look(image: image, isLight: isLight(colors))
    }
}

/// Draw the waiting wallpaper into the backing store only when it changes. Keeping
/// it out of the video layer also makes the connection screen work on software GPUs.
final class WallpaperView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var shade: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: image.width, height: image.height)
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let draw = CGRect(x: (bounds.width - size.width * scale) / 2, y: (bounds.height - size.height * scale) / 2,
                          width: size.width * scale, height: size.height * scale)
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: draw)
        if shade > 0 {
            context.setFillColor(NSColor.black.withAlphaComponent(shade).cgColor)
            context.fill(bounds)
        }
        context.restoreGState()
    }
}

// MARK: - Buttons

// Native glass on Tahoe, with a legible capsule for older systems and software
// compositors. NSButton keeps standard keyboard, accessibility and tracking behavior.
final class GlassButton: NSButton {
    var label: String {
        get { title }
        set {
            title = newValue
            setAccessibilityLabel(newValue)
            invalidateIntrinsicContentSize()
        }
    }

    convenience init(_ label: String, target: AnyObject?, action: Selector?, systemGlass: Bool = true) {
        self.init(frame: .zero)
        self.target = target
        self.action = action
        controlSize = .large
        font = .systemFont(ofSize: 14, weight: .semibold)
        self.label = label
        if systemGlass { useGlassIfAvailable() }
        else {
            isBordered = false
            wantsLayer = true
            setButtonType(.momentaryChange)
        }
        setProminent(true)
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let text = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 14)])
        return NSSize(width: max(base.width, ceil(text.width) + (image == nil ? 36 : 60)), height: max(base.height, 36))
    }

    private var usesGlass = false
    private var prominent = false
    private var hovered = false

    func useGlassIfAvailable() {
        #if compiler(>=6.2)
        if #available(macOS 26, *), NSScreen.main != nil,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            bezelStyle = .glass
            usesGlass = true
            return
        }
        #endif
        isBordered = false
        wantsLayer = true
        setButtonType(.momentaryChange)
    }

    func setProminent(_ value: Bool) {
        prominent = value
        if usesGlass {
            bezelColor = value ? .systemBlue : nil
            #if compiler(>=6.2)
            if #available(macOS 26, *) { tintProminence = value ? .primary : .secondary }
            #endif
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !usesGlass else { return }
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        if usesGlass { super.mouseEntered(with: event) }
        else { hovered = true; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) {
        if usesGlass { super.mouseExited(with: event) }
        else { hovered = false; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        if usesGlass { super.draw(dirtyRect); return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let bg = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0.94 : (dark ? 0.17 : 0.50)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        let tint = !isEnabled ? NSColor.secondaryLabelColor.withAlphaComponent(0.13)
                   : prominent ? NSColor(srgbRed: 0, green: 0.39, blue: 0.91, alpha: 0.97)
                   : !dark && bg < 0.9 ? NSColor(white: 0.18, alpha: 0.09)
                                      : NSColor.white.withAlphaComponent(bg)
        tint.setFill()
        path.fill()
        if hovered && isEnabled {
            NSColor(white: 1, alpha: 0.13).setFill()
            path.fill()
        }
        NSColor.white.withAlphaComponent(prominent ? 0.19 : 0.30).setStroke()
        path.lineWidth = 0.8
        path.stroke()
        let ink = !isEnabled ? NSColor.secondaryLabelColor
                  : prominent || (dark && bg < 0.9) ? NSColor.white : NSColor.black.withAlphaComponent(0.88)
        let text = NSAttributedString(string: title, attributes: [.font: font ?? NSFont.systemFont(ofSize: 14),
                                                                   .foregroundColor: ink])
        let size = text.size()
        let gap: CGFloat = image == nil ? 0 : 24
        let x = ((bounds.width - size.width - gap) / 2).rounded()
        if let glyph = image?.withSymbolConfiguration(.init(paletteColors: [ink])) {
            let icon = glyph.size
            glyph.draw(in: NSRect(x: x + (17 - icon.width) / 2, y: (bounds.height - icon.height) / 2,
                                  width: icon.width, height: icon.height))
        }
        text.draw(at: NSPoint(x: x + gap, y: ((bounds.height - size.height) / 2).rounded()))
    }
}

/// Draw only the symbol. Neither hovering nor pressing creates a background tile.
final class BarButton: NSButton {
    var tint = NSColor.labelColor { didSet { refresh() } }   // adapts to the Mac's light/dark setting: the toolbar glass is no longer forced dark
    /// Dimmed when the phone can't take presses yet.
    var looksEnabled = true { didSet { refresh() } }

    /// The first of `symbols` this macOS has (newer symbols first, older stand-ins after).
    convenience init(_ symbols: [String], _ tip: String, target: AnyObject?, action: Selector?) {
        let name = symbols.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? symbols.last ?? ""
        self.init(name, tip, target: target, action: action)
    }

    convenience init(_ symbol: String, _ tip: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        toolTip = tip
        self.target = target
        self.action = action
        isBordered = false
        imagePosition = .imageOnly
        symbolConfiguration = .init(pointSize: 15, weight: .medium)
        setAccessibilityLabel(tip)
        setButtonType(.momentaryChange)
        focusRingType = .none
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 28).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    private func refresh() {
        isEnabled = looksEnabled
        contentTintColor = looksEnabled ? tint : tint.withAlphaComponent(0.4)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let symbol = image?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium)
            .applying(.init(paletteColors: [contentTintColor ?? .labelColor]))) else { return }
        let size = symbol.size
        let rect = NSRect(x: round(bounds.midX - size.width / 2), y: round(bounds.midY - size.height / 2),
                          width: size.width, height: size.height)
        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// A single sheet of frosted material behind the phone. Only the title and
/// outside rim are exposed. The live picture remains in its own stationary view.
final class PhoneSurround: NSView {
    private let material = NSVisualEffectView()
    private var lastSize = CGSize.zero
    private var lastRadius: CGFloat = 0
    var phoneRadius: CGFloat = 12 {
        didSet { if abs(oldValue - phoneRadius) > 0.1 { needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        if NSScreen.main != nil {
            material.material = .titlebar
            material.blendingMode = .behindWindow
            material.state = .active
            addSubview(material)
        }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // Smaller top corners for the title, larger ones following the phone below.
    // The extended cubic tangents avoid a hard join between straight and curved edges.
    private static func outline(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
        let width = rect.width, height = rect.height
        let top = min(21 * 1.43, width / 2, height / 2)
        let bottom = min((radius + PhoneGeometry.rim) * 1.43, width / 2, height / 2)
        let a = top * 0.22, b = bottom * 0.22
        let path = NSBezierPath()
        path.move(to: CGPoint(x: top, y: height))
        path.line(to: CGPoint(x: width - top, y: height))
        path.curve(to: CGPoint(x: width, y: height - top),
                   controlPoint1: CGPoint(x: width - a, y: height), controlPoint2: CGPoint(x: width, y: height - a))
        path.line(to: CGPoint(x: width, y: bottom))
        path.curve(to: CGPoint(x: width - bottom, y: 0),
                   controlPoint1: CGPoint(x: width, y: b), controlPoint2: CGPoint(x: width - b, y: 0))
        path.line(to: CGPoint(x: bottom, y: 0))
        path.curve(to: CGPoint(x: 0, y: bottom),
                   controlPoint1: CGPoint(x: b, y: 0), controlPoint2: CGPoint(x: 0, y: b))
        path.line(to: CGPoint(x: 0, y: height - top))
        path.curve(to: CGPoint(x: top, y: height),
                   controlPoint1: CGPoint(x: 0, y: height - a), controlPoint2: CGPoint(x: a, y: height))
        path.close()
        return path
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0, lastSize != bounds.size || lastRadius != phoneRadius else { return }
        lastSize = bounds.size
        lastRadius = phoneRadius
        if material.superview != nil {
            material.frame = bounds
            let radius = phoneRadius
            material.maskImage = NSImage(size: bounds.size, flipped: false) { rect in
                NSColor.white.setFill()
                PhoneSurround.outline(rect, radius: radius).fill()
                return true
            }
        } else { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard material.superview == nil else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor(calibratedWhite: dark ? 0.22 : 0.91, alpha: 1).setFill()
        Self.outline(bounds, radius: phoneRadius).fill()
    }

    /// Animate only the material, never the phone, its video layer or a click.
    func animateRim(visible: Bool, duration: TimeInterval) {
        guard let layer else { return }
        let running = layer.animation(forKey: "rim") != nil
        let current = running ? layer.presentation()?.transform : nil
        layer.removeAnimation(forKey: "rim")
        guard duration > 0, bounds.width > 0, bounds.height > 0 else { return }
        let inside = PhoneGeometry.screenRect(bounds)
        var closed = CATransform3DMakeScale(inside.width / bounds.width, inside.height / bounds.height, 1)
        closed.m41 = PhoneGeometry.rim - layer.anchorPoint.x * PhoneGeometry.horizontalPadding
        closed.m42 = (layer.isGeometryFlipped ? PhoneGeometry.headroom : PhoneGeometry.rim)
            - layer.anchorPoint.y * PhoneGeometry.verticalPadding
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = current ?? (visible ? closed : CATransform3DIdentity)
        animation.toValue = visible ? CATransform3DIdentity : closed
        animation.duration = duration
        animation.timingFunction = .init(name: visible ? .easeOut : .easeInEaseOut)
        layer.add(animation, forKey: "rim")
    }
}

/// The window's content: tells the controller when the pointer comes and goes, so the bar can show and hide.
final class PhoneWindowRoot: NSView {
    var onPointer: ((NSPoint?) -> Void)?
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil) }
    override func mouseMoved(with event: NSEvent) {
        onPointer?(convert(event.locationInWindow, from: nil))
    }
}

/// The bar above the phone. Dragging it moves the window, like a title bar.
final class PhoneBar: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) }
        else { window?.performDrag(with: event) }
    }
}

extension NSView {
    /// Frosts whatever is behind this view (the picture, or the glass): the backdrop for the cards that go on the
    /// phone, instead of a dark dimming layer.
    func addFrostedBackdrop() {
        let frost = NSVisualEffectView()
        frost.blendingMode = .withinWindow
        frost.material = .hudWindow
        frost.state = .active
        frost.appearance = NSAppearance(named: .darkAqua)
        frost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(frost, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            frost.leadingAnchor.constraint(equalTo: leadingAnchor), frost.trailingAnchor.constraint(equalTo: trailingAnchor),
            frost.topAnchor.constraint(equalTo: topAnchor), frost.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

extension NSWindow {
    /// The phone-shaped surface that cards (the connection choice, the Wi-Fi offers) go on, so they sit inside the
    /// phone's rounded corners and leave the bar above it usable.
    var phoneHost: NSView? {
        contentView?.subviews.first { $0 is MirrorView } ?? contentView
    }
}
