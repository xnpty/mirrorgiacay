import AppKit

/// A single, local welcome panel. No camera, network session or input starts
/// while the user reads this page.
@MainActor
final class LaunchIntroController: NSWindowController {
    var onFinish: ((Bool) -> Void)?
    private let artwork = IntroScene()
    private let main = NSButton()
    private let later = NSButton()
    private let learn = NSButton()
    private var finished = false

    init() {
        let room = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let height = min(680, max(484, room.height - 16))
        let width = min(640, max(420, room.width - 16))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "MirrorGiaCay"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.147, alpha: 1)
        super.init(window: window)
        guard let root = window.contentView else { return }
        let x = width / 2
        let guideHeight: CGFloat = 384
        func rect(_ left: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x + left, y: guideHeight - y - h, width: w, height: h)
        }
        artwork.frame = CGRect(x: 0, y: guideHeight, width: width, height: height - guideHeight)
        root.addSubview(artwork)

        func text(_ value: String, frame: CGRect, size: CGFloat, bold: Bool = false,
                  center: Bool = false, detail: Bool = false) {
            let label = NSTextField(wrappingLabelWithString: value)
            label.frame = frame
            label.font = .systemFont(ofSize: size, weight: bold ? .bold : .medium)
            label.textColor = NSColor(white: detail ? 0.66 : 0.9, alpha: 1)
            label.alignment = center ? .center : .natural
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = detail ? 2 : 1
            root.addSubview(label)
        }
        text(L("iPhone on Your Mac", "iPhone trên máy Mac"), frame: rect(-200, 20, 400, 36), size: 26, bold: true, center: true)
        let rows: [(String, String, String)] = [
            ("airplayvideo", L("AirPlay Video and Sound  ⌘5", "Hình và tiếng qua AirPlay  ⌘5"),
             L("On the same Wi-Fi, open Screen Mirroring on iPhone and choose the name shown on this Mac.",
               "Trên iPhone cùng Wi-Fi, mở Phản chiếu màn hình rồi chọn tên hiện trên máy Mac.")),
            ("cable.connector", L("Set up wireless control  ⌘K", "Thiết lập điều khiển không dây  ⌘K"),
             L("Use USB once. Tap Trust, then click Turn On Wi-Fi. Next time, control your iPhone without a cable.",
               "Lần đầu, cắm USB, chọn Tin cậy rồi bấm Bật Wi-Fi. Từ lần sau, điều khiển không dây.")),
            ("app.badge", L("Quick access to iPhone apps", "Truy cập nhanh ứng dụng"),
             L("Move to the top of the window to see Home and App Switcher, or press ⌘1 and ⌘2.",
               "Rê chuột lên mép trên để hiện Màn hình chính và Đa nhiệm, hoặc nhấn ⌘1 và ⌘2.")),
            ("hand.tap", L("Use your Mac keyboard", "Dùng bàn phím máy Mac"),
             L("Click a text field to type on supported devices. Use ⌘V to transfer text from your Mac.",
               "Bấm vào ô nhập để gõ trên máy có hỗ trợ. Dùng ⌘V để chuyển văn bản từ máy Mac."))
        ]
        for (index, row) in rows.enumerated() {
            let top = CGFloat(65 + 58 * index)
            let icon = NSImageView(frame: rect(-166, top + 2, 30, 31))
            icon.image = NSImage(systemSymbolName: row.0, accessibilityDescription: nil)
            icon.contentTintColor = .systemBlue
            icon.symbolConfiguration = .init(pointSize: 22, weight: .regular)
            icon.setAccessibilityElement(false)
            root.addSubview(icon)
            text(row.1, frame: rect(-122, top, 310, 17), size: 12, bold: true)
            text(row.2, frame: rect(-122, top + 18, 316, 34), size: 11.5, detail: true)
        }
        learn.title = L("Learn more about MirrorGiaCay…", "Tìm hiểu về MirrorGiaCay…")
        learn.attributedTitle = NSAttributedString(string: learn.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.systemBlue,
            .underlineStyle: NSUnderlineStyle.single.rawValue])
        learn.frame = rect(-160, 296, 320, 23)
        learn.isBordered = false
        learn.focusRingType = .none
        learn.target = self
        learn.action = #selector(learnMore)
        root.addSubview(learn)

        for (button, label, left, key) in [(later, L("Not Now", "Để sau"), -132.0, "\u{1b}"),
                                           (main, L("Start AirPlay", "Bật AirPlay"), 4.0, "\r")] {
            button.title = label
            button.controlSize = .large
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 13)
            button.frame = rect(left, 330, 128, 34)
            button.keyEquivalent = key
            button.target = self
            button.action = #selector(finish(_:))
            root.addSubview(button)
        }
        window.initialFirstResponder = main
        main.bezelColor = .systemBlue
        window.defaultButtonCell = main.cell as? NSButtonCell
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        artwork.play()
    }

    @objc private func learnMore() {
        NSWorkspace.shared.open(MirrorWindowController.repoPage)
    }

    @objc private func finish(_ sender: NSButton) {
        guard !finished else { return }
        finished = true
        let done = onFinish
        onFinish = nil
        done?(sender === main)
        close()
    }
}

