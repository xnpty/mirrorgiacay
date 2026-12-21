import AppKit
import AVFoundation
import QuartzCore

extension UserDefaults {
    /// Draw the iPhone picture with `DirectVideo` (default) instead of the capture preview layer.
    /// `defaults write local.mirrorgiacay.app directDisplay -bool NO` switches to the preview layer, live.
    @objc dynamic var directDisplay: Bool { bool(forKey: "directDisplay") }
    /// Frames-per-second cap while the window is focused or being used, and so the rate WindowServer recomposites it —
    /// the main cost on an older GPU. 0 draws every frame (up to 60). The default is 60 for a 60 Hz display. At 48 the
    /// -0.004 slack below lands just under a 60 fps feed's 16.67 ms spacing and silently halves the live picture to 30
    /// whenever the window is focused — choppy, and worst exactly during a swipe when the feed pushes 60.
    /// `defaults write local.mirrorgiacay.app interactiveFPS -int 30` to drop it live if a weak GPU can't hold 60.
    @objc dynamic var interactiveFPS: Int { object(forKey: "interactiveFPS") == nil ? 60 : integer(forKey: "interactiveFPS") }
}

/// Draws iPhone frames straight from the capture output: each frame goes to an `AVSampleBufferDisplayLayer` marked
/// "display immediately", so it appears at the Mac screen's next refresh with no queueing of its own.
final class DirectVideo {
    let layer = AVSampleBufferDisplayLayer()
    private let lock = NSLock()
    private let presentation = NSLock()
    #if arch(x86_64)
    private let enhancer = VideoDetail(useIOSurfaces: false)
    private let rgb = RGBDisplay()
    #else
    private let enhancer = VideoDetail()
    #endif
    private var lastFormat: CMVideoFormatDescription?
    private var displayPixels = CGSize.zero
    private var detail = PictureDetail.current
    private var isEnabled = false
    /// Every frame drawn makes WindowServer composite the window again, which is most of mirrorgiacay's cost on an
    /// older Mac. So nothing is drawn while the window can't be seen, and at most `backgroundFPS` while another app
    /// has the focus. With mirrorgiacay in front, every frame is drawn.
    private var windowVisible = true
    private var windowFocused = true
    private var lastDrawn: CFTimeInterval = 0
    private var lastCap: Double = 0
    static let backgroundFPS: Double = 30

    func setDisplay(pixels: CGSize, detail: PictureDetail) {
        lock.lock()
        displayPixels = pixels
        self.detail = detail
        lock.unlock()
    }

    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isEnabled }
        set { lock.lock(); isEnabled = newValue; lock.unlock() }
    }

    /// From the main thread, whenever the window is shown, hidden, covered or (un)focused.
    func setWindow(visible: Bool, focused: Bool) {
        lock.lock(); windowVisible = visible; windowFocused = focused; lock.unlock()
    }

    var isVisible: Bool {
        lock.lock(); defer { lock.unlock() }
        return windowVisible
    }

    /// Scrolling or pinching over the window works without focusing it: while that goes on, draw every frame.
    private var lastInput: CFTimeInterval = 0

    func noteInput() {
        lock.lock(); lastInput = CACurrentMediaTime(); lock.unlock()
    }

    /// On the capture's frame queue: whether this frame should be drawn at all. Frames that aren't drawn skip the
    /// status-bar painting too.
    func wantsFrame() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard isEnabled, windowVisible else { return false }
        let now = CACurrentMediaTime()
        let busy = windowFocused || now - lastInput < 1.5
        // Even the busy path is capped: every drawn frame recomposites the whole window, and on an older GPU a steady,
        // slightly-lower rate looks smoother than an unsteady run at the feed's full 60. interactiveFPS (0 = uncapped)
        // is the busy cap; backgroundFPS the idle one.
        let cap = busy ? Double(UserDefaults.standard.interactiveFPS) : Self.backgroundFPS
        // Follow the cadence rather than carrying each late frame's delay
        // into the next deadline. Rebase immediately after a pause.
        if cap > 0 && cap == lastCap {
            let interval = 1 / cap
            guard now - lastDrawn >= interval * 0.55 else { return false }
            lastDrawn = now - lastDrawn > 1.5 * interval ? now : lastDrawn + interval
        } else {
            lastDrawn = now
            lastCap = cap
        }
        return true
    }

    init() {
        // MirrorView has already fitted the layer to the phone. Match the display
        // pixels exactly, even if an NV12 buffer was rounded to an even size.
        layer.videoGravity = .resize
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.isOpaque = true   // the interior is solid (black bars + video), so the compositor can source-copy it
    }

    /// Called on the capture's frame queue for every video sample.
    func enqueue(_ original: CMSampleBuffer) {
        lock.lock()
        let (active, pixels, quality) = (isEnabled, displayPixels, detail)
        lock.unlock()
        guard active, presentation.try() else { return }
        defer { presentation.unlock() }
        if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }
        guard layer.isReadyForMoreMediaData else { return }
        let fitted = enhancer.render(original, for: pixels, detail: quality)
        #if arch(x86_64)
        guard let sampleBuffer = rgb.render(fitted) else { return }
        #else
        let sampleBuffer = fitted
        #endif
        if let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if let lastFormat, CMFormatDescriptionGetMediaSubType(lastFormat) != CMFormatDescriptionGetMediaSubType(format)
                || CMVideoFormatDescriptionGetDimensions(lastFormat).width != CMVideoFormatDescriptionGetDimensions(format).width
                || CMVideoFormatDescriptionGetDimensions(lastFormat).height != CMVideoFormatDescriptionGetDimensions(format).height {
                layer.flush()
            }
            lastFormat = format
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        // Backpressure: if the compositor is still behind (exactly what happens on this GPU during a fast swipe), skip
        // this frame instead of queueing onto the backlog. This auto-tunes to whatever the GPU can actually present.
        guard enabled, layer.isReadyForMoreMediaData else { return }
        layer.enqueue(sampleBuffer)
    }
}

