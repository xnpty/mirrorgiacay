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
    private(set) var last: CVPixelBuffer?
    private var name = ""
    private var panel: NSPanel?
    private var titleField: NSTextField?
    private var detailField: NSTextField?
    private var codeField: NSTextField?
    private var control: NSButton?
    private var settings: NSButton?
    private var retry: NSButton?
    private var failed = false
    private var retryOnActivation = false
    private var initialPermissionRequest = false
    private var permissionTimer: Timer?
    private var lastPlaybackIssue: CFTimeInterval = 0
    private var measuredSince: CFTimeInterval = 0
    private var measuredFrames = 0
    private var firstInterval = true
    private var pausedPicture = false
    private var muted = false
    private var closeTimer: Timer?
    private(set) var connected = false
    var onPicture: ((CMSampleBuffer, CVPixelBuffer?, CVPixelBuffer, Bool) -> Void)?
    var onStop: ((Bool) -> Void)?
    var onProblem: ((String) -> Void)?
    var onControlCenter: (() -> Void)?
    var canControl: Bool = false { didSet { control?.isEnabled = canControl } }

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
                    Log.info("AirPlay receiver awaiting confirmation")
                    self.armTimer()
                    self.titleField?.stringValue = L("Enter this code on iPhone", "Nhập mã này trên iPhone")
                    self.detailField?.stringValue = L("Approve only your own iPhone.", "Chỉ ghép đôi iPhone của bạn.")
                    self.codeField?.stringValue = pin
                    self.panel?.makeKeyAndOrderFront(nil)
                case .connected:
                    self.connected = true
                    self.closeTimer?.invalidate()
                    self.codeField?.stringValue = ""
                    self.titleField?.stringValue = L("AirPlay connected", "Đã kết nối AirPlay")
                    self.detailField?.stringValue = L("Press ⌘5 to manage this connection.", "Nhấn ⌘5 để quản lý kết nối.")
                    self.panel?.orderOut(nil)
                    Log.info("AirPlay sender connected")
                case .disconnected:
                    // A sender can briefly leave during a network or media
                    // transition. Continue advertising under the same name.
                    let hadVideo = self.streaming
                    self.connected = false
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
                    Log.error("AirPlay receiver failed: \(reason)")
                    self.showFailure(reason)
                case .playbackError(let reason):
                    guard CACurrentMediaTime() - self.lastPlaybackIssue > 5 else { return }
                    self.lastPlaybackIssue = CACurrentMediaTime()
                    Log.error("AirPlay playback: \(reason)")
                    // Show recovery instructions beside the phone, never over the video.
                    if reason.contains("H.264") || reason.contains("VideoToolbox") {
                        // Keep the last complete picture and the independent
                        // audio and control channels alive through a missed IDR.
                        guard !self.pausedPicture else { return }
                        self.pausedPicture = true
                        self.titleField?.stringValue = L("Video paused", "Video đang tạm dừng")
                        self.detailField?.stringValue = L("Waiting for the next complete frame. If video stays paused, reselect this receiver on iPhone.",
                                                           "Đang chờ khung hình mới. Nếu hình vẫn dừng, hãy chọn lại tên này trong Phản chiếu màn hình.")
                        self.codeField?.stringValue = self.name
                    } else {
                        self.titleField?.stringValue = L("Check Mac audio output", "Kiểm tra đầu ra âm thanh")
                        self.detailField?.stringValue = reason
                    }
                    self.panel?.orderFront(nil)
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

    private func armTimer() {
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { [weak self] _ in
            Task { @MainActor in if self?.connected == false { self?.stop() } }
        }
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
            titleField?.stringValue = L("AirPlay connected", "Đã kết nối AirPlay")
            detailField?.stringValue = L("Video resumed.", "Đã tiếp tục phát hình.")
            codeField?.stringValue = ""
            panel?.orderOut(nil)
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
        guard active || streaming else { return }
        let wasStreaming = streaming
        Log.info("AirPlay receiver stopped")
        closeTimer?.invalidate()
        closeTimer = nil
        active = false
        streaming = false
        pausedPicture = false
        connected = false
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
    @objc private func showControls() { onControlCenter?() }
    func windowWillClose(_ notification: Notification) { if !connected { stop() } }

    private func showFailure(_ reason: String) {
        failed = true
        closeTimer?.invalidate()
        closeTimer = nil
        control?.isHidden = true
        retry?.isHidden = false
        let code = ["-65555", "-65570"].first { reason.contains($0) }
        settings?.isHidden = code == nil
        if let code {
            titleField?.stringValue = L("Check Local Network access", "Kiểm tra quyền Mạng cục bộ")
            detailField?.stringValue = L(
                "macOS blocked AirPlay. In Privacy & Security → Local Network, allow mirrorgiacay. Return here and click Try Again.",
                "macOS chặn đăng ký AirPlay. Vào Quyền riêng tư & Bảo mật → Mạng cục bộ, bật mirrorgiacay rồi bấm Thử lại.")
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
        titleField?.stringValue = L("Video and Sound on Mac", "Hình và tiếng trên máy Mac")
        detailField?.stringValue = L(
            "Open Control Center on iPhone. Tap the two overlapping rectangles for Screen Mirroring, then choose this name.",
            "Mở Trung tâm điều khiển trên iPhone. Chọn Phản chiếu màn hình (hai hình chữ nhật chồng lên nhau), rồi chọn tên này.")
        codeField?.stringValue = name
    }

    #if MIRRORGIACAY_UI_TESTS
    /// Exercise exactly the real panel while keeping the network and sender offline.
    func previewPanel(near phone: NSWindow, failure: String?) -> NSView? {
        if panel == nil {
            name = "mirrorgiacay-ABCD"
            active = true
            buildPanel(near: phone)
        }
        if let failure { showFailure(failure) } else { waiting() }
        return panel?.contentView
    }
    #endif

    private func buildPanel(near phone: NSWindow) {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 365, height: 242), styleMask: [.titled, .closable],
                            backing: .buffered, defer: false)
        panel.title = "mirrorgiacay · AirPlay"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.level = .floating
        self.panel = panel
        NotificationCenter.default.addObserver(self, selector: #selector(didReturn(_:)),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        guard let root = panel.contentView else { return }
        let symbol = NSImageView(frame: CGRect(x: 157, y: 195, width: 51, height: 36))
        symbol.image = NSImage(systemSymbolName: "airplayvideo", accessibilityDescription: "AirPlay")
        symbol.contentTintColor = .systemBlue
        symbol.symbolConfiguration = .init(pointSize: 29, weight: .medium)
        root.addSubview(symbol)
        func label(y: CGFloat, h: CGFloat, size: CGFloat, bold: Bool = false) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: "")
            field.frame = CGRect(x: 16, y: y, width: 333, height: h)
            field.alignment = .center
            field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            field.textColor = bold ? .labelColor : .secondaryLabelColor
            root.addSubview(field)
            return field
        }
        titleField = label(y: 160, h: 29, size: 19, bold: true)
        detailField = label(y: 95, h: 63, size: 13)
        codeField = label(y: 58, h: 32, size: 20, bold: true)
        codeField?.textColor = .systemBlue
        titleField?.stringValue = L("Starting AirPlay…", "Đang bật AirPlay…")
        let end = NSButton(title: L("Stop", "Dừng"), target: self, action: #selector(stopNow))
        end.frame = CGRect(x: 19, y: 13, width: 93, height: 34)
        end.bezelStyle = .rounded
        root.addSubview(end)
        let center = NSButton(title: L("Open iPhone Control Center", "Mở Trung tâm điều khiển"),
                              target: self, action: #selector(showControls))
        center.frame = CGRect(x: 111, y: 13, width: 236, height: 34)
        center.bezelStyle = .rounded
        center.isEnabled = canControl
        center.bezelColor = .systemBlue
        root.addSubview(center)
        control = center
        let privacy = NSButton(title: L("Open Settings", "Mở cài đặt"), target: self, action: #selector(openSettings))
        privacy.frame = CGRect(x: 111, y: 13, width: 130, height: 34)
        privacy.bezelStyle = .rounded
        privacy.isHidden = true
        root.addSubview(privacy)
        settings = privacy
        let again = NSButton(title: L("Try Again", "Thử lại"), target: self, action: #selector(retryNow))
        again.frame = CGRect(x: 242, y: 13, width: 105, height: 34)
        again.bezelStyle = .rounded
        again.bezelColor = .systemBlue
        again.isHidden = true
        root.addSubview(again)
        retry = again
        let visible = (phone.screen ?? NSScreen.main)?.visibleFrame ?? phone.frame.insetBy(dx: -420, dy: -40)
        panel.setFrame(PhoneTyping.frame(for: panel.frame.size, near: phone.frame, on: visible), display: false)
        #if !MIRRORGIACAY_UI_TESTS
        panel.makeKeyAndOrderFront(nil)
        #endif
    }
}