/// Miniature laptop and iPhone drawn in points, including on Retina displays.
@MainActor
private class IntroDrawing: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    func tile(_ rect: CGRect, _ radius: CGFloat, _ ink: NSColor) {
        ink.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }
    func gradient(_ rect: CGRect, _ radius: CGFloat, _ colors: [Int]) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGradient(colors: colors.map { color($0) })?.draw(in: path, angle: 90)
    }
    func inCanvas(_ size: CGSize, _ body: () -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        context.translateBy(x: (bounds.width - size.width * scale)/2, y: (bounds.height - size.height * scale)/2)
        context.scaleBy(x: scale, y: scale)
        body()
        context.restoreGState()
    }
}

@MainActor
private final class IntroScene: IntroDrawing {
    private let phone = IntroPhone()
    private let pointer = IntroPointer()
    private let design = CGSize(width: 640, height: 330)
    private var scale: CGFloat { min(bounds.width / design.width, bounds.height / design.height) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for view in [phone, pointer] as [NSView] {
            view.wantsLayer = true
            view.setAccessibilityElement(false)
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        func place(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGRect {
            CGRect(x: (bounds.width - design.width * scale) / 2 + x * scale,
                   y: (bounds.height - design.height * scale) / 2 + y * scale, width: w * scale, height: h * scale)
        }
        phone.frame = place(x: 305, y: 92, w: 68, h: 144)
        pointer.frame = place(x: 336, y: 230, w: 12, h: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        color(0x202020).setFill()
        bounds.fill()
        inCanvas(design) {
            tile(CGRect(x: 65, y: 47, width: 370, height: 254), 12, color(0x89898a))
            tile(CGRect(x: 67, y: 49, width: 366, height: 252), 10, color(0x0c0c10))
            gradient(CGRect(x: 72, y: 54, width: 356, height: 230), 5, [0x433b88, 0x643d7b, 0x965887])
            tile(CGRect(x: 72, y: 280, width: 356, height: 4), 0, color(0x965887))
            tile(CGRect(x: 231, y: 52, width: 38, height: 9), 2, color(0x0c0c10))
            let ink = color(0xffffff, 0.48)
            for (x, w) in [(76,3),(83,10),(97,5),(107,11),(122,5),(131,6),(141,11),(156,8),
                           (366,7),(377,3),(385,3),(394,3),(403,7),(414,10)] {
                tile(CGRect(x: x, y: 57, width: w, height: 2), 1, ink)
            }
            tile(CGRect(x: 169, y: 105, width: 197, height: 113), 8, color(0x1b002f, 0.43))
            tile(CGRect(x: 171, y: 107, width: 43, height: 109), 7, color(0x32174c, 0.51))
            tile(CGRect(x: 122, y: 255, width: 256, height: 25), 8, color(0xffffff, 0.23))
            for i in 0..<12 {
                let x = 127 + i * 21
                tile(CGRect(x: x, y: 259, width: 16, height: 17), 4, color(0x2c1433, 0.45))
                if i == 7 {
                    gradient(CGRect(x: x, y: 259, width: 16, height: 17), 4, [0x99dfff, 0x7869ea])
                    tile(CGRect(x: x + 3, y: 261, width: 6, height: 11), 2, color(0x242442))
                    tile(CGRect(x: x + 7, y: 263, width: 6, height: 11), 2, color(0xf2ffff))
                }
            }
            let base = NSBezierPath(roundedRect: CGRect(x: 32, y: 297, width: 436, height: 15), xRadius: 7, yRadius: 7)
            base.appendRect(CGRect(x: 32, y: 297, width: 436, height: 8))
            color(0x898a8a).setFill()
            base.fill()
            tile(CGRect(x: 217, y: 297, width: 66, height: 5), 2.5, color(0x606062))
            tile(CGRect(x: 65, y: 311, width: 42, height: 3), 1.5, color(0x5b5b5b))
            tile(CGRect(x: 392, y: 311, width: 42, height: 3), 1.5, color(0x5b5b5b))
            tile(CGRect(x: 500, y: 85, width: 80, height: 165), 13, color(0x848484))
            tile(CGRect(x: 501, y: 86, width: 78, height: 163), 12, color(0x060607))
            gradient(CGRect(x: 504, y: 89, width: 72, height: 157), 9, [0x805c38,0x74424f,0x653547])
            tile(CGRect(x: 528, y: 90, width: 24, height: 7), 3.5, color(0x09090a))
            let time = NSAttributedString(string: "9:41", attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold),
                                                                    .foregroundColor: color(0xffe6d3, 0.68)])
            time.draw(at: CGPoint(x: 540 - time.size().width/2, y: 106))
        }
    }

    func play() {
        layoutSubtreeIfNeeded()
        guard !PhoneMotion.reduced, let target = phone.layer, let cursor = pointer.layer else { return }
        let times: [NSNumber] = [0, 0.16, 0.25, 0.36, 0.44, 0.72, 1]
        let duration: CFTimeInterval = 5.4
        func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.keyTimes = times
            animation.values = values
            animation.duration = duration
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: times.count - 1)
            layer.add(animation, forKey: key)
        }
        func transform(_ layer: CALayer, _ factor: CGFloat, _ dx: CGFloat, _ dy: CGFloat) -> NSValue {
            let x = dx * scale + (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - factor)
            let y = dy * scale + (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - factor)
            let t = CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), factor, factor, 1)
            return NSValue(caTransform3D: t)
        }
        let dock = transform(target, 0.08, -57, 103)
        let full = transform(target, 1, 0, 0)
        animate(target, "transform", [dock, dock, dock, transform(target, 1.035, 1, -2), full, full, full])
        animate(target, "opacity", [0, 0, 0, 1, 1, 1, 1])
        let rest = transform(cursor, 1, 0, 0), icon = transform(cursor, 1, -54, 34)
        animate(cursor, "transform", [transform(cursor, 1, -138, -92), icon, icon, icon,
                                      rest, transform(cursor, 1, 18, -77), rest])
    }
}