/// The worker can keep a brief pair of arrivals on either side of conversion.
/// A backlog collapses to the newest complete pictures. Every displayed image
/// owns its pixels independently of VideoToolbox and the H.264 decoder pool.
/// All cross-thread state is protected by the lock. Conversion runs serially.
final class AirPlayImageQueue: @unchecked Sendable {
    struct Image {
        let pixels: CGImage
        let source: CVPixelBuffer
        let received: CFTimeInterval
    }
    private struct Job {
        let sample: CMSampleBuffer
        let display: CGSize
        let detail: PictureDetail
        let epoch: UInt
        let received: CFTimeInterval
    }

    private let lock = NSLock()
    private let work = DispatchQueue(label: "local.mirrorgiacay.airplay.image", qos: .userInteractive)
    private let filter = VideoDetail(useIOSurfaces: false)
    private var next: Job?
    private var second: Job?
    private var ready: Image?
    private var earlier: Image?
    private var onReady: (() -> Void)?
    private var working = false
    private var epoch: UInt = 0
    private var input = CGSize.zero
    private var output = CGSize.zero
    private var level = PictureDetail.original

    func submit(_ sample: CMSampleBuffer, display: CGSize, detail: PictureDetail,
                received: CFTimeInterval = CACurrentMediaTime()) {
        guard let pixel = CMSampleBufferGetImageBuffer(sample), VideoColor.isUsable(pixel) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
        lock.lock()
        if size != input || display != output || level != detail {
            epoch &+= 1
            next = nil
            second = nil
            ready = nil
            earlier = nil
            input = size
            output = display
            level = detail
        }
        let job = Job(sample: sample, display: display, detail: detail, epoch: epoch, received: received)
        if let pending = second ?? next, received - pending.received < 1.0 / 60.0,
           CMSampleBufferGetImageBuffer(pending.sample) !== pixel {
            next = pending
            second = job
        } else {
            next = job
            second = nil
        }
        let start = !working
        working = true
        lock.unlock()
        if start { work.async { [weak self] in self?.process() } }
    }

    private func process() {
        while true {
            lock.lock()
            guard let job = next else { working = false; lock.unlock(); return }
            next = second
            second = nil
            lock.unlock()
            autoreleasepool {
                guard let source = CMSampleBufferGetImageBuffer(job.sample) else { return }
                let filtered = filter.render(job.sample, for: job.display, detail: job.detail)
                guard let fitted = CMSampleBufferGetImageBuffer(filtered),
                      VideoColor.isUsable(fitted),
                      let image = StillRenderer.softwareImage(fitted) else { return }
                lock.lock()
                if epoch == job.epoch {
                    // Two frames can straddle one refresh under Wi-Fi jitter.
                    // Keep one extra only for a short burst. A backlog always
                    // collapses to the newest complete frame.
                    if let previous = ready, job.received - previous.received < 1.0 / 60.0,
                       previous.source !== source {
                        earlier = previous
                    } else {
                        earlier = nil
                    }
                    ready = Image(pixels: image, source: source, received: job.received)
                }
                let callback = ready == nil ? nil : onReady
                if callback != nil { onReady = nil }
                lock.unlock()
                if let callback { DispatchQueue.main.async(execute: callback) }
            }
        }
    }

    func take(now: CFTimeInterval = CACurrentMediaTime(), interactive: Bool = false,
              ifEmpty: (() -> Void)? = nil) -> Image? {
        lock.lock()
        defer { lock.unlock() }
        onReady = ready == nil ? ifEmpty : nil
        if let burst = earlier {
            earlier = nil
            // A presentation tick and a jittery packet arrival can cross.
            // Preserve the pair only while both are fresh. During interaction
            // use the freshest image, without adding a frame of input latency.
            if !interactive, now - burst.received <= 0.026,
               let latest = ready, now - latest.received < 1.0 / 60.0 { return burst }
        }
        defer { ready = nil }
        return ready
    }

