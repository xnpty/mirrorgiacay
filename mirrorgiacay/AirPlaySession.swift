import AppKit
import AVFoundation
import QuartzCore
#if canImport(AirPlayLink)
import AirPlayLink
#endif

/// A receiver is advertised only after the user asks for it. The system's own
/// AirPlay receiver and its trust settings are left alone.
@MainActor
final class AirPlaySession: NSObject, NSWindowDelegate {
    #if canImport(AirPlayLink)
    private var receiver: AirPlayInput?
    static let available = true
    #else
    static let available = false
    #endif

    private(set) var active = false
    private(set) var streaming = false
    /// Kept only for this sender. Neither the device name nor a model is
    /// sufficient to decide which paired iPhone should receive input.
    private(set) var peer: Data?
    private(set) var productType: String?
    private(set) var last: CVPixelBuffer?
    private var name = ""
    private var panel: NSPanel?
    private var titleField: NSTextField?
    private var detailField: NSTextField?
    private var codeField: NSTextField?
    private var control: GlassButton?
    private var viewOnly: NSButton?
    private(set) var controlSetup: ControlSetup?
    private var showingControlHelp = false
    private var settings: NSButton?
    private var retry: NSButton?
    private var failed = false
    private var retryOnActivation = false
    private var initialPermissionRequest = false
    private var permissionTimer: Timer?
    private var lastPlaybackIssue: CFTimeInterval = 0
    private var measuredSince: CFTimeInterval = 0
    private var measuredFrames = 0
    private var activity: NSObjectProtocol?
    private var firstInterval = true
    private var pausedPicture = false
    private var muted = false
    private var closeTimer: Timer?
    private(set) var connected = false
    var onPicture: ((CMSampleBuffer, CVPixelBuffer?, CVPixelBuffer, Bool) -> Void)?
    var onStop: ((Bool) -> Void)?
    var onProblem: ((String) -> Void)?
    var onControlCenter: (() -> Void)?
    var onSetupControl: (() -> Void)?
    var onViewOnly: (() -> Void)?
    var canControl: Bool = false {
        didSet { control?.isEnabled = canControl || (controlSetup != nil && controlSetup?.busy == false) }
    }