@MainActor
private final class IntroPhone: IntroDrawing {
    override func draw(_ dirtyRect: NSRect) {
        inCanvas(CGSize(width: 68, height: 144)) {
            tile(CGRect(x: 0, y: 0, width: 68, height: 144), 9, color(0x52385a))
            gradient(CGRect(x: 1, y: 1, width: 66, height: 142), 8, [0xffbf70,0xe8858b,0xb05a88])
            let palette = [0x55ed99,0xf7eeec,0xf3dbff,0x468bec,0xdf4362,0xffb92f,0x5edada,0x7461c9]
            let matrix = [0,1,5,2,3,0,4,5,7,3,1,4,3,6,0,1,1,4,5,0]
            for (index, which) in matrix.enumerated() {
                tile(CGRect(x: 6 + index % 4 * 15, y: 16 + index / 4 * 18, width: 11, height: 11),
                     2.8, color(palette[which]))
            }
            tile(CGRect(x: 3, y: 124, width: 62, height: 17), 5, color(0xffeeec, 0.48))
            for (index, which) in [0,7,3,1].enumerated() {
                tile(CGRect(x: 6 + index * 15, y: 127, width: 11, height: 11), 2.8, color(palette[which]))
            }
        }
    }
}

@MainActor
private final class IntroPointer: IntroDrawing {
    override func draw(_ dirtyRect: NSRect) {
        inCanvas(CGSize(width: 12, height: 17)) {
            let arrow = NSBezierPath()
            arrow.move(to: CGPoint(x: 1, y: 1))
            for (x, y) in [(1,14), (4,11), (6,16), (9,15), (7,10), (11,10)] {
                arrow.line(to: CGPoint(x: x, y: y))
            }
            arrow.close()
            NSColor.black.setFill()
            arrow.fill()
            NSColor.white.setStroke()
            arrow.lineWidth = 0.9
            arrow.stroke()
        }
    }
}
