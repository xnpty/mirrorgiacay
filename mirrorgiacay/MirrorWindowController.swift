import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// A single phone-shaped window. The toolbar joins the outside of the phone so its clock,
/// app controls, and Home indicator remain visible and touchable.
@MainActor
final class MirrorWindowController: NSWindowController, NSWindowDelegate {
    let capture = ScreenCapture()
    let remote = RemoteControl()
    /// The picture over Wi-Fi, while the cable is out.
    let wireless = WirelessSession()
    private let airPlay = AirPlaySession()
    var onShowConnection: (() -> Void)?
    private let mirror = MirrorView()
    private let surround = PhoneSurround()
    private let bar = PhoneBar()
    private var controlButton: BarButton!
    private var phoneButtons: [BarButton] = []
    private var barShown = true
    private var hideBarWork: DispatchWorkItem?
    private var turn: PhoneTurn?
    private var typingPanel: PhoneTyping?
    private var displayObservation: NSKeyValueObservation?
    private let installer = HelperInstaller()
    private let deviceInfo = DeviceInfoMonitor()
    private var dateTimer: Timer?
    private var liveName: String?

    /// Where the picture comes from right now.
    enum Source { case none, cable, wifi }
    private(set) var source = Source.none

    /// Cable or Wi-Fi, as picked when mirrorgiacay opened (or since, in the Device menu). nil until then: nothing
    /// connects before the choice.
    private(set) var connection: Connection?
    /// The last Wi-Fi state, for the messages.
    private var wifiState = WirelessSession.State.off
    /// With Wi-Fi chosen, what the cable shows: the iPhone is needed there once, to meet this Mac and to have its
    /// Wi-Fi switch turned on.
    private enum CableNews: Equatable { case nothing, untrusted, needsWiFiSwitch(udid: String, name: String), ready }
    private var cableNews = CableNews.nothing
    private var cableWatch: Task<Void, Never>?
    /// The phone on the cable that has been looked at (normalized UDID): once per plug-in.
    private var cableChecked: String?
    /// Wi-Fi was just turned on for the phone: say it can be unplugged once the picture is up.
    private var wifiJustSetUp = false
    /// The last iPhone seen on the cable: the one to look for on Wi-Fi. (Its UDID as usbmuxd spells it, its name.)
    private var knownPhone: (udid: String, name: String)? {
        get {
            guard let udid = UserDefaults.standard.string(forKey: "wifiPhoneUDID") else { return nil }
            return (udid, UserDefaults.standard.string(forKey: "wifiPhoneName") ?? "your iPhone")
        }
        set {
            UserDefaults.standard.set(newValue?.udid, forKey: "wifiPhoneUDID")
            UserDefaults.standard.set(newValue?.name, forKey: "wifiPhoneName")
        }
    }

    private(set) var keepOnTop = UserDefaults.standard.bool(forKey: "keepOnTop") {
        didSet { UserDefaults.standard.set(keepOnTop, forKey: "keepOnTop"); applyKeepOnTop() }
    }
    private(set) var controlEnabled = UserDefaults.standard.object(forKey: "controlEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(controlEnabled, forKey: "controlEnabled") }
    }
    var soundMuted = UserDefaults.standard.bool(forKey: "soundMuted") {
        didSet {
            UserDefaults.standard.set(soundMuted, forKey: "soundMuted")
            capture.soundVolume = soundMuted ? 0 : 1
            airPlay.setMuted(soundMuted)
        }
    }

    private var captureStarted = false