    static func tag() -> String {
        let allowed = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: "airplayReceiverTag"),
           value.count == 4 && value.allSatisfy({ allowed.contains($0) }) { return value }
        let value = String((0..<4).compactMap { _ in allowed.randomElement() })
        defaults.set(value, forKey: "airplayReceiverTag")
        return value
    }

    func present(near phone: NSWindow, muted: Bool) {
        if active {
            panel?.makeKeyAndOrderFront(nil)
            if failed { retryNow() }
            else if !connected {
                #if canImport(AirPlayLink)
                receiver?.refresh()
                #endif
                armTimer()
            }
            return
        }
        #if canImport(AirPlayLink)
        do {
            let receiver = try AirPlayInput(tag: Self.tag())
            self.receiver = receiver
            name = receiver.advertisedName
            active = true
            connected = false
            initialPermissionRequest = true
            lastPlaybackIssue = 0
            Log.info("AirPlay receiver starting")
            receiver.onAudioHealth = { [weak self, weak receiver] summary in
                guard let self, let receiver, self.receiver === receiver else { return }
                Log.info("AirPlay audio: \(summary)")
            }
            buildPanel(near: phone)
            receiver.onState = { [weak self, weak receiver] event in
                guard let self, let receiver, self.receiver === receiver else { return }
                switch event {
                case .localAnnouncement:
                    Log.info("AirPlay receiver sent local multicast announcement")
                case .localQuery:
                    Log.info("AirPlay receiver saw a LAN discovery query")
                case .listening:
                    Log.info("AirPlay receiver ready on LAN")
                    self.waiting()
                    self.armTimer()
                case .audio:
                    Log.info("AirPlay audio negotiated")
                case .playing:
                    Log.info("AirPlay audio played by Mac output")
                case .pairing(let pin):
                    self.clearControlHelp()
                    Log.info("AirPlay receiver awaiting confirmation")
                    self.armTimer()
                    self.titleField?.stringValue = L("Enter this code on iPhone", "Nhập mã này trên iPhone")
                    self.detailField?.stringValue = L("Approve only your own iPhone.", "Chỉ ghép đôi iPhone của bạn.")
                    self.codeField?.stringValue = pin
                    self.panel?.makeKeyAndOrderFront(nil)
                case .connected(let model, let peer):
                    self.setPlaybackActive(true)
                    self.peer = WiFiAddress.normalizedHost(peer)
                    self.productType = Self.senderProductType(model)
                    self.connected = true
                    self.closeTimer?.invalidate()
                    self.codeField?.stringValue = ""
                    self.titleField?.stringValue = L("AirPlay connected", "Đã kết nối AirPlay")
                    self.detailField?.stringValue = L("Press ⌘5 to manage this connection.", "Nhấn ⌘5 để quản lý kết nối.")
                    self.panel?.orderOut(nil)
                    self.renderControlHelp()
                    Log.info("AirPlay sender connected")
                case .disconnected:
                    self.setPlaybackActive(false)
                    // A sender can briefly leave during a network or media
                    // transition. Continue advertising under the same name.
                    let hadVideo = self.streaming
                    self.connected = false
                    self.peer = nil
                    self.productType = nil
                    self.streaming = false
                    self.pausedPicture = false
                    self.last = nil
                    self.waiting()
                    self.armTimer()
                    receiver.refresh()
                    self.panel?.orderFront(nil)
                    Log.info("AirPlay sender left, receiver still available")
                    self.onStop?(hadVideo)
                case .failed(let reason):
                    self.setPlaybackActive(false)
                    Log.error("AirPlay receiver failed: \(reason)")
                    self.showFailure(reason)
                case .playbackError(let reason):
                    guard CACurrentMediaTime() - self.lastPlaybackIssue > 5 else { return }
                    self.lastPlaybackIssue = CACurrentMediaTime()
                    Log.error("AirPlay playback: \(reason)")
                    self.showPlaybackIssue(reason)
                }
            }
            receiver.onFrame = { [weak self, weak receiver] buffer in
                guard let self, let receiver, self.receiver === receiver else { return }
                self.receive(buffer)
            }
            setMuted(muted)
            receiver.start()
        } catch {
            Log.error("AirPlay receiver unavailable: \(error.localizedDescription)")
            onProblem?(error.localizedDescription)
        }
        #else
        onProblem?(L("AirPlay requires the full build.", "AirPlay cần bản cài đặt đầy đủ."))
        #endif
    }

    private func setPlaybackActive(_ value: Bool) {
        if value && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Receiving live audio and video")
        } else if !value, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private func armTimer() {
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { [weak self] _ in
            Task { @MainActor in if self?.connected == false { self?.stop() } }
        }
    }

    static func senderProductType(_ model: String) -> String? {
        guard model.count < 32, model.range(of: #"^(iPhone|iPad)[0-9]+,[0-9]+$"#,
                                            options: .regularExpression) != nil else { return nil }
        return model
    }

    /// The decoder and the control tunnel can recover independently. Keep
    /// tracking the active setup step while the panel explains a video pause.
    func showPlaybackIssue(_ reason: String) {
        guard !pausedPicture else { return }
        if reason.contains("H.264") || reason.contains("VideoToolbox") {
            pausedPicture = true
            viewOnly?.isHidden = true
            control?.isHidden = true
            titleField?.stringValue = L("Video paused", "Video đang tạm dừng")
            detailField?.stringValue = L("Waiting for the next complete frame. If video stays paused, reselect this receiver on iPhone.",
                                         "Đang chờ khung hình mới. Nếu hình vẫn dừng, hãy chọn lại tên này trong Phản chiếu màn hình.")
            codeField?.stringValue = name
        } else {
            clearControlHelp()
            titleField?.stringValue = L("Check Mac audio output", "Kiểm tra đầu ra âm thanh")
            detailField?.stringValue = reason
        }
        #if !MIRRORGIACAY_UI_TESTS
        panel?.orderFront(nil)
        #endif
    }

    func receive(_ pixel: CVPixelBuffer) {
        guard VideoColor.isUsable(pixel) else { return }
        var description: CMVideoFormatDescription?
        var sample: CMSampleBuffer?
        var time = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel,
            formatDescriptionOut: &description) == noErr, let description,
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: description,
            sampleTiming: &time, sampleBufferOut: &sample) == noErr, let sample else { return }
        let previous = last
        if pausedPicture {
            pausedPicture = false
            control?.isHidden = false
            if !showingControlHelp || controlSetup == nil { panel?.orderOut(nil) }
            renderControlHelp()
            Log.info("AirPlay H.264: video resumed")
        }
        let first = !streaming
        last = pixel
        streaming = true
        let now = CACurrentMediaTime()
        if first {
            #if arch(x86_64)
            Log.info("AirPlay H.264: first picture via FFmpeg Intel CPU")
            #else
            Log.info("AirPlay H.264: first picture via VideoToolbox")
            #endif
            measuredSince = now
            measuredFrames = 0
            firstInterval = true
        } else {
            measuredFrames += 1
            let elapsed = now - measuredSince
            if elapsed >= (firstInterval ? 2 : 10) {
                Log.info(String(format: "AirPlay H.264: %.1f fps received, %dx%d", Double(measuredFrames) / elapsed,
                                CVPixelBufferGetWidth(pixel), CVPixelBufferGetHeight(pixel)))
                measuredSince = now
                measuredFrames = 0
                firstInterval = false
            }
        }
        onPicture?(sample, previous, pixel, first)
    }

    func setMuted(_ mute: Bool) {
        muted = mute
        #if canImport(AirPlayLink)
        receiver?.setMuted(mute)
        #endif
    }

    func stop(synchronous: Bool = false) {
        setPlaybackActive(false)
        guard active || streaming else { return }
        let wasStreaming = streaming
        Log.info("AirPlay receiver stopped")
        closeTimer?.invalidate()
        closeTimer = nil
        active = false
        streaming = false
        pausedPicture = false
        connected = false
        peer = nil
        productType = nil
        failed = false
        permissionTimer?.invalidate()
        permissionTimer = nil
        retryOnActivation = false
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        last = nil
        codeField?.stringValue = ""
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        controlSetup = nil
        showingControlHelp = false
        viewOnly = nil
        titleField = nil
        detailField = nil
        codeField = nil
        control = nil
        settings = nil
        retry = nil
        #if canImport(AirPlayLink)
        receiver?.stop(synchronous: synchronous)
        receiver = nil
        #endif
        if !synchronous { onStop?(wasStreaming) }
    }

    @objc private func stopNow() { stop() }
    @objc private func showControls() {
        if controlSetup != nil { onSetupControl?() }
        else if canControl { onControlCenter?() }
    }

    @objc private func useViewOnly() {
        guard controlSetup != nil else { return }
        onViewOnly?()
        panel?.orderOut(nil)
        showingControlHelp = false
    }

    /// Reuse the panel beside the phone. A pending control connection must never
    /// replace the video, the pairing code, or the receiver's recovery instructions.
    func updateControlSetup(_ setup: ControlSetup?) {
        guard streaming, connected, !failed else { return }
        guard controlSetup != setup else { return }
        controlSetup = setup
        renderControlHelp()
    }

    func showControlHelp(near phone: NSWindow) {
        guard let panel, streaming, connected, controlSetup != nil, !pausedPicture, !failed else { return }
        if panel.isVisible && showingControlHelp { return }
        showingControlHelp = true
        let visible = (phone.screen ?? NSScreen.main)?.visibleFrame ?? phone.frame.insetBy(dx: -420, dy: -40)
        panel.setFrame(PhoneTyping.frame(for: panel.frame.size, near: phone.frame, on: visible), display: false)
        #if !MIRRORGIACAY_UI_TESTS
        panel.orderFront(nil)
        #endif
    }

    private func clearControlHelp() {
        controlSetup = nil
        showingControlHelp = false
        viewOnly?.isHidden = true
        control?.label = L("Open iPhone Control Center", "Mở Trung tâm điều khiển")
        control?.isEnabled = canControl
    }

    private func renderControlHelp() {
        guard connected, !failed, !pausedPicture else { return }
        codeField?.stringValue = ""
        if let setup = controlSetup {
            titleField?.stringValue = setup.title
            detailField?.stringValue = setup.detail
            control?.label = setup.button
            control?.isEnabled = !setup.busy
            viewOnly?.isHidden = setup == .viewOnly
        } else {
            if showingControlHelp && canControl { panel?.orderOut(nil) }
            clearControlHelp()
            titleField?.stringValue = L("AirPlay connected", "Đã kết nối AirPlay")
            detailField?.stringValue = L("Press ⌘5 to manage this connection.", "Nhấn ⌘5 để quản lý kết nối.")
        }
    }
    func windowWillClose(_ notification: Notification) { if !connected { stop() } }

    private func showFailure(_ reason: String) {
        clearControlHelp()
        failed = true
        closeTimer?.invalidate()
        closeTimer = nil
        control?.isHidden = true
        retry?.isHidden = false
        let code = ["-65555", "-65570"].first { reason.contains($0) }
        settings?.isHidden = code == nil
        retry?.frame = CGRect(x: code == nil ? 127 : 267, y: 22, width: code == nil ? 241 : 101, height: 38)
        if let code {
            titleField?.stringValue = L("Check Local Network access", "Kiểm tra quyền Mạng cục bộ")
            detailField?.stringValue = L(
                "macOS blocked AirPlay. In Privacy & Security → Local Network, allow MirrorGiaCay. Return here and click Try Again.",
                "macOS chặn đăng ký AirPlay. Vào Quyền riêng tư & Bảo mật → Mạng cục bộ, bật MirrorGiaCay rồi bấm Thử lại.")
            codeField?.stringValue = "Bonjour  \(code)"
            // A first-use prompt can finish a moment after the socket attempt.
            // Retry once after the user has had time to respond.
            if initialPermissionRequest, code == "-65570" {
                initialPermissionRequest = false
                permissionTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.retryNow() }
                }
            }
        } else {
            titleField?.stringValue = L("Couldn’t start AirPlay", "Không thể bật AirPlay")
            detailField?.stringValue = reason
            codeField?.stringValue = ""
        }
        #if !MIRRORGIACAY_UI_TESTS
        panel?.orderFront(nil)
        #endif
    }

    @objc private func retryNow() {
        guard active, failed, !connected else { return }
        permissionTimer?.invalidate()
        permissionTimer = nil
        initialPermissionRequest = false
        failed = false
        retryOnActivation = false
        titleField?.stringValue = L("Starting AirPlay…", "Đang bật AirPlay…")
        detailField?.stringValue = ""
        codeField?.stringValue = ""
        settings?.isHidden = true
        retry?.isHidden = true
        control?.isHidden = false
        Log.info("AirPlay receiver retrying on LAN")
        #if canImport(AirPlayLink)
        receiver?.start()
        #endif
    }

    @objc private func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
        retryOnActivation = NSWorkspace.shared.open(url)
    }

    @objc private func didReturn(_ notification: Notification) {
        if retryOnActivation { retryNow() }
    }

    private func waiting() {
        control?.isHidden = false
        clearControlHelp()
        titleField?.stringValue = L("Video and Sound on Mac", "Hình và tiếng trên máy Mac")
        detailField?.stringValue = L(
            "On iPhone, open Control Center, tap Screen Mirroring and choose the name below.",
            "Trên iPhone, mở Trung tâm điều khiển, chạm Phản chiếu màn hình rồi chọn tên bên dưới.")
        codeField?.stringValue = name
    }

    #if MIRRORGIACAY_UI_TESTS
    var showingHelpForTesting: Bool { showingControlHelp }
    func previewSender(model: String, address: Data) {
        connected = true
        productType = Self.senderProductType(model)
        peer = WiFiAddress.normalizedHost(address)
    }

    /// Exercise exactly the real panel while keeping the network and sender offline.
    func previewPanel(near phone: NSWindow, failure: String?) -> NSView? {
        if panel == nil {
            name = "MirrorGiaCay-ABCD"
            active = true
            buildPanel(near: phone)
        }
        if let failure { showFailure(failure) } else { waiting() }
        return panel?.contentView
    }
    #endif

    private func buildPanel(near phone: NSWindow) {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 392, height: 352),
                            styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "MirrorGiaCay · AirPlay"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.contentView = ReceiverSurface(frame: NSRect(x: 0, y: 0, width: 392, height: 352))
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.level = .floating
        self.panel = panel
        NotificationCenter.default.addObserver(self, selector: #selector(didReturn(_:)),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        guard let root = panel.contentView else { return }
        func label(y: CGFloat, h: CGFloat, size: CGFloat, bold: Bool = false) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: "")
            field.frame = CGRect(x: 22, y: y, width: 348, height: h)
            field.alignment = .center
            field.font = .systemFont(ofSize: size, weight: bold ? .bold : .regular)
            field.textColor = bold ? .labelColor : NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(white: dark ? 1 : 0, alpha: dark ? 0.83 : 0.76)
            }
            field.preferredMaxLayoutWidth = 348
            root.addSubview(field)
            return field
        }
        titleField = label(y: 207, h: 30, size: 21.5, bold: true)
        detailField = label(y: 133, h: 69, size: 13.5)
        let badge = ReceiverBadge(labelWithString: "")
        badge.frame = CGRect(x: 29, y: 82, width: 334, height: 48)
        badge.alignment = .center
        badge.font = .systemFont(ofSize: 19, weight: .semibold)
        badge.setAccessibilityLabel(L("Receiver name or code", "Tên bộ thu hoặc mã ghép đôi"))
        root.addSubview(badge)
        codeField = badge
        titleField?.stringValue = L("Starting AirPlay…", "Đang bật AirPlay…")
        func button(_ text: String, _ action: Selector, x: CGFloat, width: CGFloat, primary: Bool = false) -> GlassButton {
            let button = GlassButton(text, target: self, action: action, systemGlass: false)
            button.frame = CGRect(x: x, y: 22, width: width, height: 38)
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.focusRingType = .none
            button.setProminent(primary)
            root.addSubview(button)
            return button
        }
        _ = button(L("Stop", "Dừng"), #selector(stopNow), x: 24, width: 91)
        let center = button(L("Open iPhone Control Center", "Mở Trung tâm điều khiển"),
                            #selector(showControls), x: 127, width: 241, primary: true)
        center.isEnabled = canControl
        control = center
        let viewOnly = button(L("View Only", "Chỉ xem"), #selector(useViewOnly), x: 119, width: 154)
        viewOnly.frame.origin.y = 86
        viewOnly.isHidden = true
        self.viewOnly = viewOnly
        let privacy = button(L("Open Settings", "Mở cài đặt"), #selector(openSettings), x: 127, width: 128)
        privacy.isHidden = true
        settings = privacy
        let again = button(L("Try Again", "Thử lại"), #selector(retryNow), x: 267, width: 101, primary: true)
        again.isHidden = true
        retry = again
        let visible = (phone.screen ?? NSScreen.main)?.visibleFrame ?? phone.frame.insetBy(dx: -420, dy: -40)
        panel.setFrame(PhoneTyping.frame(for: panel.frame.size, near: phone.frame, on: visible), display: false)
        #if !MIRRORGIACAY_UI_TESTS
        panel.makeKeyAndOrderFront(nil)
        #endif
    }
}

/// The receiver uses the same wallpaper and native glass buttons as the phone.
/// The illustration is drawn at backing resolution and stays outside the video.
private final class ReceiverSurface: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let base = dark ? NSColor(srgbRed: 0.115, green: 0.12, blue: 0.16, alpha: 1)
                        : NSColor(srgbRed: 0.966, green: 0.976, blue: 1, alpha: 1)
        base.setFill()
        bounds.fill()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glow = NSGradient(colors: [NSColor.systemBlue.withAlphaComponent(dark ? 0.31 : 0.19),
                                            NSColor.systemIndigo.withAlphaComponent(0.13),
                                            NSColor.systemIndigo.withAlphaComponent(0)])!
            glow.draw(fromCenter: NSPoint(x: bounds.midX - 36, y: bounds.maxY), radius: 0,
                      toCenter: NSPoint(x: bounds.midX, y: bounds.maxY + 72), radius: 238, options: [])
        }
        func rounded(_ rect: CGRect, _ r: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        }
        let art = PhoneWallpaper.current().image
        let bezel = NSColor(srgbRed: 0.06, green: 0.07, blue: 0.11, alpha: 1)
        func display(_ frame: CGRect, radius: CGFloat, border: CGFloat) {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.shadowBlurRadius = 9
            shadow.shadowColor = .black.withAlphaComponent(0.23)
            shadow.set()
            rounded(frame.insetBy(dx: -0.8, dy: -0.8), radius + 0.8, .white.withAlphaComponent(0.7))
            NSGraphicsContext.restoreGraphicsState()
            rounded(frame, radius, bezel)
            NSGraphicsContext.saveGraphicsState()
            let screen = frame.insetBy(dx: border, dy: border)
            NSBezierPath(roundedRect: screen, xRadius: radius - border, yRadius: radius - border).addClip()
            NSGraphicsContext.current?.cgContext.draw(art, in: screen)
            NSGraphicsContext.restoreGraphicsState()
        }
        let silver = dark ? NSColor(white: 0.77, alpha: 1) : NSColor(white: 0.54, alpha: 1)
        display(CGRect(x: 137, y: 265, width: 105, height: 65), radius: 7, border: 3)
        rounded(CGRect(x: 179, y: 327, width: 21, height: 2), 1, bezel)
        rounded(CGRect(x: 127, y: 260, width: 125, height: 5), 2.5, silver)
        rounded(CGRect(x: 180, y: 262, width: 19, height: 3), 1.5, .black.withAlphaComponent(0.3))
        let glyph = NSImage(systemSymbolName: "airplayvideo", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white]))
        glyph?.draw(in: CGRect(x: 169, y: 281, width: 34, height: 30))
        display(CGRect(x: 218, y: 252, width: 32, height: 65), radius: 7, border: 2)
        rounded(CGRect(x: 229, y: 311, width: 10, height: 2.5), 1.25, bezel)
        rounded(CGRect(x: 228, y: 256, width: 12, height: 1.5), 0.75, .white)
        NSApp.applicationIconImage?.draw(in: CGRect(x: 224, y: 275, width: 20, height: 20))
    }
}

private final class ReceiverBadge: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        guard !stringValue.isEmpty else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 15, yRadius: 15)
        NSColor.systemBlue.withAlphaComponent(dark ? 0.13 : 0.08).setFill()
        path.fill()
        NSColor.systemBlue.withAlphaComponent(dark ? 0.22 : 0.15).setStroke()
        path.stroke()
        let pin = stringValue.allSatisfy(\.isNumber)
        let text = NSAttributedString(string: stringValue, attributes: [
            .font: pin ? NSFont.monospacedDigitSystemFont(ofSize: 23, weight: .semibold) : font!,
            .foregroundColor: dark ? NSColor(srgbRed: 0.55, green: 0.79, blue: 1, alpha: 1) :
                NSColor(srgbRed: 0.02, green: 0.32, blue: 0.75, alpha: 1),
            .kern: pin ? 4 : 0
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }
}
