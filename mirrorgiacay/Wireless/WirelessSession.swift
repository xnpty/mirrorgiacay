import AppKit
import CoreImage
import CoreMedia
import QuartzCore

/// Mirrors the iPhone over Wi-Fi while no cable is connected: finds it, opens the tunnel, runs the picture, and
/// reconnects when the link drops. The window controller starts it when the cable goes away and stops it when the
/// cable comes back. All callbacks arrive on the main queue, except `onSampleBuffer` and `onFrame`.
final class WirelessSession {
    enum State: Equatable {
        case off
        case searching(name: String)
        case notFound(name: String)
        /// This Mac has no pairing with the phone (it was never plugged in here, or the pairing was reset).
        case needsCable(name: String)
        case developerModeOff(name: String)
        case connecting(name: String)
        case live(name: String)
        case failed(name: String, message: String)
    }

    var onStateChange: ((State) -> Void)?
    /// Size of the picture in pixels; changes when the phone rotates.
    var onVideoSizeChange: ((CGSize, CVPixelBuffer?, CVPixelBuffer) -> Void)?
    /// The Wi-Fi device for control (nil when there is none). Main queue.
    var onDeviceChange: ((NativeDevice?) -> Void)?
    /// Each frame to show, on a decoder thread.
    var onSampleBuffer: ((CMSampleBuffer) -> Void)?
    /// Each frame with its arrival time, on a decoder thread (latency measurement).
    var onFrame: ((CFTimeInterval, CVPixelBuffer) -> Void)?
    /// Asked before each frame is decoded, on the tunnel thread: false = don't show it (power saving).
    var wantsFrame: (() -> Bool)?
    /// Progress while the developer disk image loads over Wi-Fi.
    var onStatus: ((String) -> Void)?

    private var lastState: State = .off
    private var state: State { lock.lock(); defer { lock.unlock() }; return lastState }