    func clear() {
        lock.lock()
        epoch &+= 1
        next = nil
        second = nil
        ready = nil
        earlier = nil
        onReady = nil
        input = .zero
        lock.unlock()
    }

    #if MIRRORGIACAY_UI_TESTS
    func finishWork() { work.sync {} }
    #endif
}

/// Commits one whole image at the display's refresh boundary. A native display
/// link follows the window between displays. It never waits for the decoder.
@MainActor
final class AirPlayDisplay: NSObject {
    let layer = CALayer()
    private let images = AirPlayImageQueue()
    private var displayLink: AnyObject?
    private var fallback: Timer?
    private var lastTick: CFTimeInterval = 0
    private var startTime: CFTimeInterval = 0
    private var shown = 0
    private var submitted = 0
    private var interactiveUntil: CFTimeInterval = 0
    private var slot: UInt = 0
    private var elapsed: CFTimeInterval = 0
    private var probe: FrameChangeProbe?
    private(set) var active = false
    private var requestedSize = CGSize.zero
    private var currentDetail = PictureDetail.current
    private var last: CMSampleBuffer?

    override init() {
        super.init()
        layer.contentsGravity = .resize
        layer.backgroundColor = NSColor.black.cgColor
        layer.isOpaque = true
        layer.isHidden = true
        layer.drawsAsynchronously = false
    }

    func setDisplay(_ size: CGSize, detail: PictureDetail) {
        guard size != requestedSize || currentDetail != detail else { return }
        requestedSize = size
        currentDetail = detail
        if let last, active { images.submit(last, display: size, detail: detail) }
    }

    func start(on view: NSView, probe: FrameChangeProbe) {
        guard !active else { return }
        self.probe = probe
        active = true
        startTime = CACurrentMediaTime()
        lastTick = 0
        shown = 0
        submitted = 0
        interactiveUntil = 0
        elapsed = 0
        if #available(macOS 14.0, *) {
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            let maximum = view.window?.screen?.maximumFramesPerSecond ?? 60
            let rate = Float(maximum > 0 ? min(60, maximum) : 60)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: 60, preferred: rate)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        // Intel systems with a software display may not provide a display link.
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(fallbackTick),
                          userInfo: nil, repeats: true)
        fallback = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func submit(_ sample: CMSampleBuffer) {
        guard active else { return }
        submitted += 1
        last = sample
        images.submit(sample, display: requestedSize, detail: currentDetail)
    }

    func noteInput() {
        guard active else { return }
        interactiveUntil = CACurrentMediaTime() + 0.16
    }

    @objc private func tick(_ sender: Any) {
        lastTick = CACurrentMediaTime()
        present(now: lastTick)
    }

    @objc private func fallbackTick() {
        let now = CACurrentMediaTime()
        guard displayLink == nil || now - (lastTick == 0 ? startTime : lastTick) > 0.04 else { return }
        present(now: now)
    }

    private func present(now: CFTimeInterval) {
        guard active else { return }
        slot &+= 1
        let ticket = slot
        let interactive = now < interactiveUntil
        // If the display link just missed a touch response, allow one commit
        // in this still-empty refresh slot as soon as conversion completes.
        let wake: (() -> Void)? = interactive || layer.isHidden ? { [weak self] in
            guard let self, self.active, self.slot == ticket else { return }
            let time = CACurrentMediaTime()
            guard let image = self.images.take(now: time, interactive: true) else { return }
            self.commit(image, now: time)
        } : nil
        guard let image = images.take(now: now, interactive: interactive, ifEmpty: wake) else { return }
        commit(image, now: now)
    }

    private func commit(_ image: AirPlayImageQueue.Image, now: CFTimeInterval) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image.pixels
        layer.isHidden = false
        CATransaction.commit()
        probe?.frame(at: now, buffer: image.source)
        shown += 1
        elapsed += now - image.received
        if now - startTime >= 10 {
            Log.info(String(format: "AirPlay video: %.1f fps presented, %.1f ms after decode, %dx%d %@, %d shown / %d submitted",
                Double(shown) / (now - startTime), 1000 * elapsed / Double(shown),
                image.pixels.width, image.pixels.height, now - lastTick < 0.04 ? "display link" : "timer",
                shown, submitted))
            startTime = now
            shown = 0
            submitted = 0
            elapsed = 0
        }
    }

    func stop() {
        active = false
        slot &+= 1
        if #available(macOS 14.0, *) { (displayLink as? CADisplayLink)?.invalidate() }
        displayLink = nil
        fallback?.invalidate()
        fallback = nil
        probe = nil
        last = nil
        images.clear()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = nil
        layer.isHidden = true
        CATransaction.commit()
    }
}