    /// Nothing connects until `use(_:)`: the choice of cable or Wi-Fi comes first.
    init() {
        let size = PhoneGeometry.outerSize(for: CGSize(width: 360, height: 779))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "mirrorgiacay"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // Clear, so only the phone (and the bar, while it shows) is drawn: the window takes the phone's shape, and
        // its shadow follows it.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.acceptsMouseMovedEvents = true
        window.contentView = PhoneWindowRoot()
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 240, height: 240)
        window.collectionBehavior = [.fullScreenAuxiliary]
        super.init(window: window)
        window.delegate = self
        buildContent()
        sizeWindow(keepLongSide: nil)
        window.centerOnBuiltInScreen()
        // Keep the content in the same place when opening a saved pre-rim window.
        let savedName = "mirrorgiacayGlassPhone"
        if UserDefaults.standard.object(forKey: "NSWindow Frame " + savedName) == nil,
           window.setFrameUsingName("mirrorgiacayPhone") {
            let old = window.frame
            let screen = CGSize(width: old.width, height: max(1, old.height - 38))
            window.setFrame(CGRect(origin: CGPoint(x: old.minX - PhoneGeometry.rim, y: old.minY - PhoneGeometry.rim),
                                   size: PhoneGeometry.outerSize(for: screen)), display: false)
        }
        window.setFrameAutosaveName(savedName)
        sizeWindow(keepLongSide: nil, animate: false)   // the saved frame keeps its place; the shape is the phone's
        setBar(visible: false, animated: false)
        applyKeepOnTop()
        wire()
    }

    /// Starts the cable's picture (macOS asks for Camera and Microphone access the first time). Safe to call again.
    private func startCapture() {
        guard !captureStarted else { return }
        captureStarted = true
        capture.start()
    }

    /// One line about the connection, for the welcome screen.
    var connectionSummary: (String, NSColor) {
        if connection == .wifi {
            if source == .wifi, liveName != nil { return ("\(modelName) is connected over Wi-Fi", .systemGreen) }
            switch cableNews {
            case .untrusted: return ("Unlock your iPhone and tap Trust if it asks", .systemYellow)
            case .needsWiFiSwitch: return ("Found your \(modelName). You'll turn on its Wi-Fi in a moment", .systemGreen)
            case .nothing, .ready: break
            }
            guard knownPhone != nil else { return ("Waiting for your iPhone on the cable…", .systemOrange) }
            switch wifiState {
            case .notFound: return ("Can't find your \(modelName) on Wi-Fi yet. Still looking…", .systemOrange)
            case .needsCable: return ("Plug your \(modelName) in with the cable once", .systemOrange)
            case .failed(_, let message): return (message, .systemRed)
            case .connecting: return ("Connecting to \(modelName) over Wi-Fi…", .systemYellow)
            default: return ("Looking for your \(modelName) on Wi-Fi…", .systemYellow)
            }
        }
        guard captureStarted else { return ("Getting ready…", .systemYellow) }
        switch capture.state {
        case .askingPermission: return ("Click OK when macOS asks for Camera and Microphone access", .systemYellow)
        case .permissionDenied: return ("Camera access is off: turn it on in System Settings > Privacy & Security > Camera", .systemRed)
        case .waitingForDevice: return ("Waiting for your iPhone…", .systemOrange)
        case .waitingForFrames: return ("Connecting to \(modelName)…", .systemYellow)
        case .live: return ("\(modelName) is connected", .systemGreen)
        case .failed(let message): return ("Couldn't show the iPhone: \(message)", .systemRed)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    private func buildContent() {
        guard let content = window?.contentView as? PhoneWindowRoot else { return }
        content.wantsLayer = true
        content.onPointer = { [weak self, weak content] point in
            guard let self, let content else { return }
            self.pointer(at: point.map { content.bounds.maxY - $0.y })
        }
        content.onLayout = { [weak self] in self?.layoutTrafficLights() }
        mirror.translatesAutoresizingMaskIntoConstraints = false
        mirror.remote = remote
        mirror.previewLayer.session = capture.session
        mirror.layer?.masksToBounds = true
        content.addSubview(mirror)

        let home = BarButton(["square.grid.3x3.fill", "square.grid.3x3"],
                             L("Home Screen (⌘1)", "Màn hình chính (⌘1)"),
                             target: self, action: #selector(pressHome))
        let switcher = BarButton(["iphone.app.switcher", "rectangle.portrait.on.rectangle.portrait", "square.on.square"],
                                 L("App Switcher (⌘2)", "Bộ chuyển đổi ứng dụng (⌘2)"),
                                 target: self, action: #selector(openAppSwitcher))
        phoneButtons = [home, switcher]
        controlButton = BarButton("hand.tap", L("Control iPhone (⌘K)", "Điều khiển iPhone (⌘K)"),
                                  target: self, action: #selector(toggleControl))
        let controls = NSStackView(views: [controlButton, home, switcher])
        controls.spacing = 20
        controls.orientation = .horizontal
        controls.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(controls)
        // The glass draws behind the unmodified phone view. All controls live
        // outside the phone, in a sibling view with a disjoint hit region.
        surround.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(surround, positioned: .below, relativeTo: mirror)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            mirror.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: PhoneGeometry.rim),
            mirror.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -PhoneGeometry.rim),
            mirror.topAnchor.constraint(equalTo: content.topAnchor, constant: PhoneGeometry.headroom),
            mirror.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -PhoneGeometry.rim),
            surround.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            surround.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            surround.topAnchor.constraint(equalTo: content.topAnchor),
            surround.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.bottomAnchor.constraint(equalTo: mirror.topAnchor),
            controls.centerYAnchor.constraint(equalTo: bar.centerYAnchor, constant: 1),
            controls.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
        ])
        refreshControlUI()
        layoutTrafficLights()
    }

    // MARK: Hovering the top edge

    private var lights: [NSButton] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
            window?.standardWindowButton($0)
        }
    }

    private func pointer(at distance: CGFloat?) {
        // The reveal threshold is a narrow strip at the top edge. Allow a few
        // extra points while visible so the controls don't flicker on the way up.
        let threshold = PhoneGeometry.headroom + (barShown ? 26 : 16)
        let nearTop = distance.map { (0...threshold).contains($0) } ?? false
        if nearTop && turn == nil {
            hideBarWork?.cancel()
            hideBarWork = nil
            setBar(visible: true, animated: true)
        } else if barShown, hideBarWork == nil {
            let work = DispatchWorkItem { [weak self] in
                self?.hideBarWork = nil
                self?.setBar(visible: false, animated: true)
            }
            hideBarWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
        }
    }

    private func setBar(visible: Bool, animated: Bool) {
        guard visible != barShown || !animated else { return }
        barShown = visible
        hideBarWork?.cancel()
        hideBarWork = nil
        let controls: [NSView] = [surround, bar] + lights
        let alpha: CGFloat = visible ? 1 : 0
        if visible {
            controls.forEach { $0.isHidden = false }
            surround.layoutSubtreeIfNeeded()
            layoutTrafficLights()
        }
        let duration = animated && window?.isVisible == true ? PhoneMotion.duration(visible ? 0.19 : 0.23) : 0
        surround.animateRim(visible: visible, duration: duration)
        if duration == 0 {
            controls.forEach { $0.alphaValue = alpha; $0.isHidden = !visible }
            window?.invalidateShadow()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            controls.forEach { $0.animator().alphaValue = alpha }
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.barShown == visible else { return }
                if !visible { controls.forEach { $0.isHidden = true } }
                self.window?.invalidateShadow()
            }
        })
    }

    /// The phone's model, the way the system names it while it connects ("iPhone 16 Plus"), rather than the
    /// name it was given: from the phone now, or the last one seen (before it has said which it is), else "iPhone".
    static let lastProductTypeKey = "lastProductType"
    private var modelName: String {
        let type = mirror.deviceInfo?.productType ?? UserDefaults.standard.string(forKey: Self.lastProductTypeKey)
        return DeviceSpec.modelName(productType: type) ?? "iPhone"
    }

    /// The phone's rounded corners, matched to the model and the window's size.
    private func updateCorners() {
        let short = min(mirror.bounds.width, mirror.bounds.height)
        guard short > 0 else { return }
        let radius = mirror.spec.windowCornerRadius(forShortSide: short)
        surround.phoneRadius = radius
        if abs(radius - mirror.cornerRadius) > 0.2 {
            mirror.cornerRadius = radius
            window?.invalidateShadow()
        }
    }

    private func targetFrame(keepLongSide: CGFloat?, turning: Bool = false) -> NSRect? {
        guard let window, mirror.videoSize.width > 0, mirror.videoSize.height > 0 else { return nil }
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let existing = PhoneGeometry.screenRect(window.frame)
        let longSide = keepLongSide ?? max(existing.width, existing.height)
        return PhoneGeometry.frame(video: mirror.videoSize, longSide: longSide, in: screen,
                                   from: window.frame, turning: turning)
    }

    private func resize(to frame: CGRect, animate: Bool) {
        guard let window else { return }
        // Do not enforce the previous orientation's minimum while exchanging width and height.
        window.contentMinSize = NSSize(width: 1, height: 1)
        if frame != window.frame {
            window.setFrame(frame, display: true, animate: animate && window.isVisible && !PhoneMotion.reduced)
        }
        let area = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        window.contentMinSize = PhoneGeometry.windowSize(video: mirror.videoSize, longSide: 1, in: area)
        window.contentView?.layoutSubtreeIfNeeded()
        updateCorners()
    }

    private func sizeWindow(keepLongSide: CGFloat?, animate: Bool = true) {
        guard let frame = targetFrame(keepLongSide: keepLongSide) else { return }
        resize(to: frame, animate: animate)
    }

    /// Keep AppKit's real traffic lights. Convert from window to title-bar coordinates
    /// because the title-bar height and the direction of its Y axis vary between releases.
    private func layoutTrafficLights() {
        guard let window, barShown else { return }
        for (index, button) in lights.enumerated() {
            guard let host = button.superview else { continue }
            let center = host.convert(NSPoint(x: 16 + CGFloat(index) * 22,
                                              y: window.frame.height - PhoneGeometry.headroom / 2 + 1), from: nil)
            let origin = NSPoint(x: (center.x - button.frame.width / 2).rounded(),
                                 y: (center.y - button.frame.height / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    func windowDidResize(_ notification: Notification) {
        updateCorners()
        layoutTrafficLights()
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        turn?.end()
        mirror.cancelInteractions()
        if !PhoneMotion.reduced {
            mirror.freeze(using: currentPicture())
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        mirror.unfreeze()
        updateCorners()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateDrawing() }
    func windowDidBecomeKey(_ notification: Notification) { updateDrawing() }
    func windowDidResignKey(_ notification: Notification) {
        mirror.cancelInteractions()
        updateDrawing()
    }
    func windowWillMiniaturize(_ notification: Notification) {
        turn?.end()
        setBar(visible: false, animated: false)
    }
    func windowWillClose(_ notification: Notification) {
        mirror.airPlayDisplay.stop()
        airPlay.stop(synchronous: true)
        typingPanel?.close()
        turn?.end()
        setBar(visible: false, animated: false)
    }

    private func updateDrawing() {
        guard let window else { return }
        mirror.direct.setWindow(visible: turn != nil || window.occlusionState.contains(.visible), focused: window.isKeyWindow)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let video = mirror.videoSize
        guard video.width > 0, video.height > 0 else { return frameSize }
        let fromWidth = (frameSize.width - PhoneGeometry.horizontalPadding) / video.width
        let fromHeight = (frameSize.height - PhoneGeometry.verticalPadding) / video.height
        let dx = abs(frameSize.width - sender.frame.width) / video.width
        let dy = abs(frameSize.height - sender.frame.height) / video.height
        let area = (sender.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        return PhoneGeometry.windowSize(video: video, longSide: (dx >= dy ? fromWidth : fromHeight) * max(video.width, video.height),
                                        in: area)
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        targetFrame(keepLongSide: max(newFrame.width, newFrame.height)) ?? newFrame
    }

    // MARK: Wiring

    private func wire() {
        capture.soundVolume = soundMuted ? 0 : 1
        capture.onStateChange = { [weak self] state in self?.captureStateChanged(state) }
        capture.onVideoSizeChange = { [weak self] size, old, new in
            guard self?.connection == .cable else { return }
            self?.videoSizeChanged(size, old: old, new: new)
        }
        deviceInfo.onUpdate = { [weak self] info in
            if let type = info.productType { UserDefaults.standard.set(type, forKey: Self.lastProductTypeKey) }
            if let version = info.productVersion { UserDefaults.standard.set(version, forKey: PhoneWallpaper.versionKey) }
            self?.mirror.deviceInfo = info
            self?.updateTitle()
            self?.updateCorners()   // the model decides how round the corners are
        }
        let probe = remote.probe
        capture.onFrame = { time, buffer in probe.frame(at: time, buffer: buffer) }
        let direct = mirror.direct
        let statusBar = mirror.statusBar
        capture.onSampleBuffer = { sampleBuffer in
            guard direct.wantsFrame() else { return }   // window hidden, or behind another app and this frame is extra
            statusBar.paint(sampleBuffer)   // the real time and battery go into the frame before it's shown
            direct.enqueue(sampleBuffer)
        }
        UserDefaults.standard.register(defaults: ["directDisplay": true])   // measured: shown ~12 ms after arrival
        mirror.usesDirectDisplay = UserDefaults.standard.directDisplay
        let mirrorView = mirror
        displayObservation = UserDefaults.standard.observe(\.directDisplay, options: [.new]) { _, _ in
            DispatchQueue.main.async { mirrorView.usesDirectDisplay = UserDefaults.standard.directDisplay }
        }
        // Wi-Fi: the same drawing path as the cable's direct display. The phone shows its real status bar over Wi-Fi,
        // so nothing is painted into these frames.
        wireless.wantsFrame = { direct.wantsFrame() }
        wireless.onSampleBuffer = { sampleBuffer in
            direct.enqueue(sampleBuffer)
        }
        wireless.onFrame = { time, buffer in probe.frame(at: time, buffer: buffer) }
        wireless.onVideoSizeChange = { [weak self] size, old, new in
            guard let self, self.source == .wifi || self.wireless.isRunning else { return }
            self.videoSizeChanged(size, old: old, new: new)
        }
        wireless.onStateChange = { [weak self] state in self?.wirelessStateChanged(state) }
        wireless.onDeviceChange = { [weak self] _ in self?.remote.wirelessDeviceChanged() }
        wireless.onStatus = { [weak self] text in self?.mirror.toast(text) }
        let session = wireless
        airPlay.onControlCenter = { [weak self] in self?.openControlCenter() }
        airPlay.onProblem = { [weak self] message in self?.mirror.toast(message) }
        airPlay.onPicture = { [weak self] sample, old, pixel, first in
            guard let self else { return }
            if first {
                session.externalVideo = true
                self.source = .wifi
                self.mirror.usesDirectDisplay = true
                self.mirror.isLive = true
                self.mirror.airPlayDisplay.start(on: self.mirror, probe: probe)
                self.window?.makeKeyAndOrderFront(nil)
                self.window?.makeFirstResponder(self.mirror)
                self.updateTitle()
            }
            let size = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
            if first || size != self.mirror.videoSize { self.videoSizeChanged(size, old: old, new: pixel) }
            guard first || direct.isVisible else { return }
            self.mirror.airPlayDisplay.submit(sample)
        }
        airPlay.onStop = { [weak self] hadVideo in
            guard let self else { return }
            self.mirror.airPlayDisplay.stop()
            self.wireless.externalVideo = false
            guard hadVideo, self.connection == .wifi else { return }
            if self.wireless.isRunning, self.wireless.device != nil, case .live = self.wifiState {
                // The image stream will reopen on the existing trusted link.
                // Leave the keyboard and control channels in place.
                self.mirror.direct.layer.flushAndRemoveImage()
                return
            }
            self.source = .none
            self.mirror.isLive = false
            self.stopWireless()
            self.wifiWaiting()
        }
        remote.wirelessDevice = { session.device }
        deviceInfo.wirelessLockdown = { session.openLockdown() }
        remote.onStateChange = { [weak self] state in
            self?.airPlay.canControl = state.isReady
            if !state.isReady { self?.typingPanel?.close() }
            self?.refreshControlUI()
        }
        mirror.onComposeText = { [weak self] text in self?.presentTextEditor(text) }
        remote.onTextCopied = { [weak self] in
            self?.mirror.toast(L("Copied. Long-press the field and choose Paste.",
                                 "Đã chép. Nhấn giữ ô nhập rồi chọn Dán."))
        }
        remote.onHelperMissing = { [weak self] in self?.offerHelperSetup() }
        installer.onFinish = { [weak self] ok, message in self?.helperSetupFinished(ok: ok, message: message) }
        installer.onStep = { [weak self] step in
            guard let self else { return }
            if step != "Done" { self.mirror.toast(step) }
            self.refreshControlUI()
        }
        remote.onDeveloperModeOff = { [weak self] in self?.explainDeveloperMode() }
        remote.onToast = { [weak self] text in self?.mirror.toast(text) }
        remote.onGestureUnavailable = { [weak self] which in self?.gestureUnavailable(which) }
        captureStateChanged(capture.state)
    }

    private func videoSizeChanged(_ size: CGSize, old: CVPixelBuffer?, new: CVPixelBuffer) {
        guard let window, size.width > 0, size.height > 0 else { return }
        turn?.end()
        let rotated = (size.width > size.height) != (mirror.videoSize.width > mirror.videoSize.height)
        let previous = PhoneGeometry.screenRect(window.frame)
        let longSide = max(previous.width, previous.height)
        let oldRadius = mirror.cornerRadius
        if rotated { mirror.cancelInteractions() }
        mirror.videoSize = size
        guard let frame = targetFrame(keepLongSide: longSide, turning: rotated) else { return }
        guard rotated else { resize(to: frame, animate: mirror.isLive); return }

        let initial = remote.orientation
        if mirror.isLive, window.isVisible, window.isKeyWindow, !window.inLiveResize,
           window.attachedSheet == nil, !PhoneMotion.reduced,
           !ConnectionChooser.isShowing(on: window), !OfferSheet.isShowing(on: window),
           window.occlusionState.contains(.visible) {
            // Switch the real view once, under a pair of rotating snapshots. Until the
            // turn completes, the mouse cannot accidentally hit a newly positioned app.
            turn = PhoneTurn(owner: window, to: frame, radius: oldRadius, old: old, new: new) { [weak self] in
                guard let self else { return }
                self.turn = nil
                self.mirror.isTurning = false
                self.updateDrawing()
            }
        }
        if let turn {
            mirror.isTurning = true
            setBar(visible: false, animated: false)
            turn.present(oldOrientation: initial, waitForDirection: remote.state.isReady && !remote.usesWDA)
        }
        remote.screenGeometryChanged { [weak turn] orientation in
            turn?.play(from: initial, to: orientation)
        }
        resize(to: frame, animate: false)
    }

    private func captureStateChanged(_ state: ScreenCapture.State) {
        guard connection != nil else {
            mirror.isLive = false
            mirror.showGlass()
            return
        }
        guard connection != .wifi else {   // the cable's picture is on hold
            if source != .wifi { wifiWaiting() }
            refreshControlUI()
            return
        }
        stopWireless()
        switch state {
        case .askingPermission:
            mirror.isLive = false
            mirror.showEmptyState(symbol: "hand.raised", title: L("Allow Camera Access", "Cho phép truy cập camera"),
                                  detail: L("macOS needs Camera access to show your iPhone over USB.", "macOS cần quyền truy cập camera để hiển thị màn hình iPhone qua USB."), busy: true)
        case .permissionDenied:
            mirror.isLive = false
            mirror.showEmptyState(symbol: "video.slash", title: L("Camera Access Is Off", "Camera chưa được cấp quyền"),
                                  detail: L("Allow mirrorgiacay in System Settings › Privacy & Security › Camera, then reopen the app.", "Cho phép mirrorgiacay trong Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Camera rồi mở lại ứng dụng."),
                                  button: (L("Camera Settings", "Cài đặt camera"), {
                                      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                                  }))
        case .waitingForDevice:
            mirror.isLive = false
            source = .none
            if connection == .cable {
                mirror.showEmptyState(symbol: "cable.connector", title: L("Connect Your iPhone", "Kết nối iPhone"),
                                      detail: L("Connect your iPhone with a USB cable. Unlock it and tap Trust if asked.", "Kết nối iPhone bằng cáp USB. Mở khóa và chọn Tin cậy nếu được hỏi."),
                                      button: (L("Use Wi-Fi", "Dùng Wi-Fi"), { [weak self] in self?.use(.wifi) }), busy: true)
            } else {
                mirror.showGlass()   // the choice card is on top
            }
            window?.title = "mirrorgiacay"
            liveName = nil
            remote.setEnabled(false, phoneUDID: nil)
            deviceInfo.stop()
            mirror.deviceInfo = nil
        case .waitingForFrames:
            mirror.isLive = false
            mirror.showConnecting(to: modelName)
        case .live(let name):
            mirror.isLive = true
            sizeWindow(keepLongSide: nil)
            source = .cable
            liveName = name
            updateTitle()
            rememberPhone(name: name)
            if let udid = capture.deviceUniqueID { deviceInfo.start(udid: udid) }
            window?.makeFirstResponder(mirror)
            remote.setEnabled(controlEnabled, phoneUDID: capture.deviceUniqueID)
        case .failed(let message):
            mirror.isLive = false
            mirror.showEmptyState(symbol: "iphone.slash", title: L("Unable to Connect", "Không thể kết nối"),
                                  detail: message, button: (L("Try Again", "Thử lại"), { [weak self] in self?.capture.reconnect() }))
        }
        refreshControlUI()
    }

    // MARK: Wi-Fi

    /// Remembers the phone on the cable (as usbmuxd spells its UDID): it's the one to look for on Wi-Fi later.
    private func rememberPhone(name: String) {
        guard let unique = capture.deviceUniqueID else { return }
        let wanted = RemoteControl.normalize(unique)
        Task.detached {
            let devices = (try? USBMux.listDevices()) ?? []
            guard let device = devices.first(where: { RemoteControl.normalize($0.udid) == wanted }) else { return }
            await MainActor.run { [weak self] in self?.knownPhone = (device.udid, name) }
        }
    }

    /// Cable or Wi-Fi: from the card mirrorgiacay opens with, the Device menu, or the welcome screen.
    func use(_ choice: Connection) {
        if let window { ConnectionChooser.remove(from: window) }
        guard choice != connection else { return }
        turn?.end()
        mirror.cancelInteractions()
        let switching = connection != nil
        connection = choice
        if choice == .cable { airPlay.stop() }
        Connection.last = choice
        Log.info("connection: \(choice == .cable ? "cable" : "Wi-Fi")")
        remote.wirelessOnly = choice == .wifi
        if choice == .cable {
            stopCableWatch()
            stopWireless()
            capture.onHold = false
            startCapture()
        } else {
            capture.onHold = true
        }
        captureStateChanged(capture.state)
        if choice == .wifi && AirPlaySession.available { openAirPlay() }
        if switching { mirror.toast(choice == .cable ? L("Using USB", "Đã chọn USB") : L("Using Wi-Fi", "Đã chọn Wi-Fi")) }
    }

    @objc func connectWithCable() { use(.cable) }
    @objc func connectOverWiFi() {
        if connection == .wifi { openAirPlay() }
        else { use(.wifi) }
    }

    /// When mirrorgiacay opens, and from the cable button: Cable or Wi-Fi?
    @objc func askHowToConnect() {
        guard let window, window.attachedSheet == nil, !OfferSheet.isShowing(on: window) else { return }
        let current = connection
        let suggestion = current ?? (knownPhone != nil ? .wifi : Connection.last ?? .cable)
        ConnectionChooser.show(on: window, suggested: suggestion,
                               cancellable: current != nil) { [weak self] choice in
            guard let self else { return }
            if choice == .wifi { self.connectOverWiFi() }
            else if let choice { self.use(choice) }
            self.window?.makeFirstResponder(self.mirror)
        }
    }

    /// Wi-Fi chosen, no Wi-Fi picture yet: look for the phone on Wi-Fi, and watch the cable in case it's needed there
    /// first.
    private func wifiWaiting() {
        mirror.isLive = false
        source = .none
        window?.title = "mirrorgiacay"
        liveName = nil
        remote.setEnabled(false, phoneUDID: nil)
        deviceInfo.stop()
        mirror.deviceInfo = nil
        startWireless()
        watchCable()
        showWiFiWaiting()
    }

    /// Wi-Fi is used even with the cable plugged in: the cable may only be charging.
    private func startWireless() {
        guard connection == .wifi, let phone = knownPhone, !wireless.isRunning else { return }
        wireless.start(udid: phone.udid, name: phone.name)
    }

    private func stopWireless() {
        guard wireless.isRunning else { return }
        wireless.stop()
        wifiState = .off
        AirDropRadio.shared.setMirroringOverWiFi(false)
        if source == .wifi { source = .none }
        mirror.usesDirectDisplay = UserDefaults.standard.directDisplay
        remote.wirelessDeviceChanged()
    }

    private func wirelessStateChanged(_ state: WirelessSession.State) {
        guard connection == .wifi else { return }
        wifiState = state
        if airPlay.streaming {
            if case .live(let name) = state {
                liveName = name
                remote.setEnabled(controlEnabled, phoneUDID: knownPhone?.udid)
                remote.wirelessDeviceChanged()
            }
            refreshControlUI()
            return
        }
        switch state {
        case .off:
            return
        case .live(let name):
            source = .wifi
            mirror.usesDirectDisplay = true   // the capture preview layer has nothing to show over Wi-Fi
            mirror.isLive = true
            sizeWindow(keepLongSide: nil)
            liveName = name
            updateTitle()
            if let window, !ConnectionChooser.isShowing(on: window) { window.makeFirstResponder(mirror) }
            if let phone = knownPhone {
                deviceInfo.start(udid: phone.udid)
                remote.setEnabled(controlEnabled, phoneUDID: phone.udid)
            }
            remote.wirelessDeviceChanged()
            AirDropRadio.shared.setMirroringOverWiFi(true)
            if wifiJustSetUp {
                wifiJustSetUp = false
                mirror.toast(L("Wi-Fi connected. You can unplug the cable.", "Đã kết nối Wi-Fi. Bạn có thể rút cáp."))
            }
        case .connecting:
            if source == .wifi {
                mirror.toast(L("Reconnecting to Wi-Fi…", "Đang kết nối lại Wi-Fi…"))
                leaveWiFiPicture()
            }
            showWiFiWaiting()
        case .searching, .notFound, .needsCable, .failed:
            if source == .wifi { leaveWiFiPicture() }
            showWiFiWaiting()
        }
        refreshControlUI()
    }

    /// The Wi-Fi picture went away (the session keeps looking).
    private func leaveWiFiPicture() {
        source = .none
        mirror.isLive = false
        window?.title = "mirrorgiacay"
        AirDropRadio.shared.setMirroringOverWiFi(false)
    }

    /// The message while there's no Wi-Fi picture. What the cable shows comes first (the phone is needed there), then
    /// how the Wi-Fi search is going.
    private func showWiFiWaiting() {
        guard connection == .wifi, source != .wifi else { return }
        let useCable: (String, () -> Void) = (L("Use USB", "Dùng USB"), { [weak self] in self?.use(.cable) })
        switch cableNews {
        case .untrusted:
            mirror.showEmptyState(symbol: "iphone", title: L("Unlock Your iPhone", "Mở khóa iPhone"),
                                  detail: L("If your iPhone asks whether to trust this Mac, tap Trust.", "Chọn Tin cậy nếu iPhone hỏi bạn có tin cậy máy Mac này không."),
                                  busy: true)
            return
        case .needsWiFiSwitch(let udid, _):
            mirror.showEmptyState(symbol: "wifi", title: L("Enable Wi-Fi for \(modelName)?", "Bật Wi-Fi cho \(modelName)?"),
                                  detail: L("This enables “Show this iPhone when on Wi-Fi” on the Mac. You can then mirror over the same network without a cable.", "Thao tác này bật “Hiển thị iPhone này khi dùng Wi-Fi” trên máy Mac. Sau đó bạn có thể phản chiếu qua cùng mạng Wi-Fi mà không cần cáp."),
                                  button: (L("Turn On Wi-Fi", "Bật Wi-Fi"), { [weak self] in self?.enableWiFiOnPhone(udid: udid) }))
            return
        case .nothing, .ready:
            break
        }
        guard knownPhone != nil else {
            mirror.showEmptyState(symbol: "wifi", title: L("Looking for iPhone", "Đang tìm iPhone"),
                                  detail: L("Unlock your paired iPhone on the same Wi-Fi. For a new phone, use USB once and tap Trust.", "Mở khóa iPhone đã ghép đôi và dùng cùng mạng Wi-Fi. Với máy mới, kết nối USB một lần rồi chọn Tin cậy."),
                                  button: useCable, busy: true)
            return
        }
        switch wifiState {
        case .off, .searching, .live:
            // "Connecting to" from the start, while it looks.
            mirror.showConnecting(to: modelName)
        case .notFound:
            mirror.showEmptyState(symbol: "iphone", title: L("iPhone Not Found", "Không tìm thấy iPhone"),
                                  detail: L("Unlock your \(modelName) nearby and connect it to the same Wi-Fi network as this Mac. If it still doesn’t appear, connect it via USB.", "Đặt \(modelName) ở gần, mở khóa và kết nối với cùng mạng Wi-Fi trên máy Mac. Nếu vẫn không thấy, hãy thử cáp USB."),
                                  button: useCable, busy: true)
        case .needsCable:
            mirror.showEmptyState(symbol: "cable.connector", title: L("Set Up Wi-Fi", "Thiết lập Wi-Fi"),
                                  detail: L("Pair with this Mac using a USB cable. Unlock your iPhone and tap Trust.", "Ghép đôi với máy Mac này bằng cáp USB. Mở khóa iPhone và chọn Tin cậy."),
                                  button: useCable, busy: true)
        case .connecting:
            mirror.showConnecting(to: modelName)
        case .failed(_, let message):
            mirror.showEmptyState(symbol: "iphone.slash", title: L("Unable to Connect", "Không thể kết nối"),
                                  detail: message, button: useCable)
        }
    }

    // MARK: Wi-Fi: the cable, once

    /// Wi-Fi chosen, no Wi-Fi picture: every 1.5 s, see whether the iPhone is on the cable, and if so whether this Mac
    /// knows it and its Wi-Fi switch is on. usbmuxd and lockdown only: no picture, no Camera access.
    private func watchCable() {
        guard cableWatch == nil else { return }
        cableWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.connection == .wifi else { return }
                if self.source != .wifi { await self.checkCable() }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func stopCableWatch() {
        cableWatch?.cancel()
        cableWatch = nil
        cableChecked = nil
        cableNews = .nothing
    }

    /// macOS can already know this iPhone over Wi-Fi, even on a first launch.
    /// Never choose between multiple visible network devices on the user's behalf.
    nonisolated static func finderPhone(in devices: [USBMux.Device]) -> USBMux.Device? {
        let network = devices.filter { $0.connectionType == "Network" && !$0.udid.isEmpty }
        return network.count == 1 ? network.first : nil
    }

    private func checkCable() async {
        let wanted = knownPhone.map { RemoteControl.normalize($0.udid) }
        let (found, nearby) = await Task.detached { () -> (USBMux.Device?, USBMux.Device?) in
            let devices = (try? USBMux.listDevices()) ?? []
            let usb = devices.filter { $0.connectionType == "USB" }
            let found = usb.first { RemoteControl.normalize($0.udid) == wanted } ?? usb.first
            if found == nil, wanted == nil, let network = Self.finderPhone(in: devices),
               (try? USBMux.readPairRecord(udid: network.udid)) != nil {
                return (nil, network)
            }
            return (found, nil)
        }.value
        guard connection == .wifi, !Task.isCancelled, source != .wifi else { return }
        guard let device = found else {
            cableChecked = nil
            setCableNews(.nothing)
            if let nearby, knownPhone == nil {
                knownPhone = (nearby.udid, "iPhone")
                startWireless()
                showWiFiWaiting()
            }
            return
        }
        let id = RemoteControl.normalize(device.udid)
        guard id != cableChecked else { return }
        let phone = await Task.detached { () -> (name: String, wifiOn: Bool?)? in
            guard let lockdown = try? Lockdown(device: device) else { return nil }   // not trusted yet, or locked
            defer { lockdown.close() }
            let name = (try? lockdown.value(key: "DeviceName")) as? String
            return (name ?? "your iPhone", lockdown.wifiConnectionsEnabled())
        }.value
        guard connection == .wifi, !Task.isCancelled, source != .wifi else { return }
        guard let phone else { setCableNews(.untrusted); return }
        cableChecked = id
        if let known = knownPhone, RemoteControl.normalize(known.udid) != id { stopWireless() }   // a different iPhone
        knownPhone = (device.udid, phone.name)
        if phone.wifiOn == false {
            Log.info("Wi-Fi: the iPhone on the cable has Show this iPhone when on Wi-Fi off")
            setCableNews(.needsWiFiSwitch(udid: device.udid, name: phone.name))
        } else {
            setCableNews(.ready)
            startWireless()
        }
    }

    private func setCableNews(_ news: CableNews) {
        guard news != cableNews else { return }
        cableNews = news
        showWiFiWaiting()
    }

    /// Turns on the phone's "Show this iPhone when on Wi-Fi", over the cable. Only when the user clicks Turn On Wi-Fi.
    private func enableWiFiOnPhone(udid: String) {
        let wanted = RemoteControl.normalize(udid)
        mirror.showEmptyState(symbol: "wifi", title: L("Turning On Wi-Fi…", "Đang bật Wi-Fi…"), detail: L("Keep your iPhone connected via USB.", "Hãy giữ kết nối USB với iPhone."), busy: true)
        Task.detached { [weak self] in
            var failure: String?
            do {
                guard let device = try USBMux.listDevices().first(where: { $0.connectionType == "USB" && RemoteControl.normalize($0.udid) == wanted }) else {
                    throw NativeError("the iPhone isn't on the cable")
                }
                let lockdown = try Lockdown(device: device)
                defer { lockdown.close() }
                try lockdown.enableWiFiConnections()
                Log.info("Wi-Fi: turned on Show this iPhone when on Wi-Fi (the user clicked Turn On)")
            } catch {
                failure = error.localizedDescription
            }
            let failed = failure
            await MainActor.run { [weak self] in
                guard let self, self.connection == .wifi else { return }
                if let failed {
                    self.cableChecked = nil   // look again
                    self.cableNews = .nothing
                    self.mirror.toast("Couldn't turn on Wi-Fi: \(failed)")
                    self.showWiFiWaiting()
                } else {
                    self.cableNews = .ready
                    self.wifiJustSetUp = true
                    self.stopWireless()   // start over, so it finds the phone straight away
                    self.startWireless()
                    self.showWiFiWaiting()
                }
            }
        }
    }

    // MARK: Cable / Wi-Fi indicator and the Wi-Fi offers

    @objc func offerAirDropPause() {
        guard let window, window.attachedSheet == nil, !OfferSheet.isShowing(on: window),
              !ConnectionChooser.isShowing(on: window) else { return }
        let needsPassword = !AirDropRadio.ruleWorks()
        OfferSheet.show(on: window, symbol: "wifi", tint: .systemTeal, title: "Make Wi-Fi mirroring smooth?",
                        message: "Your Mac's AirDrop radio briefly borrows the Wi-Fi about twice a second, which makes the picture stutter. mirrorgiacay can pause it while you mirror over Wi-Fi.",
                        points: [
                            .init(symbol: "sparkles", text: "A smooth picture, without the hiccups"),
                            .init(symbol: "arrow.uturn.backward.circle", text: "Stays off while mirrorgiacay is open, and comes back on when you quit. AirDrop and Handoff pause until then."),
                            .init(symbol: needsPassword ? "lock" : "checkmark.circle",
                                  text: needsPassword ? "macOS asks for your password once" : "Already allowed on this Mac: no password needed"),
                        ],
                        primary: "Make It Smooth") { [weak self] yes in
            UserDefaults.standard.set(true, forKey: AirDropRadio.offerKey)
            guard yes else {
                Log.info("AirDrop radio: offer declined")
                self?.mirror.toast("OK. You can change this any time in the Device menu.")
                return
            }
            // After the sheet has gone, so macOS's password box isn't stacked on it.
            DispatchQueue.main.async { self?.enableAirDropPause() }
        }
    }

    private func enableAirDropPause() {
        if !AirDropRadio.ruleWorks() {
            if case .failure(let error) = AirDropRadio.installRule() {
                if error.localizedDescription != "CANCELLED" {
                    Log.error("AirDrop radio: setup failed: \(error.localizedDescription)")
                    mirror.toast("Couldn't set that up: \(error.localizedDescription)")
                } else {
                    mirror.toast("Nothing changed. The AirDrop radio stays on.")
                }
                return
            }
        }
        AirDropRadio.shared.isWanted = true
        mirror.toast(source == .wifi ? "AirDrop radio paused while mirroring over Wi-Fi" : "The AirDrop radio will pause while mirroring over Wi-Fi")
        refreshControlUI()
    }

    @objc func toggleAirDropPause() {
        if AirDropRadio.shared.isWanted {
            AirDropRadio.shared.isWanted = false
            mirror.toast("AirDrop radio stays on. The Wi-Fi picture may stutter a little.")
            refreshControlUI()
        } else {
            offerAirDropPause()
        }
    }

    /// Before the app quits: the phone stops sharing its screen, and the AirDrop radio is back on.
    func prepareToQuit() {
        turn?.end()
        mirror.airPlayDisplay.stop()
        airPlay.stop(synchronous: true)
        mirror.cancelInteractions()
        wireless.stopNow()
        AirDropRadio.shared.resumeBeforeQuit()
    }

    private func refreshControlUI() {
        guard controlButton != nil else { return }
        if !mirror.isLive { turn?.end() }
        let state = remote.state
        var (color, tip): (NSColor, String)
        switch state {
        case .off: (color, tip) = (.secondaryLabelColor, "Control is off. Click to control the iPhone (⌘K).")
        case .noPhone: (color, tip) = (.systemOrange, "Control: waiting for the iPhone.")
        case .helperNotRunning(let why): (color, tip) = (.systemOrange, "Control isn't running: \(why). Retrying…")
        case .connecting: (color, tip) = (.systemYellow, "Control: connecting…")
        case .ready(let ios):
            let engine = RemoteControl.Engine.current.title
            (color, tip) = (.systemGreen, "Control is on (\(engine) engine\(ios.map { ", iOS \($0)" } ?? "")). Click to turn off (⌘K).")
        case .failed(let m): (color, tip) = (.systemRed, "Control problem: \(m)")
        }
        if installer.isRunning { (color, tip) = (.systemYellow, "Setting up the Python engine: \(installer.currentStep ?? "starting…")") }
        else if remote.helperMissing { tip = "The Python engine isn't set up yet. Click to set it up." }
        controlButton.tint = color
        controlButton.image = NSImage(systemSymbolName: state == .off ? "hand.tap" : "hand.tap.fill", accessibilityDescription: tip)
        controlButton.toolTip = tip
        // Like Apple's: nothing to see while control just works. The hand shows when control needs a look, and
        // never before there's a picture.
        controlButton.isHidden = !mirror.isLive || (state.isReady && !installer.isRunning)
        for b in phoneButtons {
            b.looksEnabled = mirror.isLive && state.isReady
        }
    }

    private func applyKeepOnTop() {
        window?.level = keepOnTop ? .floating : .normal
        if controlButton != nil { refreshControlUI() }
    }

    /// The device's model, and today's date on the phone: an iPhone's status bar has no room for it.
    private func updateTitle() {
        guard liveName != nil else { return }
        var title = modelName + (source == .wifi ? "  ·  Wi-Fi" : source == .cable ? "  ·  Cable" : "")
        if let info = mirror.deviceInfo, mirror.showsRealStatusBar, mirror.spec.kind == .phone {
            let f = DateFormatter()
            f.timeZone = info.timeZone
            f.locale = info.locale
            f.setLocalizedDateFormatFromTemplate("EEEdMMM")
            title += "  ·  " + f.string(from: Date().addingTimeInterval(info.clockOffset))
        }
        if window?.title != title { window?.title = title }
        if dateTimer == nil {
            dateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { self?.updateTitle() }
            }
        }
    }

    @objc func toggleRealStatusBar() {
        mirror.showsRealStatusBar.toggle()
        updateTitle()
        mirror.toast(mirror.showsRealStatusBar ? "Showing the iPhone's real time and battery"
                                               : "Showing iOS's own 9:41 status bar")
    }

    // MARK: Actions (also reached from the menu bar)

    @objc func composeText() { presentTextEditor("") }

    private func presentTextEditor(_ initial: String) {
        guard let window, mirror.isLive, remote.state.isReady else { return }
        if let panel = typingPanel {
            panel.window?.makeKeyAndOrderFront(nil)
            if !initial.isEmpty { panel.editor.insertText(initial, replacementRange: panel.editor.selectedRange()) }
            return
        }
        let session = remote.textSession
        let panel = PhoneTyping(initial: initial, clipboardOnly: remote.needsKeyboardComposer) { [weak self] text in
            guard let self else { return }
            self.typingPanel = nil
            if let text, self.mirror.isLive { self.remote.sendDraft(text, session: session) }
            self.window?.makeFirstResponder(self.mirror)
        }
        typingPanel = panel
        panel.present(nextTo: window)
    }

    @objc func pressHome() { remote.press(.home) }
    @objc func openAppSwitcher() { remote.openAppSwitcher(hasHomeButton: mirror.spec.hasHomeButton) }
    @objc func openSpotlight() { remote.openSpotlight() }
    @objc func openControlCenter() { remote.openControlCenter(hasHomeButton: mirror.spec.hasHomeButton) }
    @objc func volumeUp() { remote.press(.volumeUp) }
    @objc func volumeDown() { remote.press(.volumeDown) }
    @objc func lockPhone() { remote.lockPhone() }

    /// The system handles authentication for a locked session.
    /// Keep the current connection until the user explicitly elects to switch.
    static var appleMirroringURL: URL? {
        guard #available(macOS 15, *) else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ScreenContinuity")
    }

    @objc func useAppleMirroring() {
        guard let window, window.attachedSheet == nil else { return }
        let system = Self.appleMirroringURL
        let alert = NSAlert()
        alert.messageText = L("Use a locked iPhone", "Dùng iPhone khi đang khóa")
        alert.informativeText = L(
            "mirrorgiacay needs an unlocked iPhone. You can hand off to the system's locked mode on macOS 15 or later with Apple silicon or an Intel Mac with a T2 chip. Use the same Apple Account, with Wi-Fi and Bluetooth on. Switching modes pauses this connection.",
            "mirrorgiacay cần iPhone đã mở khóa. Có thể chuyển sang chế độ của hệ thống để dùng máy đang khóa trên macOS 15 trở lên với Apple silicon hoặc Mac Intel có chip T2. Dùng cùng Tài khoản Apple, bật Wi-Fi và Bluetooth. Kết nối hiện tại sẽ tạm dừng khi chuyển chế độ.")
        if system != nil { alert.addButton(withTitle: L("Switch to System Mode", "Chuyển sang chế độ hệ thống")) }
        alert.addButton(withTitle: L("Cancel", "Hủy")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("Requirements…", "Yêu cầu hệ thống…"))
        alert.beginSheetModal(for: window) { [weak self] answer in
            if answer == (system == nil ? .alertSecondButtonReturn : .alertThirdButtonReturn) {
                NSWorkspace.shared.open(URL(string: L("https://support.apple.com/120421",
                                                       "https://support.apple.com/vi-vn/120421"))!)
                return
            }
            guard let self, let system, answer == .alertFirstButtonReturn else { return }
            NSWorkspace.shared.openApplication(at: system, configuration: .init()) { [weak self] app, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard app != nil, error == nil else {
                        self.mirror.toast(L("Couldn't start system mode.", "Không thể mở chế độ hệ thống."))
                        return
                    }
                    self.pauseForSystemMirroring()
                }
            }
        }
    }

    private func pauseForSystemMirroring() {
        turn?.end()
        mirror.cancelInteractions()
        connection = nil
        airPlay.stop()
        stopCableWatch()
        remote.setEnabled(false, phoneUDID: nil)
        stopWireless()
        capture.onHold = true
        source = .none
        deviceInfo.stop()
        mirror.deviceInfo = nil
        liveName = nil
        mirror.isLive = false
        mirror.showGlass()
        window?.title = "mirrorgiacay"
        askHowToConnect()
        window?.orderBack(nil)
    }

    @objc func reconnect() {
        if airPlay.streaming { airPlay.stop(); return }
        if connection == .wifi {
            stopWireless()
            cableChecked = nil
            wifiWaiting()
        } else if connection == .cable {
            capture.reconnect()
        }
    }

    @objc func toggleKeepOnTop() {
        keepOnTop.toggle()
        mirror.toast(keepOnTop ? "mirrorgiacay stays on top of other windows" : "mirrorgiacay no longer stays on top")
    }

    @objc func toggleControl() {
        if controlEnabled, remote.helperMissing { offerHelperSetup(); return }
        if controlEnabled { mirror.cancelInteractions() }
        controlEnabled.toggle()
        if case .live = capture.state {
            remote.setEnabled(controlEnabled, phoneUDID: capture.deviceUniqueID)
        } else if source == .wifi {
            remote.setEnabled(controlEnabled, phoneUDID: knownPhone?.udid)
        }
        if !controlEnabled { mirror.toast(L("View Only", "Chỉ xem")) }
        refreshControlUI()
    }

    // MARK: Control engine

    /// Switches between the built-in engine and the Python one, and reconnects right away.
    func setEngine(_ engine: RemoteControl.Engine) {
        guard engine != RemoteControl.Engine.current else { return }
        mirror.cancelInteractions()
        remote.use(engine)
        mirror.toast(engine == .native ? "Control engine: Native (built in)" : "Control engine: Python")
        refreshControlUI()
    }

    @objc func useNativeEngine() { setEngine(.native) }
    @objc func usePythonEngine() { setEngine(.python) }

    static let repoPage = URL(string: "https://github.com/xnpty/mirrorgiacay")!

    // MARK: One-time setup of the Python engine

    private func offerHelperSetup() {
        guard !installer.isRunning, let window, window.isVisible, window.attachedSheet == nil,
              let script = TouchHelper.installerScript else { return }
        let alert = NSAlert()
        alert.messageText = "Set up the Python engine?"
        alert.informativeText = """
        Setting up the optional Python engine downloads about \
        200 MB, plus Python if your Mac doesn't have it, and takes a few minutes. Everything stays in mirrorgiacay's \
        own folder.

        You don't need this for the Native engine, which is built in and faster.
        """
        alert.addButton(withTitle: "Set Up")
        alert.addButton(withTitle: "Use Native Instead")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                self.runHelperSetup(script: script)
            } else {
                self.setEngine(.native)
            }
        }
    }

    private func runHelperSetup(script: URL) {
        do {
            try installer.start(script: script)
            remote.setupRunning = true
            mirror.toast("Setting up the Python engine… this takes a few minutes.")
        } catch {
            mirror.toast("Couldn't start the setup: \(error.localizedDescription)")
        }
        refreshControlUI()
    }

    private func helperSetupFinished(ok: Bool, message: String) {
        remote.setupRunning = false
        refreshControlUI()
        if ok {
            mirror.toast("The Python engine is set up. Connecting…")
            remote.retryNow()
            return
        }
        guard let window, let script = TouchHelper.installerScript else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The Python engine's setup didn't finish"
        alert.informativeText = message
        alert.addButton(withTitle: L("Try Again", "Thử lại"))
        alert.addButton(withTitle: "Use Native Instead")
        alert.addButton(withTitle: "Show Log File")
        alert.beginSheetModal(for: window) { [weak self] response in
            switch response {
            case .alertFirstButtonReturn:
                self?.runHelperSetup(script: script)
            case .alertSecondButtonReturn:
                self?.setEngine(.native)
            case .alertThirdButtonReturn:
                let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/mirrorgiacay.log")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            default:
                break
            }
        }
    }

    /// Developer Mode is off: the helper has already unhidden its switch, so walk the user through turning it on.
    private func explainDeveloperMode() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = L("Turn on Developer Mode on your iPhone", "Bật Chế độ nhà phát triển trên iPhone")
        alert.informativeText = """
        Touch control uses the iPhone's developer features, which are off until you switch them on:

        1. On the iPhone, open Settings > Privacy & Security.
        2. Scroll to the bottom, tap Developer Mode and turn it on.
        3. Tap Restart. After the restart, unlock the iPhone and tap Turn On.

        mirrorgiacay connects by itself once that's done. The picture keeps working in the meantime.
        """
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    /// A touch gesture the active control engine genuinely can't perform (unlike a transient not-ready state): a
    /// first-class alert, the way the system surfaces its "Touch Gestures Unavailable" alert, instead of a
    /// passing toast. Reached from `remote.onGestureUnavailable`.
    private func gestureUnavailable(_ which: RemoteControl.GestureUnavailable) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        switch which {
        case .pinchNeedsNativeEngine:
            alert.messageText = "Pinch to Zoom Needs the Native Engine"
            alert.informativeText = """
            Pinching and zooming send two fingers to the iPhone at once, which only the Native control engine can \
            do. The Python engine is on right now.

            Switch to the Native engine to pinch and zoom with the trackpad.
            """
            alert.addButton(withTitle: "Use Native Engine")
            alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn { self?.setEngine(.native) }
            }
        case .pinchUnsupportedByWDA:
            alert.messageText = "Pinch to Zoom Isn't Available"
            alert.informativeText = """
            Pinching and zooming send two fingers to the iPhone at once. The remote control service can't send \
            them.

            mirrorgiacay's built-in Native engine can: turn off the wdaURL setting to use it.
            """
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        }
    }

    @objc func selectDetail(_ item: NSMenuItem) {
        guard let detail = PictureDetail(rawValue: item.tag) else { return }
        if detail != .original && !mirror.usesDirectDisplay {
            UserDefaults.standard.set(true, forKey: "directDisplay")
            mirror.usesDirectDisplay = true
        }
        mirror.pictureDetail = detail
        mirror.layoutSubtreeIfNeeded()
        if mirror.isLive { mirror.toast(detail.title) }
    }

    @objc func matchPixels() {
        let scale = max(1, window?.backingScaleFactor ?? 1)
        let long = max(mirror.videoSize.width, mirror.videoSize.height) / scale
        sizeWindow(keepLongSide: long)
        if abs(phoneLongSide - long) > 1 {
            mirror.toast(L("Fitted to your display", "Đã điều chỉnh vừa màn hình"))
        }
    }

    @objc func toggleLaunchConnection() {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: "reconnectOnLaunch"), forKey: "reconnectOnLaunch")
    }

    @objc func openAirPlay() {
        guard let window, AirPlaySession.available else { return }
        if !window.isVisible { showWindow(nil) }
        onShowConnection?()
        if window.isMiniaturized { window.deminiaturize(nil) }
        ConnectionChooser.remove(from: window)
        if connection != .wifi { use(.wifi); return }
        airPlay.canControl = remote.state.isReady
        airPlay.present(near: window, muted: soundMuted)
    }

    @objc func stopAirPlay() { airPlay.stop() }

    private func currentPicture() -> CGImage? {
        if let frame = airPlay.last { return StillRenderer.image(frame) }
        return source == .wifi ? wireless.snapshot() : capture.snapshot()
    }

    @objc func toggleSound() {
        if connection == .wifi && !airPlay.connected { openAirPlay(); return }
        soundMuted.toggle()
        mirror.toast(soundMuted ? L("Sound muted", "Đã tắt âm thanh") : L("Sound on", "Đã bật âm thanh"))
    }

    @objc func saveScreenshot() {
        guard let image = currentPicture() else { mirror.toast(L("No iPhone image yet.", "Chưa có hình ảnh từ iPhone.")); return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
        let url = desktop.appendingPathComponent("iPhone Screenshot \(formatter.string(from: Date())).png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        if CGImageDestinationFinalize(dest) {
            mirror.flash()
            mirror.toast(L("Screenshot saved to Desktop", "Đã lưu ảnh chụp vào Màn hình nền"))
            Log.info("screenshot saved \(url.path)")
        } else {
            mirror.toast(L("Couldn’t save the screenshot.", "Không thể lưu ảnh chụp màn hình."))
        }
    }

    @objc func showLatency() {
        let alert = NSAlert()
        alert.messageText = "How fast is control?"
        alert.informativeText = remote.stats.report()
            + "\n\nTimes are measured on this Mac. \"Tap -> screen changes\" is the full trip: your click goes to the iPhone, "
            + "the iPhone redraws, and the new picture arrives here."
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    /// 1 Mac point = 1 iPhone point.
    @objc func actualSize() {
        let points = mirror.spec.screenPoints
        let video = mirror.videoSize
        sizeWindow(keepLongSide: points.height > 0 ? max(points.width, points.height) : max(video.width, video.height) / 2)
    }

    /// The phone's present long side on the Mac, in points.
    private var phoneLongSide: CGFloat { max(mirror.bounds.width, mirror.bounds.height) }

    @objc func zoomIn() { sizeWindow(keepLongSide: phoneLongSide * 1.2) }
    @objc func zoomOut() { sizeWindow(keepLongSide: max(phoneLongSide / 1.2, 280)) }

    /// The phone as big on this Mac's screen as it is in your hand.
    @objc func iPhoneSize() {
        guard let screen = window?.screen ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        let millimetres = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value))
        guard millimetres.width > 10 else { actualSize(); return }
        let pointsPerInch = screen.frame.width / (millimetres.width / 25.4)
        let type = mirror.deviceInfo?.productType ?? UserDefaults.standard.string(forKey: Self.lastProductTypeKey)
        let inches = mirror.spec.screenHeightInches(productType: type)
        Log.info(String(format: "iPhone Size: %.2f in tall, %.0f points per inch here", inches, pointsPerInch))
        sizeWindow(keepLongSide: inches * pointsPerInch)
    }

    func validate(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectDetail(_:)): item.state = item.tag == mirror.pictureDetail.rawValue ? .on : .off
        case #selector(matchPixels): return mirror.isLive
        case #selector(composeText): return mirror.isLive && remote.state.isReady
        case #selector(toggleLaunchConnection): item.state = UserDefaults.standard.bool(forKey: "reconnectOnLaunch") ? .on : .off
        case #selector(reconnect): return connection != nil
        case #selector(toggleKeepOnTop): item.state = keepOnTop ? .on : .off
        case #selector(toggleControl): item.state = controlEnabled ? .on : .off
        case #selector(openAirPlay): return AirPlaySession.available
        case #selector(stopAirPlay): return airPlay.active
        case #selector(toggleSound):
            let choose = connection == .wifi && !airPlay.connected
            item.title = choose ? L("Play Sound via AirPlay…", "Phát âm thanh qua AirPlay…") :
                L("Mute iPhone Sound on Mac", "Tắt tiếng iPhone trên máy Mac")
            item.state = !choose && soundMuted ? .on : .off
            return !choose || AirPlaySession.available
        case #selector(toggleRealStatusBar): item.state = mirror.showsRealStatusBar ? .on : .off
        case #selector(useNativeEngine): item.state = RemoteControl.Engine.current == .native ? .on : .off
        case #selector(usePythonEngine): item.state = RemoteControl.Engine.current == .python ? .on : .off
        case #selector(pressHome), #selector(openAppSwitcher), #selector(volumeUp), #selector(volumeDown), #selector(lockPhone),
             #selector(openSpotlight), #selector(openControlCenter):
            return remote.state.isReady
        case #selector(saveScreenshot), #selector(actualSize), #selector(zoomIn), #selector(zoomOut), #selector(iPhoneSize):
            if source == .wifi { return true }
            if case .live = capture.state { return true }
            return false
        case #selector(connectWithCable): item.state = connection == .cable ? .on : .off
        case #selector(connectOverWiFi): item.state = connection == .wifi ? .on : .off
        case #selector(toggleAirDropPause): item.state = AirDropRadio.shared.isWanted ? .on : .off
        default: break
        }
        return true
    }
}

extension PictureDetail {
    var title: String {
        switch self {
        case .original: return L("Original", "Gốc")
        case .sharp: return L("Sharp", "Nét")
        case .extraSharp: return L("Extra Sharp", "Rất nét")
        }
    }
}