    /// Discovery and decoder callbacks can outlive the device that produced them.
    private func publish(_ next: State, generation mine: Int) {
        lock.lock()
        guard running, mine == generation, next != lastState else { lock.unlock(); return }
        lastState = next
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.current(mine) else { return }
            self.onStateChange?(next)
        }
    }
    /// The Wi-Fi device while connected, for control.
    var device: NativeDevice? { lock.lock(); defer { lock.unlock() }; return currentDevice }

    private let lock = NSLock()
    private var running = false
    private var generation = 0
    private var video: WiFiVideo?
    private var currentDevice: NativeDevice?
    private var latest: CVPixelBuffer?
    private var size: CGSize = .zero
    private var gotFrame = false
    private var otherVideo = false
    private var inputPeer: Data?

    /// The still-image reader can pause on the current tunnel. A live
    /// CoreDevice stream continues capturing on the phone even if the Mac
    /// discards every decoded frame. Retire it before reopening input alone.
    static func canAdoptSender(_ peer: Data, host: Data, hasInput: Bool, hasLivePreview: Bool) -> Bool {
        !peer.isEmpty && host == peer && hasInput && !hasLivePreview
    }

    func adoptSender(_ peer: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard running, let device = currentDevice, !device.tunnel.isClosed,
              case .wifi(let address) = device.lockdown.link,
              Self.canAdoptSender(peer, host: address.host, hasInput: device.has(IndigoHID.serviceName),
                                  hasLivePreview: video != nil || device.hasDisplayStream) else { return false }
        inputPeer = peer
        return true
    }
    var externalVideo: Bool {
        get { lock.lock(); defer { lock.unlock() }; return otherVideo }
        set {
            lock.lock()
            if otherVideo != newValue {
                latest = nil
                size = .zero
                gotFrame = false
                if !newValue { inputPeer = nil }
            }
            otherVideo = newValue
            lock.unlock()
        }
    }
    private let queue = DispatchQueue(label: "local.mirrorgiacay.wifi", qos: .userInitiated)
    private let closingPreview = DispatchGroup()

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Starts looking for the phone with this UDID (as usbmuxd spells it) and mirroring it. `name`: for messages.
    func start(udid: String, name: String, peer: Data? = nil) {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        inputPeer = peer
        generation += 1
        let mine = generation
        lock.unlock()
        publish(.searching(name: name), generation: mine)
        Log.info("Wi-Fi: looking for the iPhone")
        queue.async { [weak self] in
            guard let self else { return }
            // A stale stop request on the same phone must never race a new
            // display stream opened by the keyboard or returning preview.
            self.closingPreview.wait()
            self.loop(udid: udid, name: name, generation: mine)
        }
    }

    /// Stops the picture and closes the connection. Returns at once; the phone is told on a background queue.
    func stop() {
        lock.lock()
        guard running else { lock.unlock(); return }
        running = false
        inputPeer = nil
        lastState = .off
        generation += 1
        let video = self.video, device = currentDevice
        if video != nil { closingPreview.enter() }
        self.video = nil; currentDevice = nil; latest = nil; gotFrame = false; size = .zero
        lock.unlock()

        Log.info("Wi-Fi: stopped")
        DispatchQueue.global(qos: .userInitiated).async { [closingPreview] in
            defer { if video != nil { closingPreview.leave() } }
            video?.stop()
            device?.close()
        }
    }

    /// For app quit: stops the picture on the phone before the process goes (blocks up to a few seconds).
    func stopNow() {
        lock.lock()
        running = false
        inputPeer = nil
        lastState = .off
        generation += 1
        let video = self.video, device = currentDevice
        self.video = nil; currentDevice = nil
        lock.unlock()
        video?.stop()
        device?.close()
        _ = closingPreview.wait(timeout: .now() + 3.5)
    }

    private func current(_ generation: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return running && self.generation == generation
    }

    // MARK: Connect, watch, reconnect (on `queue`)

    private func loop(udid: String, name: String, generation: Int) {
        var misses = 0
        while current(generation) {
            do {
                try runOnce(udid: udid, name: name, generation: generation)
                misses = 0
            } catch {
                guard current(generation) else { return }
                let text = error.localizedDescription
                misses += 1
                if text.hasPrefix("NOPAIR") {
                    if misses == 1 { Log.info("Wi-Fi: \(text)") }
                    publish(.needsCable(name: name), generation: generation)
                } else if text.hasPrefix("DISPLAY_UNAVAILABLE") || NativeDevice.versionLimited(text) {
                    if misses == 1 { Log.info("Wi-Fi: display service not supported by this iPhone") }
                    publish(.failed(name: name, message: L(
                        "This iPhone is paired, but iOS doesn't offer either Wi-Fi display service. Try USB or start AirPlay.",
                        "iPhone đã ghép đôi nhưng iOS không cung cấp dịch vụ hình ảnh Wi-Fi tương thích. Hãy thử USB hoặc bật AirPlay.")), generation: generation)
                    // AirPlay can arrive later and supply all the video itself.
                    // Wake this connection once it only needs the input service.
                    while current(generation) && !externalVideo { Thread.sleep(forTimeInterval: 0.25) }
                } else if text.hasPrefix("DISPLAY_LOCKED") {
                    publish(.failed(name: name, message: L("Unlock your iPhone to resume Wi-Fi mirroring.",
                                                          "Mở khóa iPhone để tiếp tục phản chiếu qua Wi-Fi.")), generation: generation)
                } else if text.hasPrefix("DEVMODE") {
                    publish(.developerModeOff(name: name), generation: generation)
                } else if text.hasPrefix("INPUT_UNAVAILABLE") {
                    publish(.failed(name: name, message: L(
                        "This iPhone isn’t offering touch input. Unlock it, check Developer Mode and reconnect by USB.",
                        "iPhone chưa cho phép điều khiển cảm ứng. Hãy mở khóa, kiểm tra Chế độ nhà phát triển và cắm lại USB.")), generation: generation)
                } else if let reason = Self.setupFailure(text) {
                    publish(.failed(name: name, message: reason), generation: generation)
                } else if case .live = state {
                    Log.info("Wi-Fi: \(text); reconnecting")
                    publish(.connecting(name: name), generation: generation)
                    misses = 0
                } else {
                    if !text.hasPrefix("NOTFOUND") { Log.error("Wi-Fi: \(text)") }
                    if misses >= 2 { publish(.notFound(name: name), generation: generation) }
                }
            }
            // Quick retries at first, then every few seconds.
            let wait = misses <= 1 ? 0.5 : misses <= 5 ? 3.0 : 6.0
            let until = Date().addingTimeInterval(wait)
            while Date() < until && current(generation) { Thread.sleep(forTimeInterval: 0.2) }
        }
    }

    /// Distinguish setup failures from a missing phone. Don't surface device
    /// identifiers or the signing server's raw diagnostic payload.
    static func setupFailure(_ text: String) -> String? {
        let reason = text.lowercased()
        if reason.contains("stopped responding") || reason.contains("didn't confirm loading") {
            return L("The iPhone stopped responding during setup. Keep it unlocked and try USB to finish preparing control.",
                     "iPhone ngừng phản hồi khi thiết lập. Giữ iPhone mở khóa và thử dùng USB để hoàn tất thiết lập điều khiển.")
        }
        if reason.contains("signing server") {
            return L("Apple couldn’t confirm the developer tools for this iPhone. Check the Mac’s internet connection and try again.",
                     "Apple chưa xác nhận được bộ công cụ cho iPhone này. Kiểm tra kết nối Internet của máy Mac rồi thử lại.")
        }
        if reason.contains("developer tools") || reason.contains("developer image") {
            return L("Couldn’t prepare control for this iPhone. Check the internet connection, unlock the phone and try again.",
                     "Chưa chuẩn bị được điều khiển cho iPhone này. Kiểm tra mạng, mở khóa iPhone và thử lại.")
        }
        if reason.contains("needs ios 17") {
            return L("Control requires iOS 17 or later.", "Điều khiển yêu cầu iOS 17 trở lên.")
        }
        return nil
    }

    /// One connection, from finding the phone to the link dropping. Throws why it ended (or couldn't start).
    private func runOnce(udid: String, name: String, generation: Int) throws {
        let started = CACurrentMediaTime()
        lock.lock()
        let peer = inputPeer
        lock.unlock()
        let lockdown = try WiFiFinder.connect(udid: udid, peer: peer)
        guard current(generation) else { lockdown.close(); return }
        publish(.connecting(name: name), generation: generation)
        let found = CACurrentMediaTime()
        // The screen's size in pixels: the video is padded to multiples of 16 and doesn't say by how much.
        let screen = (try? lockdown.value(domain: "com.apple.mobile.iTunes")) as? [String: Any]
        let screenSize = (screen?["ScreenWidth"] as? Int).flatMap { w in
            (screen?["ScreenHeight"] as? Int).map { CGSize(width: w, height: $0) }
        }
        let device = try NativeDevice(lockdown: lockdown)
        guard current(generation) else { device.close(); return }
        func hasRequiredService() -> Bool {
            if externalVideo { return device.has(IndigoHID.serviceName) }
            return device.has(VirtualKeyboard.displayServiceName) || device.has(CompatibleVideo.service)
        }
        if !hasRequiredService() {
            // Touch is already available. Loading another developer image
            // cannot add an unsupported screen service and may interrupt input.
            if !externalVideo && device.has(IndigoHID.serviceName) {
                device.close()
                throw NativeError("DISPLAY_UNAVAILABLE")
            }
            // The developer disk image isn't loaded (the phone restarted): load it over Wi-Fi.
            Log.info("Wi-Fi: the developer disk image isn't loaded; loading it")
            do {
                try DeveloperImage.mount(device, cancelled: { !self.current(generation) }) { [weak self] text in
                    Log.info("Wi-Fi: \(text)")
                    DispatchQueue.main.async {
                        guard let self, self.current(generation) else { return }
                        self.onStatus?(text)
                    }
                }
                for _ in 1...5 {
                    guard current(generation) else { device.close(); return }
                    try device.rediscover()
                    if hasRequiredService() { break }
                    Thread.sleep(forTimeInterval: 1)
                }
            } catch {
                device.close()
                throw error
            }
            guard hasRequiredService() else {
                device.close()
                throw NativeError(externalVideo ? "INPUT_UNAVAILABLE" : "DISPLAY_UNAVAILABLE")
            }
        }
        // Touch over AirPlay needs no second display stream. If keyboard
        // input needs one, NativeControl starts it on the first key only.
        if externalVideo {
            if device.canStreamKeyboard { VirtualKeyboard.stopLeftoverStream(device) }
            return try receiveImages(device, name: name, generation: generation, inputOnly: true)
        }
        let tunnelUp = CACurrentMediaTime()
        let video: WiFiVideo
        if !device.has(VirtualKeyboard.displayServiceName) ||
            (device.has(CompatibleVideo.service) && (device.osMajor ?? 27) < 27) {
            return try receiveImages(device, name: name, generation: generation)
        }
        do {
            video = try WiFiVideo(device: device, screenSize: screenSize)
        } catch {
            if NativeDevice.versionLimited(error.localizedDescription), device.has(CompatibleVideo.service) {
                return try receiveImages(device, name: name, generation: generation)
            }
            device.close()
            throw error
        }
        device.hasDisplayStream = true
        // Until the first picture, every frame is decoded, even with the window out of sight: frames skipped while
        // hidden would look like no picture at all, and the watchdog would drop a link that works.
        video.wantsFrame = { [weak self] in
            guard let self else { return true }
            return !self.gotFrameNow() || (!self.externalVideo && (self.wantsFrame?() ?? true))
        }
        video.onFrame = { [weak self, weak device] sample, image, arrived in
            guard let device else { return }
            self?.frame(sample, image, arrived: arrived, name: name, from: device)
        }
        lock.lock()
        let keep = running && self.generation == generation && !otherVideo
        if keep { self.video = video; currentDevice = device }
        lock.unlock()
        guard keep else { video.stop(); device.close(); return }
        Log.info(String(format: "Wi-Fi: found in %.2fs, tunnel in %.2fs (%@), picture started in %.2fs", found - started,
                        tunnelUp - found, device.timings.map { String(format: "%@ %.2f", $0.0, $0.1) }.joined(separator: ", "),
                        CACurrentMediaTime() - tunnelUp))
        DispatchQueue.main.async { if self.current(generation) { self.onDeviceChange?(device) } }

        // Watch the link. The phone sends something many times a second while the stream runs (video, a side stream,
        // reports), even with a still screen: silence means the link is gone.
        var reason = "stopped"
        while current(generation) {
            Thread.sleep(forTimeInterval: 0.5)
            let now = CACurrentMediaTime()
            if device.tunnel.isClosed { reason = "the connection closed"; break }
            if now - device.tunnel.lastReceived > 5 { reason = "nothing arrived for 5 s"; break }
            if !gotFrameNow(), now - video.startedAt > 12 { reason = "no picture 12 s after starting"; break }
        }
        lock.lock()
        let ours = self.video === video
        if ours { self.video = nil; currentDevice = nil; gotFrame = false; size = .zero; latest = nil }
        lock.unlock()
        // When stop() took them, it closes them (stopping the phone's stream first, over the still-open link).
        guard ours else { return }
        video.stop()
        device.close()
        guard current(generation) else { return }
        DispatchQueue.main.async { if self.current(generation) { self.onDeviceChange?(nil) } }
        throw NativeError("the Wi-Fi link dropped (\(reason))")
    }

    private func gotFrameNow() -> Bool { lock.lock(); defer { lock.unlock() }; return gotFrame }

    /// A trusted, unlocked iPhone that advertises screen capture but not live
    /// streaming. Don't start overlapping requests or queue stale frames.
    private func receiveImages(_ device: NativeDevice, name: String, generation: Int, inputOnly: Bool = false) throws {
        device.usingDisplayImages = !inputOnly || (device.osMajor ?? 27) < 27
        lock.lock()
        let keep = running && self.generation == generation
        if keep { currentDevice = device }
        lock.unlock()
        guard keep else { device.close(); return }
        defer {
            lock.lock()
            let ours = currentDevice === device
            if ours { currentDevice = nil; gotFrame = false; size = .zero; latest = nil }
            lock.unlock()
            if ours {
                device.close()
                DispatchQueue.main.async { if self.current(generation) { self.onDeviceChange?(nil) } }
            }
        }
        Log.info(inputOnly ? "Wi-Fi: using paired input alongside AirPlay" : "Wi-Fi: using paired display images")
        var images: CompatibleVideo?
        defer { images?.close() }
        var started = false
        var lastShown = CACurrentMediaTime()
        var hidden = false
        while current(generation) && !device.tunnel.isClosed {
            if externalVideo {
                // Do not queue another multi-megabyte image on the control
                // tunnel. Release the image stream, retaining the paired device.
                if images != nil || !started {
                    // The AirPlay handoff can win the race with the first
                    // still frame. Publish input readiness in either order.
                    publish(.live(name: name), generation: generation)
                }
                images?.close()
                images = nil
                if !started {
                    started = true
                    DispatchQueue.main.async { if self.device === device { self.onDeviceChange?(device) } }
                }
                Thread.sleep(forTimeInterval: 0.06)
                continue
            }
            if inputOnly && (!device.has(CompatibleVideo.service) || device.canStreamKeyboard) {
                // Re-select the iPhone's normal display path after AirPlay ends.
                publish(.connecting(name: name), generation: generation)
                return
            }
            if started && !(wantsFrame?() ?? true) {
                hidden = CACurrentMediaTime() - lastShown > 0.25
                Thread.sleep(forTimeInterval: hidden ? 0.025 : 0.003)
                continue
            }
            do {
                if images == nil { images = try CompatibleVideo(device: device); hidden = false }
                guard let images else { continue }
                try autoreleasepool {
                    let (sample, image, arrival) = try images.next(discardOld: hidden)
                    hidden = false
                    guard current(generation), !externalVideo else { return }
                    frame(sample, image, arrived: arrival, name: name, from: device)
                    lastShown = CACurrentMediaTime()
                    if !started {
                        started = true
                        DispatchQueue.main.async {
                            guard self.device === device else { return }
                            self.onDeviceChange?(device)
                            if !self.externalVideo {
                                self.onStatus?(L("Wi-Fi compatibility mode", "Wi-Fi ở chế độ tương thích"))
                            }
                        }
                    }
                }
            } catch {
                if externalVideo && !device.tunnel.isClosed { continue }
                let message = error.localizedDescription.lowercased()
                if message.contains("locked") || message.contains("passcode") { throw NativeError("DISPLAY_LOCKED") }
                if message.contains("not supported") || message.contains("unsupported") { throw NativeError("DISPLAY_UNAVAILABLE") }
                throw error
            }
        }
        if current(generation) { throw NativeError("the Wi-Fi connection closed") }
    }

    // MARK: Frames (decoder threads)

    private func frame(_ sample: CMSampleBuffer, _ image: CVPixelBuffer, arrived: CFTimeInterval,
                       name: String, from device: NativeDevice) {
        let newSize = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        lock.lock()
        guard running, currentDevice === device, !otherVideo else { lock.unlock(); return }
        let generation = self.generation
        let previous = newSize != size ? latest : nil
        latest = image
        let first = !gotFrame
        gotFrame = true
        let sizeChanged = newSize != size
        if sizeChanged { size = newSize }
        lock.unlock()
        guard !externalVideo else { return }
        onSampleBuffer?(sample)
        onFrame?(arrived, image)
        if sizeChanged {
            DispatchQueue.main.async {
                guard self.device === device, !self.externalVideo else { return }
                self.onVideoSizeChange?(newSize, previous, image)
            }
        }
        if first {
            Log.info("Wi-Fi: first picture")
            publish(.live(name: name), generation: generation)
        }
    }

    /// Full-resolution image of the latest frame, or nil if nothing has arrived yet.
    func snapshot() -> CGImage? {
        lock.lock(); let buffer = latest; lock.unlock()
        guard let buffer else { return nil }
        return StillRenderer.image(buffer)
    }

    /// A fresh lockdown connection to the phone over Wi-Fi (for the battery and clock), or nil.
    func openLockdown() -> Lockdown? {
        guard let device = self.device else { return nil }
        return try? Lockdown(link: device.lockdown.link, udid: device.lockdown.udid, pairRecord: device.lockdown.pairRecord)
    }
}
