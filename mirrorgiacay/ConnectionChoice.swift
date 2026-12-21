import AppKit

/// How MirrorGiaCay reaches the iPhone. Picked on the welcome screen, and again each time MirrorGiaCay opens (the last
/// answer is the suggestion).
/// - cable: the USB cable only.
/// - wifi: Wi-Fi only, even with the cable plugged in (it may just be charging). The cable is needed once, so this
///   Mac and the iPhone can meet.
enum Connection: String {
    case cable, wifi

    /// The last choice; nil before the first.
    static var last: Connection? {
        get { UserDefaults.standard.string(forKey: "connection").flatMap(Connection.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "connection") }
    }

    var other: Connection { self == .cable ? .wifi : .cable }
    var symbol: String { self == .cable ? "cable.connector" : "wifi" }
    var title: String { self == .cable ? "Cable" : "Wi-Fi" }
    var detail: String {
        switch self {
        case .cable: return "Plug the iPhone into this Mac. The sharpest picture and the quickest touch."
        case .wifi: return L("Use USB once to set up control. Then use the same Wi-Fi network.",
                             "Cắm USB lần đầu để thiết lập điều khiển. Sau đó dùng chung mạng Wi-Fi.")
        }
    }
    var tint: NSColor { self == .cable ? .systemIndigo : .systemBlue }
}

/// One big clickable choice: an icon, a name and a line of explanation. The selected one has an accent ring and a tick.
@MainActor
final class ChoiceTile: NSView {
    let connection: Connection
    var onClick: (() -> Void)?
    var isSelected = false { didSet { updateLook() } }

    private let dark: Bool
    private let check = NSImageView()
    private var hovering = false { didSet { updateLook() } }
    private var pressed = false { didSet { updateLook() } }

    /// `dark`: drawn for MirrorGiaCay's dark window; otherwise in the system's own light or dark look.
    init(_ connection: Connection, dark: Bool, width: CGFloat) {
        self.connection = connection
        self.dark = dark
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        if dark { appearance = NSAppearance(named: .darkAqua) }

        let badge = NSView()
        badge.wantsLayer = true
        let disc = CAGradientLayer()
        disc.colors = [connection.tint.blended(withFraction: 0.25, of: .white)!.cgColor, connection.tint.cgColor]
        disc.startPoint = CGPoint(x: 0.5, y: 1)
        disc.endPoint = CGPoint(x: 0.5, y: 0)
        disc.cornerRadius = 18
        disc.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        badge.layer?.addSublayer(disc)
        let icon = NSImageView(image: NSImage(systemSymbolName: connection.symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 36), badge.heightAnchor.constraint(equalToConstant: 36),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor), icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        let name = NSTextField(labelWithString: connection.title)
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.textColor = dark ? .white : .labelColor
        let line = NSTextField(wrappingLabelWithString: connection.detail)
        line.font = .systemFont(ofSize: 11.5)
        line.textColor = dark ? NSColor(calibratedWhite: 0.72, alpha: 1) : .secondaryLabelColor
        // A fixed width (the tile's, less padding, icon and tick), so the height is measured at the width it gets.
        let textWidth = width - 14 - 36 - 10 - 10 - 18 - 12
        line.preferredMaxLayoutWidth = textWidth
        line.setContentCompressionResistancePriority(.required, for: .vertical)

        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        check.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        check.contentTintColor = .controlAccentColor

        // Plain constraints rather than stacks: the tile grows with the text, whatever its length.
        for view in [name, line, check] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        addSubview(badge)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 10),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            line.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            line.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
            line.widthAnchor.constraint(equalToConstant: textWidth),
            line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            check.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(greaterThanOrEqualTo: badge.heightAnchor, constant: 22),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(connection.title). \(connection.detail)")
        updateLook()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The whole tile is one button.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) != nil ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseDragged(with event: NSEvent) { pressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateLook() }

    private func updateLook() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            var fill: NSColor
            if isSelected {
                fill = accent.withAlphaComponent(dark ? 0.20 : 0.10)
            } else if dark {
                fill = NSColor(calibratedWhite: 1, alpha: hovering ? 0.11 : 0.06)
            } else {
                fill = hovering ? .unemphasizedSelectedContentBackgroundColor : .controlBackgroundColor
            }
            if pressed { fill = accent.withAlphaComponent(0.30) }
            layer?.backgroundColor = fill.cgColor
            layer?.borderWidth = isSelected ? 2 : 1
            layer?.borderColor = (isSelected ? accent : dark ? NSColor(calibratedWhite: 1, alpha: 0.12) : .separatorColor).cgColor
        }
        check.alphaValue = isSelected ? 1 : 0
    }
}

/// Launch inside the phone itself. Either transport is one click away. The last
/// choice is the default action for Return. No connection starts before a choice.
@MainActor
final class ConnectionChooser: NSView {
    private var completion: ((Connection?) -> Void)?
    private var highlighted: Connection
    private let cancellable: Bool
    private let cable = GlassButton()
    private let wifi = GlassButton()
    private let cancel = NSButton()
    private let column = NSStackView()
    private let icon = NSImageView()
    private let heading = NSTextField(labelWithString: "MirrorGiaCay")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var compact = false

    static func isShowing(on window: NSWindow) -> Bool {
        window.phoneHost?.subviews.contains { $0 is ConnectionChooser } ?? false
    }

    static func remove(from window: NSWindow) {
        window.phoneHost?.subviews.compactMap { $0 as? ConnectionChooser }.forEach { $0.finish(nil, answer: false) }
    }

    static func show(on window: NSWindow, suggested: Connection, cancellable: Bool,
                     completion: @escaping (Connection?) -> Void) {
        guard let host = window.phoneHost, !isShowing(on: window) else { return }
        let chooser = ConnectionChooser(suggested: suggested, cancellable: cancellable)
        chooser.completion = completion
        chooser.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(chooser)
        NSLayoutConstraint.activate([
            chooser.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            chooser.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            chooser.topAnchor.constraint(equalTo: host.topAnchor),
            chooser.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        window.makeFirstResponder(chooser)
        host.layoutSubtreeIfNeeded()
        chooser.alphaValue = 0
        PhoneMotion.fade(chooser, to: 1, over: 0.27)
        PhoneMotion.settle(chooser.column.layer, from: 0.96, duration: 0.44)
    }

    private init(suggested: Connection, cancellable: Bool) {
        highlighted = suggested
        self.cancellable = cancellable
        super.init(frame: .zero)
        wantsLayer = true
        if cancellable { addFrostedBackdrop() }
        let light = !cancellable && PhoneWallpaper.current().isLight
        appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let foreground = light ? NSColor.black : NSColor.white
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        heading.font = .systemFont(ofSize: 24, weight: .bold)
        heading.textColor = foreground.withAlphaComponent(0.92)
        heading.alignment = .center
        heading.setContentCompressionResistancePriority(.init(480), for: .horizontal)
        if UserDefaults.standard.string(forKey: "wifiPhoneUDID") == nil {
            detail.stringValue = L("For wireless control, connect by USB once and tap Trust. Next time, use Wi-Fi.",
                                   "Lần đầu, cắm USB và chọn Tin cậy. Từ lần sau, điều khiển qua Wi-Fi.")
        } else {
            detail.stringValue = L("Unlock your iPhone and keep it near this Mac.", "Mở khóa iPhone và để gần máy Mac này.")
        }
        detail.font = .systemFont(ofSize: 13, weight: .medium)
        detail.textColor = foreground.withAlphaComponent(0.75)
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 248
        detail.setContentCompressionResistancePriority(.init(480), for: .horizontal)
        detail.setContentCompressionResistancePriority(.required, for: .vertical)
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 9
        column.wantsLayer = true
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        for view in [icon, heading, detail, cable, wifi, cancel] as [NSView] {
            column.addArrangedSubview(view)
        }
        column.setCustomSpacing(8, after: icon)
        column.setCustomSpacing(6, after: heading)
        column.setCustomSpacing(24, after: detail)

        for (button, connection) in [(cable, Connection.cable), (wifi, .wifi)] {
            button.title = connection == .cable ? L("Connect with USB", "Kết nối qua USB") :
                AirPlaySession.available ? L("AirPlay over Wi-Fi", "AirPlay qua Wi-Fi") : L("Connect over Wi-Fi", "Kết nối qua Wi-Fi")
            button.image = NSImage(systemSymbolName: connection.symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            button.controlSize = .large
            button.font = .systemFont(ofSize: 14, weight: .semibold)
            button.useGlassIfAvailable()
            button.target = self
            button.action = #selector(choose(_:))
            button.setAccessibilityLabel(button.title)
            button.setContentCompressionResistancePriority(.init(480), for: .horizontal)
        }
        cancel.title = L("Cancel", "Hủy")
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        cancel.isBordered = false
        cancel.contentTintColor = foreground
        cancel.isHidden = !cancellable
        let width = column.widthAnchor.constraint(equalToConstant: 252)
        width.priority = .init(495)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -4),
            column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
            width,
            icon.widthAnchor.constraint(equalToConstant: 98),
            icon.heightAnchor.constraint(equalToConstant: 98),
            heading.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            detail.widthAnchor.constraint(equalTo: column.widthAnchor),
            cable.widthAnchor.constraint(equalTo: column.widthAnchor),
            cable.heightAnchor.constraint(equalToConstant: 40),
            wifi.widthAnchor.constraint(equalTo: cable.widthAnchor),
            wifi.heightAnchor.constraint(equalTo: cable.heightAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let narrow = bounds.width < 290
        let short = bounds.height < 390
        if compact != short {
            compact = short
            icon.isHidden = short
            column.setCustomSpacing(short ? 12 : 24, after: detail)
        }
        let hideText = bounds.height < 270
        if detail.isHidden != hideText { detail.isHidden = hideText }
        let titleFont = NSFont.systemFont(ofSize: narrow || short ? 20 : 24, weight: .bold)
        if heading.font != titleFont { heading.font = titleFont }
        let width = min(252, max(120, bounds.width - 32))
        if abs(detail.preferredMaxLayoutWidth - width) > 0.5 { detail.preferredMaxLayoutWidth = width }
    }

    private func refresh() {
        for (button, connection) in [(cable, Connection.cable), (wifi, .wifi)] {
            let selected = connection == highlighted
            button.keyEquivalent = selected ? "\r" : ""
            button.setProminent(selected)
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func scrollWheel(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: finish(highlighted, answer: true)
        case 48, 123, 124, 125, 126: highlighted = highlighted.other; refresh()
        case 53 where cancellable: finish(nil, answer: true)
        default: break
        }
    }

    @objc private func choose(_ sender: NSButton) { finish(sender === cable ? .cable : .wifi, answer: true) }
    @objc private func cancelPressed() { finish(nil, answer: true) }

    private func finish(_ choice: Connection?, answer: Bool) {
        guard let done = completion else { return }
        completion = nil
        cable.keyEquivalent = ""
        wifi.keyEquivalent = ""
        cable.isEnabled = false
        wifi.isEnabled = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PhoneMotion.duration(0.18)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in self?.removeFromSuperview() }
        })
        if answer { done(choice) }
    }
}
