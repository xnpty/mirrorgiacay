import AppKit
import AVFoundation
import CoreImage

/// Hit testing stays in points inside the video, independent of display scale and
/// video processing. A short click here is Home. A drag still starts at the edge.
enum HomeIndicator {
    static func rect(in video: CGRect, spec: DeviceSpec) -> CGRect {
        guard !spec.hasHomeButton, spec.screenCornerRadius > 0, video.width > 0, video.height > 0 else { return .zero }
        let phoneWidth = min(spec.screenPoints.width, spec.screenPoints.height)
        let scale = min(video.width, video.height) / max(1, phoneWidth)
        let wide = video.width > video.height
        let width = min(video.width * 0.42, (wide ? 186 : 136) * scale)
        let height = max(3, 5 * scale)
        return CGRect(x: video.midX - width / 2, y: video.maxY - (wide ? 8.5 : 9.5) * scale,
                      width: width, height: height)
    }

    static func contains(_ p: CGPoint, in video: CGRect, spec: DeviceSpec) -> Bool {
        let line = rect(in: video, spec: spec)
        guard !line.isEmpty, video.contains(p) else { return false }
        return p.x >= line.minX && p.x <= line.maxX && p.y >= line.minY
    }
}

/// Shows the live iPhone screen and turns mouse, trackpad and keyboard input into iPhone gestures.
final class MirrorView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()
    /// Draws frames straight from the capture output (see DirectVideo). Which one shows: `usesDirectDisplay`.
    let direct = DirectVideo()
    let airPlayDisplay = AirPlayDisplay()
    var usesDirectDisplay = false {
        didSet {
            guard usesDirectDisplay != oldValue else { return }
            direct.enabled = usesDirectDisplay
            if !usesDirectDisplay { direct.layer.flushAndRemoveImage() }
            updateVideoLayers()
            Log.info("picture drawing: \(usesDirectDisplay ? "direct" : "preview layer")")
        }
    }
    weak var remote: RemoteControl?
    /// Size of the iPhone stream in pixels; used to find the letterboxed video rectangle. The default is a modern
    /// 19.5:9 iPhone (390×844 pt @3×) so the window waits as a tall, round-cornered phone,
    /// before a device sizes it.
    var videoSize = CGSize(width: 1170, height: 2532) { didSet { needsLayout = true } }
    var pictureDetail = PictureDetail.current {
        didSet { PictureDetail.current = pictureDetail; needsLayout = true }
    }
    var isLive = false {
        didSet {
            guard isLive != oldValue else { return }
            updateVideoLayers()
            needsLayout = true
            if isLive { reveal() } else { airPlayDisplay.stop(); cancelInteractions(); conceal() }
        }
    }

    /// How round the phone's corners are, in this view's points (set by the window as it resizes).
    var cornerRadius: CGFloat = 12 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    // MARK: Real status bar

    /// Paints the phone's real time and battery over iOS's 9:41 in each frame (see StatusBarPainter).
    let statusBar = StatusBarPainter()

    /// Model, clock and battery from the device (nil until lockdown has answered).
    var deviceInfo: DeviceInfo? {
        didSet {
            guard let deviceInfo else { return }
            statusBar.update(info: deviceInfo)
            if deviceInfo.productVersion != oldValue?.productVersion { overlay.refreshTint() }   // its wallpaper
            if deviceInfo.productType != oldValue?.productType || deviceInfo.deviceClass != oldValue?.deviceClass {
                needsLayout = true   // where the status bar is depends on the model
            }
        }
    }

    /// Show the real time and battery instead of iOS's 9:41 (Window > Show Real Time and Battery).
    var showsRealStatusBar = UserDefaults.standard.object(forKey: "showRealStatusBar") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(showsRealStatusBar, forKey: "showRealStatusBar")
            statusBar.enabled = showsRealStatusBar
        }
    }

    /// The connected model, or a best guess from the picture's shape until lockdown says which it is.
    var spec: DeviceSpec {
        let ratio = max(videoSize.width, videoSize.height) / max(1, min(videoSize.width, videoSize.height))
        let deviceClass = deviceInfo?.deviceClass ?? (ratio < 1.6 ? "iPad" : "iPhone")
        return DeviceSpec.lookup(productType: deviceInfo?.productType, deviceClass: deviceClass, videoSize: videoSize)
    }

    private func updateVideoLayers() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        previewLayer.isHidden = !isLive || usesDirectDisplay
        direct.layer.isHidden = !isLive || !usesDirectDisplay
        // The unused path does no work: the preview layer's own feed is switched off while frames are drawn directly.
        if let connection = previewLayer.connection, connection.isEnabled == usesDirectDisplay {
            connection.isEnabled = !usesDirectDisplay
        }
        CATransaction.commit()
    }

    private let overlay = EmptyStateView()
    /// Holds the picture (both drawing paths), so it can be blurred as a whole while it arrives.
    private let pictureLayer = CALayer()
    /// How blurred the picture is when it first shows, in view points.
    static let revealBlurRadius: CGFloat = 25
    /// A still, blurred copy of the last decoded frame, shown over the live picture while the window is being resized
    /// or the phone is rotating, so the picture freezes instead of smearing (Apple's SnapshotBlurringView).
    private let freezeLayer = CALayer()
    private var isFrozen = false
    /// How blurred the frozen frame is, in view points.
    static let freezeBlurRadius: CGFloat = 18
    private let toastView = ToastView()
    private var homePending = false
    var isTurning = false

    // Drag/tap tracking
    private var downTimestamp: TimeInterval = 0
    private var downPointInView: CGPoint = .zero
    private var path: [TouchSample] = []
    private var maxDistance: CGFloat = 0
    // Scroll-to-swipe tracking
    private var scrollPath: [TouchSample] = []
    private var scrollStartTimestamp: TimeInterval = 0
    private var scrollOrigin: CGPoint = .zero
    private var scrollOffset: CGPoint = .zero
    /// True once a trackpad swipe has put its finger down on the iPhone (it's then streamed live, like a drag).
    private var scrollFingerDown = false
    /// A trackpad pinch in progress: where it's centred (view points) and how far it has opened (1 = as it started).
    private var pinchCenter: CGPoint?
    private var pinchScale: CGFloat = 1
    /// A trackpad rotate in progress: where it's centred (view points) and the angle turned so far (radians).
    private var rotateCenter: CGPoint?
    private var rotateAngle: CGFloat = 0
    private var wheelTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor   // black once the picture is live
        layer?.cornerCurve = .continuous
        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = NSColor.black.cgColor
        previewLayer.isHidden = true
        // Core Image filter support is turned on only for the reveal blur (reveal() turns it on, then off once sharp),
        // so steady-state playback uses the plain compositing path, not Core Image's always-offscreen one.
        layer?.addSublayer(pictureLayer)
        pictureLayer.addSublayer(previewLayer)
        direct.layer.isHidden = true
        pictureLayer.addSublayer(direct.layer)
        pictureLayer.addSublayer(airPlayDisplay.layer)
        statusBar.enabled = showsRealStatusBar


        freezeLayer.isHidden = true
        freezeLayer.backgroundColor = NSColor.black.cgColor   // matches the letterbox bars under the picture
        freezeLayer.contentsGravity = .resizeAspect           // letterbox the still exactly as the live layers do
        freezeLayer.cornerCurve = .continuous
        layer?.addSublayer(freezeLayer)

        overlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlay)
        toastView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toastView)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlay.topAnchor.constraint(equalTo: topAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            toastView.centerXAnchor.constraint(equalTo: centerXAnchor),
            toastView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            toastView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.frame = bounds
        previewLayer.frame = bounds
        let scale = window?.backingScaleFactor ?? 1
        let pixels = convertToBacking(videoRect)
        let aligned = CGRect(x: pixels.minX.rounded(), y: pixels.minY.rounded(),
                             width: pixels.width.rounded(), height: pixels.height.rounded())
        direct.layer.contentsScale = scale
        previewLayer.contentsScale = scale
        pictureLayer.contentsScale = scale
        direct.layer.frame = convertFromBacking(aligned)
        direct.setDisplay(pixels: aligned.size, detail: pictureDetail)
        airPlayDisplay.layer.contentsScale = scale
        airPlayDisplay.layer.frame = direct.layer.frame
        airPlayDisplay.setDisplay(aligned.size, detail: pictureDetail)
        freezeLayer.frame = bounds
        CATransaction.commit()
        toastView.maxWidth = bounds.width - 24
        statusBar.setGeometry(isLive ? .make(spec: spec, pictureSize: videoSize) : nil)
    }

    func showEmptyState(symbol: String, title: String, detail: String, button: (String, () -> Void)? = nil, busy: Bool = false) {
        overlay.show(.message(symbol: symbol, title: title, detail: detail, button: button, busy: busy))
    }

    /// "Connecting to <name>", large, on the glass: what shows while the picture is on its way.
    func showConnecting(to name: String) { overlay.show(.connecting(name: name)) }

    /// Just the glass, with nothing on it (a card is about to go on top).
    func showGlass() { overlay.show(.blank) }

    // MARK: The picture arriving and leaving

    private var presentationID = 0

    /// Fade through the waiting screen and bring the first live frame into focus.
    /// Software-only Macs use a composited crossfade without a live blur filter.
    private func reveal() {
        presentationID += 1
        let current = presentationID
        layer?.backgroundColor = NSColor.black.cgColor
        let animate = !PhoneMotion.reduced && window?.isVisible == true
        let blur = animate && StillRenderer.accelerated ? blurFilters(Self.revealBlurRadius) : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.removeAllAnimations()
        if blur != nil { layerUsesCoreImageFilters = true }
        pictureLayer.filters = blur
        pictureLayer.opacity = 1
        CATransaction.commit()
        overlay.pauseAnimation()
        guard animate else {
            overlay.alphaValue = 0
            overlay.isHidden = true
            return
        }
        if blur != nil {
            let focus = CASpringAnimation(keyPath: "filters.blur.inputRadius")
            focus.mass = 1
            focus.stiffness = 165
            focus.damping = 2 * sqrt(165)
            focus.fromValue = Self.revealBlurRadius * (window?.backingScaleFactor ?? 1)
            focus.toValue = 0
            focus.duration = 0.56
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pictureLayer.setValue(0, forKeyPath: "filters.blur.inputRadius")
            pictureLayer.add(focus, forKey: "focus")
            CATransaction.commit()
        }
        PhoneMotion.settle(pictureLayer, from: 1.035, duration: 0.4)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.44
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            overlay.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.presentationID == current, self.isLive else { return }
                self.overlay.isHidden = true
            }
        })
        // A superseded CA completion can arrive late. Never clear a subsequent reveal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.58) { [weak self] in
            guard let self, self.presentationID == current, self.isLive else { return }
            self.overlay.isHidden = true
            self.overlay.pauseAnimation()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.pictureLayer.filters = nil
            CATransaction.commit()
            if !self.isFrozen { self.layerUsesCoreImageFilters = false }
        }
    }

    private func blurFilters(_ radius: CGFloat) -> [CIFilter]? {
        guard let clamp = CIFilter(name: "CIAffineClamp"), let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
        clamp.setValue(NSAffineTransform(), forKey: "inputTransform")
        clamp.name = "clamp"
        blur.name = "blur"
        blur.setValue(radius * (window?.backingScaleFactor ?? 1), forKey: kCIInputRadiusKey)
        return [clamp, blur]
    }

    private func conceal() {
        presentationID += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.removeAllAnimations()
        pictureLayer.filters = nil
        pictureLayer.opacity = 1
        isFrozen = false
        freezeLayer.removeAllAnimations()
        freezeLayer.isHidden = true
        freezeLayer.contents = nil
        freezeLayer.filters = nil
        freezeLayer.opacity = 1
        CATransaction.commit()
        layerUsesCoreImageFilters = false
        overlay.isHidden = false
        overlay.refreshTint()
        layer?.backgroundColor = NSColor.clear.cgColor
        if window?.isVisible == true { PhoneMotion.fade(overlay, to: 1, over: 0.22) }
        else { overlay.alphaValue = 1 }
    }

    // MARK: Privacy snapshot-blur (resize / rotation)

    /// Freeze the picture: show a still, blurred copy of the last decoded frame (`image`, from
    /// `ScreenCapture.snapshot()` / `WirelessSession.snapshot()`) over the live layers, so it can't smear while the
    /// window is dragged or the phone rotates. No-op with no picture or no frame yet.
    func freeze(using image: CGImage?) {
        guard isLive, let image else { return }
        isFrozen = true
        let filters = StillRenderer.accelerated ? blurFilters(Self.freezeBlurRadius) : nil
        if filters != nil { layerUsesCoreImageFilters = true }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        freezeLayer.removeAllAnimations()
        freezeLayer.contents = image
        freezeLayer.frame = bounds
        freezeLayer.filters = filters
        freezeLayer.opacity = 1
        freezeLayer.isHidden = false
        CATransaction.commit()
    }

    /// Let the live picture show again, crossfading the frozen frame out as the stream settles.
    func unfreeze() {
        guard isFrozen else { return }
        isFrozen = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isFrozen else { return }   // a new freeze may have started during the fade
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.freezeLayer.isHidden = true
            self.freezeLayer.contents = nil
            self.freezeLayer.filters = nil
            CATransaction.commit()
            // Drop the offscreen Core Image path, unless the reveal blur is still using it.
            if self.pictureLayer.filters == nil { self.layerUsesCoreImageFilters = false }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = PhoneMotion.duration(0.2)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        freezeLayer.opacity = 0
        freezeLayer.add(fade, forKey: "unfreeze")
        CATransaction.commit()
    }

    func toast(_ text: String) { toastView.show(text) }

    func flash() {
        guard !PhoneMotion.reduced else { return }
        let white = CALayer()
        white.frame = videoRect
        white.backgroundColor = NSColor.white.cgColor
        white.opacity = 0
        layer?.addSublayer(white)
        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0, 0.8, 0]
        anim.duration = 0.35
        white.add(anim, forKey: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { white.removeFromSuperlayer() }
    }

    // MARK: Geometry

    /// Where the iPhone image actually is inside the view (aspect-fit, possibly letterboxed).
    var videoRect: CGRect { AVMakeRect(aspectRatio: videoSize, insideRect: bounds) }

    /// View point -> (0...1, 0...1) on the iPhone screen, top-left origin. Nil when outside the image.
    func normalized(_ p: CGPoint, clamp: Bool = false) -> CGPoint? {
        let r = videoRect
        guard r.width > 0, r.height > 0 else { return nil }
        var x = (p.x - r.minX) / r.width
        var y = (p.y - r.minY) / r.height   // view is flipped: y grows downward, like iOS
        if clamp {
            x = min(max(x, 0.001), 0.999); y = min(max(y, 0.001), 0.999)
        } else if x < 0 || x > 1 || y < 0 || y > 1 {
            return nil
        }
        return CGPoint(x: x, y: y)
    }

    private var canInteract: Bool { isLive && !isTurning && !isFrozen }

    private func noteInput() {
        direct.noteInput()
        airPlayDisplay.noteInput()
    }

    /// End any physical contacts before changing geometry, transport, or keyboard focus.
    func cancelInteractions() {
        wheelTimer?.invalidate()
        wheelTimer = nil
        if let last = path.last, !homePending {
            remote?.liveTouch(.up, atNormalized: CGPoint(x: last.x, y: last.y))
        }
        if pinchCenter != nil {
            let (a, b) = pinchFingers()
            remote?.livePinch(.up, a, b)
        }
        if rotateCenter != nil {
            let (a, b) = rotateFingers()
            remote?.livePinch(.up, a, b)
        }
        liftScrollFinger()
        pinchCenter = nil
        rotateCenter = nil
        path = []
        homePending = false
        scrollPath = []
        scrollOffset = .zero
    }

    // MARK: Mouse and Home indicator

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard canInteract, pinchCenter == nil, rotateCenter == nil, let n = normalized(p) else { return }
        noteInput()
        wheelTimer?.invalidate()
        liftScrollFinger()
        scrollPath = []
        downTimestamp = event.timestamp
        downPointInView = p
        maxDistance = 0
        path = [TouchSample(x: n.x, y: n.y, t: 0)]
        homePending = HomeIndicator.contains(p, in: videoRect, spec: spec)
        if !homePending { remote?.liveTouch(.down, atNormalized: n) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = path.first else { return }
        noteInput()
        let p = convert(event.locationInWindow, from: nil)
        guard let n = normalized(p, clamp: true) else { return }
        maxDistance = max(maxDistance, hypot(p.x - downPointInView.x, p.y - downPointInView.y))
        if homePending {
            guard maxDistance >= 5 else { return }
            homePending = false
            path[0] = TouchSample(x: start.x, y: 1, t: 0)
            remote?.liveTouch(.down, atNormalized: CGPoint(x: start.x, y: 1), edge: 3)
        }
        path.append(TouchSample(x: n.x, y: n.y, t: event.timestamp - downTimestamp))
        remote?.liveTouch(.move, atNormalized: n)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = path.first else { return }
        noteInput()
        defer { path = []; homePending = false }
        let p = convert(event.locationInWindow, from: nil)
        if homePending {
            if hypot(p.x - downPointInView.x, p.y - downPointInView.y) < 5 {
                remote?.press(.home)
            }
            return
        }
        guard let remote else { return }
        let held = event.timestamp - downTimestamp
        let end = normalized(p, clamp: true) ?? CGPoint(x: path[path.count - 1].x, y: path[path.count - 1].y)
        remote.liveTouch(.up, atNormalized: maxDistance < 5 ? CGPoint(x: start.x, y: start.y) : end)
        // remote control service needs the whole gesture on release. The other engines already received it live.
        if maxDistance < 5 {
            remote.mouseGestureEnded(held < 0.45 ? .tap(x: start.x, y: start.y)
                                                 : .longPress(x: start.x, y: start.y, seconds: held))
        } else {
            path.append(TouchSample(x: end.x, y: end.y, t: max(held, (path.last?.t ?? 0) + 0.008)))
            remote.mouseGestureEnded(.drag(path: RemoteControl.simplify(path)))
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard canInteract, path.isEmpty, pinchCenter == nil, rotateCenter == nil, !scrollFingerDown,
              let n = normalized(p) else { return }
        noteInput()
        remote?.longPress(atNormalized: n, seconds: 0.8)
    }

    // MARK: Trackpad / wheel scroll = swipe

    /// A two-finger swipe lifts with the trackpad, leaving inertia to iOS.
    static let swipeStartPoints: CGFloat = 3

    /// The distance between two normalized points, in the iPhone's own points.
    private func phonePoints(_ a: TouchSample, _ b: TouchSample) -> CGFloat {
        let size = spec.screenPoints
        let landscape = videoRect.width > videoRect.height
        let w = landscape ? max(size.width, size.height) : min(size.width, size.height)
        let h = landscape ? min(size.width, size.height) : max(size.width, size.height)
        return hypot(CGFloat(b.x - a.x) * w, CGFloat(b.y - a.y) * h)
    }

    override func scrollWheel(with event: NSEvent) {
        guard canInteract, remote != nil, path.isEmpty else { return }
        noteInput()
        if pinchCenter != nil || rotateCenter != nil { return }   // two fingers spreading is a pinch, two turning a rotate — not a scroll
        // Follow the fingers, whatever the Mac's "natural scrolling" setting (off = macOS reports it inverted).
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        // AppKit sometimes remaps Shift+wheel itself, so translate vertical-only events once.
        let horizontal = event.modifierFlags.contains(.shift) && event.scrollingDeltaX == 0
        let deltaX = horizontal ? event.scrollingDeltaY : event.scrollingDeltaX
        let deltaY: CGFloat = horizontal ? 0 : event.scrollingDeltaY

        // macOS adds its own inertia after your fingers leave the trackpad. Don't pass it through: a real finger lifts
        // and the iPhone does its own fling and page-snap from how fast it was moving at release. Dragging the finger
        // on through macOS's (unbounded) momentum would haul it across whole pages. The finger is up — ignore it.
        if !event.momentumPhase.isEmpty { return }

        let p = convert(event.locationInWindow, from: nil)
        guard videoRect.width > 0, normalized(p) != nil || !scrollPath.isEmpty else { return }

        if event.hasPreciseScrollingDeltas, !event.phase.isEmpty {
            if wheelTimer != nil { endScrollGesture() }
            // Fingers on the trackpad.
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) || scrollPath.isEmpty {
                liftScrollFinger()   // a gesture that lost focus mid-swipe mustn't leave a finger down
                beginScroll(at: p, timestamp: event.timestamp)
            }
            if deltaX != 0 || deltaY != 0 {
                addScroll(dx: deltaX * sign, dy: deltaY * sign, timestamp: event.timestamp)
                putScrollFingerDownIfMoved()
                moveScrollFingerLive()
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                // Lift at once, keeping the release speed, so the iPhone flings and snaps the way it does for a finger.
                endScrollGesture()
            }
        } else {
            // A wheel has no explicit end event. Send motion immediately.
            // Only lifting the finger needs a short inactivity deadline.
            guard deltaX != 0 || deltaY != 0 else { return }
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 40
            let dx = deltaX * scale, dy = deltaY * scale
            if scrollPath.isEmpty { beginScroll(at: p, timestamp: event.timestamp) }
            let before = scrollPath.last
            addScroll(dx: dx, dy: dy, timestamp: event.timestamp)
            if let before, let after = scrollPath.last, before.x == after.x && before.y == after.y,
               hypot(dx, dy) >= Self.swipeStartPoints {
                // A long wheel turn reached a screen edge. Start a new swipe
                // inside the same column or row, without dragging the old one back.
                endScrollGesture()
                var origin = p
                if abs(dy) >= abs(dx) { origin.y = videoRect.midY } else { origin.x = videoRect.midX }
                beginScroll(at: origin, timestamp: event.timestamp)
                addScroll(dx: dx, dy: dy, timestamp: event.timestamp)
            }
            putScrollFingerDownIfMoved()
            moveScrollFingerLive()
            wheelTimer?.invalidate()
            let timer = Timer(timeInterval: 0.065, repeats: false) { [weak self] _ in self?.endScrollGesture() }
            wheelTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// Put the iPhone finger down (at the scroll's start) once it has really moved, so resting two fingers never taps.
    private func putScrollFingerDownIfMoved() {
        guard !scrollFingerDown, let start = scrollPath.first, let last = scrollPath.last,
              phonePoints(start, last) >= Self.swipeStartPoints else { return }
        scrollFingerDown = true
        remote?.liveTouch(.down, atNormalized: CGPoint(x: start.x, y: start.y))
    }

    private func moveScrollFingerLive() {
        guard scrollFingerDown, let last = scrollPath.last else { return }
        let p = CGPoint(x: last.x, y: last.y)
        remote?.liveTouch(.move, atNormalized: p)
    }

    private func endScrollGesture() {
        wheelTimer?.invalidate()
        wheelTimer = nil
        // remote control service can't stream a finger, so it gets the whole swipe once it's over.
        if remote?.usesWDA == true, scrollPath.count >= 2, hypot(scrollOffset.x, scrollOffset.y) > 3 {
            var timed = scrollPath
            if let last = timed.last, last.t > 0, last.t < 0.065 {
                timed = timed.map { TouchSample(x: $0.x, y: $0.y, t: $0.t * 0.065 / last.t) }
            }
            remote?.mouseGestureEnded(.drag(path: RemoteControl.simplify(timed)))
        }
        liftScrollFinger()
        scrollPath = []
        scrollOffset = .zero
    }

    // MARK: Trackpad pinch = two-finger pinch on the iPhone; smart zoom (two-finger double-tap) = double tap

    /// How far apart the two iPhone fingers start, as a share of the screen's width, and how much a trackpad pinch
    /// opens them: macOS reports a full pinch as roughly +1, which feels too small on a phone without a boost.
    static let pinchStartSpread: CGFloat = 0.2
    static let pinchBoost: CGFloat = 1.5
    /// How far each of the two rotate fingers sits from where the gesture is centred, as a share of the picture's
    /// width. ~0.18 of the width on each side gives iOS two clearly separate fingers to read a turn from.
    static let rotateRadius: CGFloat = 0.18

    override func magnify(with event: NSEvent) {
        guard canInteract, path.isEmpty, let remote else { super.magnify(with: event); return }
        guard remote.canPinch else {
            // A pinch the active engine can't send: surface it (once, when the gesture begins) as a first-class
            // alert instead of silently doing nothing. `pinchUnavailable()` chooses alert vs. not-ready toast.
            if event.phase.contains(.began) { remote.pinchUnavailable() }
            super.magnify(with: event)
            return
        }
        noteInput()
        let p = convert(event.locationInWindow, from: nil)
        if event.phase.contains(.began) || (pinchCenter == nil && event.phase.contains(.changed)) {
            guard normalized(p) != nil, rotateCenter == nil else { return }   // a rotate owns the two fingers
            liftScrollFinger()
            scrollPath = []
            pinchCenter = p
            pinchScale = 1
            let (a, b) = pinchFingers()
            remote.livePinch(.down, a, b)
        }
        guard pinchCenter != nil else { return }
        pinchScale = min(max(pinchScale * (1 + event.magnification), 0.2), 8)
        let (a, b) = pinchFingers()
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            remote.livePinch(.up, a, b)
            pinchCenter = nil
        } else {
            remote.livePinch(.move, a, b)
        }
    }

    /// The two iPhone fingers for the pinch as it stands, side by side around where it started.
    private func pinchFingers() -> (CGPoint, CGPoint) {
        let center = pinchCenter ?? .zero
        let spread = min(max(pow(pinchScale, Self.pinchBoost), 0.3), 4.5)
        let half = videoRect.width * Self.pinchStartSpread * spread / 2
        let a = normalized(CGPoint(x: center.x - half, y: center.y), clamp: true) ?? .zero
        let b = normalized(CGPoint(x: center.x + half, y: center.y), clamp: true) ?? .zero
        return (a, b)
    }

    override func smartMagnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard canInteract, path.isEmpty, let remote, let n = normalized(p) else { super.smartMagnify(with: event); return }
        noteInput()
        remote.doubleTap(atNormalized: n)
    }

    // MARK: Trackpad rotate = two-finger rotate on the iPhone (two fingers orbiting the centre)

    /// A trackpad two-finger rotation becomes two fingers turning around the centre on the iPhone, through the same
    /// two-point Indigo path as a pinch, so Maps, photos and other rotatable views turn. Like `magnify`, it runs only
    /// on the native engine (`canPinch`) and is mutually exclusive with a pinch and a scroll.
    override func rotate(with event: NSEvent) {
        guard canInteract, path.isEmpty, let remote, remote.canPinch else { super.rotate(with: event); return }
        noteInput()
        let p = convert(event.locationInWindow, from: nil)
        if event.phase.contains(.began) || (rotateCenter == nil && event.phase.contains(.changed)) {
            guard normalized(p) != nil, pinchCenter == nil else { return }   // a pinch owns the two fingers
            liftScrollFinger()
            scrollPath = []
            rotateCenter = p
            rotateAngle = 0
            let (a, b) = rotateFingers()
            remote.livePinch(.down, a, b)
        }
        guard rotateCenter != nil else { return }
        // AppKit reports each event's turn in degrees (counter-clockwise positive). The view is flipped (y grows
        // downward, like iOS), so negate to turn the fingers the way the trackpad turns.
        rotateAngle -= CGFloat(event.rotation) * .pi / 180
        let (a, b) = rotateFingers()
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            remote.livePinch(.up, a, b)
            rotateCenter = nil
        } else {
            remote.livePinch(.move, a, b)
        }
    }

    /// The two iPhone fingers for the rotate as it stands: opposite each other across where it started, at a fixed
    /// radius, turned by the angle so far. (A pinch changes the spread; a rotate only the angle.)
    private func rotateFingers() -> (CGPoint, CGPoint) {
        let center = rotateCenter ?? .zero
        let radius = videoRect.width * Self.rotateRadius
        let dx = cos(rotateAngle) * radius, dy = sin(rotateAngle) * radius
        let a = normalized(CGPoint(x: center.x - dx, y: center.y - dy), clamp: true) ?? .zero
        let b = normalized(CGPoint(x: center.x + dx, y: center.y + dy), clamp: true) ?? .zero
        return (a, b)
    }

    /// Ends a live trackpad swipe on the iPhone where the finger is now.
    private func liftScrollFinger() {
        wheelTimer?.invalidate()
        wheelTimer = nil
        guard scrollFingerDown else { return }
        scrollFingerDown = false
        if let last = scrollPath.last { remote?.liveTouch(.up, atNormalized: CGPoint(x: last.x, y: last.y)) }
    }

    private func beginScroll(at p: CGPoint, timestamp: TimeInterval) {
        scrollOrigin = p
        scrollOffset = .zero
        scrollStartTimestamp = timestamp
        if let n = normalized(p, clamp: true) { scrollPath = [TouchSample(x: n.x, y: n.y, t: 0)] }
    }

    private func addScroll(dx: CGFloat, dy: CGFloat, timestamp: TimeInterval) {
        guard !scrollPath.isEmpty else { return }
        scrollOffset.x += dx
        scrollOffset.y += dy
        let p = CGPoint(x: scrollOrigin.x + scrollOffset.x, y: scrollOrigin.y + scrollOffset.y)
        guard let n = normalized(p, clamp: true) else { return }
        let t = max(timestamp - scrollStartTimestamp, (scrollPath.last?.t ?? 0) + 0.008)
        scrollPath.append(TouchSample(x: n.x, y: n.y, t: t))
    }

    // MARK: Keyboard = iPhone keyboard (tap a text field first)

    override func keyDown(with event: NSEvent) {
        guard let remote, canInteract else { super.keyDown(with: event); return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            super.keyDown(with: event); return
        }
        noteInput()
        switch event.keyCode {
        case 51: remote.key(.backspace)
        case 117: remote.key(.forwardDelete)
        case 36, 76: remote.key(.enter)
        case 48: remote.key(.tab)
        case 53: remote.key(.escape)
        case 123: remote.key(.left)
        case 124: remote.key(.right)
        case 125: remote.key(.down)
        case 126: remote.key(.up)
        default:
            guard let chars = event.characters, !chars.isEmpty else { return }
            // Skip function keys (F1, Home, etc. arrive as private-use characters).
            if chars.unicodeScalars.contains(where: { (0xF700...0xF8FF).contains($0.value) }) { return }
            // Send the physical key and let the iPhone apply its own keyboard layout, so £, @, " and the rest come out
            // right on a non-US Mac keyboard. Option-made characters (é, €…) have no iPhone key, so send those as text
            // (the WDA engine types them; native control leaves them for copy–paste).
            if !event.modifierFlags.contains(.option), chars.utf8.count == 1,
               let usage = VirtualKeyboard.usage(forKeyCode: event.keyCode) {
                remote.key(.keyStroke(text: chars, usage: usage, shift: event.modifierFlags.contains(.shift)))
            } else {
                remote.key(.text(chars))
            }
        }
    }

    /// Read the Mac clipboard only when Paste is explicitly requested.
    @objc func paste(_ sender: Any?) {
        guard canInteract, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        noteInput()
        remote?.paste(text)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

// MARK: - Character Viewer / Emoji & Symbols

/// Minimal text-input client so the macOS Character Viewer (Edit ▸ Emoji & Symbols) can insert a chosen glyph. The
/// inserted string is routed through the same path as typing (.text), which sends it to the iPhone — ASCII on the
/// virtual keyboard, non-ASCII (emoji, accents) via the pasteboard + ⌘V in NativeControl. mirrorgiacay does not
/// implement RTI/marked-text, so composition is a no-op; this is the pasteboard workaround.
extension MirrorView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        guard canInteract, let remote, !text.isEmpty else { return }
        noteInput()
        remote.key(.text(text))
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(bounds, to: nil))
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}

// MARK: - The glass ("Connecting to iPhone", "Plug in your iPhone…")

/// What fills the phone while there's no picture: the default Light wallpaper of the phone's iOS version (see
/// `PhoneWallpaper`), and on it either "Connecting to <name>" in large type or a short message with a button, in dark
/// or white text to suit the wallpaper.
final class EmptyStateView: NSView {
    enum Content {
        case blank
        case connecting(name: String)
        case message(symbol: String, title: String, detail: String, button: (String, () -> Void)?, busy: Bool)
    }

    private let tint = WallpaperView()
    private let content = NSStackView()
    private let icon = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private let title = NSTextField(wrappingLabelWithString: "")
    /// The name while connecting, filling with white from the bottom up.
    private let connectingName = FillingText()
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let button = GlassButton("", target: nil, action: nil)
    private var buttonAction: (() -> Void)?
    /// What's on the glass now, to tell a real change (crossfaded) from the same message again (left alone).
    private var shown = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)

        tint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: leadingAnchor), tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.topAnchor.constraint(equalTo: topAnchor), tint.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        icon.symbolConfiguration = .init(pointSize: 40, weight: .light)
        caption.font = .systemFont(ofSize: 13, weight: .medium)
        caption.alignment = .center
        title.alignment = .center
        title.maximumNumberOfLines = 2   // "Looking for your iPhone SE (2nd generation)…" takes two lines
        detail.font = .systemFont(ofSize: 13)
        detail.alignment = .center
        detail.maximumNumberOfLines = 0
        // Long names and messages truncate or wrap; they never push the window wider than the phone.
        for label in [caption, title, detail] { label.setContentCompressionResistancePriority(.init(490), for: .horizontal) }
        spinner.style = .spinning
        spinner.controlSize = .small
        button.target = self
        button.action = #selector(buttonPressed)
        button.setContentCompressionResistancePriority(.init(480), for: .horizontal)

        for v in [icon, caption, connectingName, title, detail, spinner, button] as [NSView] { content.addArrangedSubview(v) }
        content.wantsLayer = true
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 10
        content.setCustomSpacing(2, after: caption)
        content.setCustomSpacing(14, after: icon)
        content.setCustomSpacing(18, after: detail)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            // A little above the middle, where the eye goes on a phone.
            NSLayoutConstraint(item: content, attribute: .centerY, relatedBy: .equal, toItem: self,
                               attribute: .centerY, multiplier: 0.86, constant: 0),
            content.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            title.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            connectingName.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 270),
        ])
        refreshTint()
        show(.blank)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let clicks fall through except on the button.
        guard !isHidden else { return nil }
        guard let hit = super.hitTest(point) else { return nil }
        return hit === button || hit.isDescendant(of: button) ? hit : self
    }

    /// Shows the wallpaper for the phone's iOS version (the last one it reported), with text to suit.
    func refreshTint() {
        let look = PhoneWallpaper.current()
        tint.image = look.image
        guard look.isLight != isLightStyle else { return }
        isLightStyle = look.isLight
        applyTextStyle()
    }

    private var isLightStyle: Bool?

    /// Dark text on a light wallpaper, white text (softly shadowed, on a faint shade) on a darker one.
    private func applyTextStyle() {
        let light = isLightStyle ?? false
        appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        tint.shade = light ? 0 : 0.20
        let ink: (CGFloat) -> NSColor = { light ? NSColor(calibratedWhite: 0, alpha: $0) : NSColor(calibratedWhite: 1, alpha: $0) }
        var shadow: NSShadow?
        if !light {
            shadow = NSShadow()
            shadow?.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.35)
            shadow?.shadowBlurRadius = 10
            shadow?.shadowOffset = NSSize(width: 0, height: -1)
        }
        icon.contentTintColor = ink(light ? 0.8 : 1)
        caption.textColor = ink(light ? 0.6 : 0.75)
        title.textColor = ink(light ? 0.85 : 1)
        detail.textColor = ink(light ? 0.75 : 0.88)
        connectingName.isDark = light
        for v in [icon, caption, title, detail, connectingName] as [NSView] { v.shadow = shadow }
    }

    func pauseAnimation() {
        connectingName.isFilling = false
        spinner.stopAnimation(nil)
        shown = ""
    }

    func show(_ new: Content) {
        let key: String
        switch new {
        case .blank: key = "blank"
        case .connecting(let name): key = "connecting \(name)"
        case .message(let symbol, let title, let detail, let button, let busy):
            key = [symbol, title, detail, button?.0 ?? "", busy ? "busy" : ""].joined(separator: "|")
        }
        if case .message(_, _, _, let button, _) = new { buttonAction = button?.1 }
        else { buttonAction = nil }
        guard key != shown else { return }
        let first = shown.isEmpty
        shown = key
        guard !first, window?.isVisible == true, !isHidden, !PhoneMotion.reduced else {
            content.alphaValue = 1
            apply(new)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = PhoneMotion.duration(0.12)
            self.content.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.shown == key else { return }
                self.apply(new)
                PhoneMotion.fade(self.content, to: 1, over: 0.25)
                PhoneMotion.settle(self.content.layer, from: 0.97)
            }
        })
    }

    private func apply(_ new: Content) {
        icon.isHidden = true; caption.isHidden = true; title.isHidden = true
        detail.isHidden = true; button.isHidden = true
        connectingName.isHidden = true; connectingName.isFilling = false
        spinner.stopAnimation(nil); spinner.isHidden = true
        switch new {
        case .blank:
            break
        case .connecting(let name):
            caption.stringValue = L("Connecting to", "Đang kết nối với")
            caption.isHidden = false
            connectingName.text = name
            connectingName.availableWidth = bounds.width - 40
            connectingName.isHidden = false
            connectingName.isFilling = true
        case .message(let symbol, let titleText, let detailText, let buttonInfo, let busy):
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.isHidden = false
            title.font = .systemFont(ofSize: 20, weight: .semibold)
            title.stringValue = titleText
            title.isHidden = titleText.isEmpty
            detail.stringValue = detailText
            detail.isHidden = detailText.isEmpty
            if let buttonInfo {
                button.label = buttonInfo.0
                button.isHidden = false
            }
            if busy { spinner.isHidden = false; spinner.startAnimation(nil) }
        }
    }

    @objc private func buttonPressed() { buttonAction?() }

    override func layout() {
        super.layout()
        connectingName.availableWidth = bounds.width - 40
        let titleWidth = max(80, bounds.width - 48)
        if abs(title.preferredMaxLayoutWidth - titleWidth) > 0.5 { title.preferredMaxLayoutWidth = titleWidth }
        let lineWidth = min(270, titleWidth)
        if abs(detail.preferredMaxLayoutWidth - lineWidth) > 0.5 { detail.preferredMaxLayoutWidth = lineWidth }
    }
}

// MARK: - The name, filling in

/// Large text that starts faint and fills with white from the bottom up, then fades back and fills again, for as
/// long as `isFilling` is true while connecting. A long name is set smaller to fit
/// (down to 20 points), then cut short.
final class FillingText: NSView {
    var text = "" { didSet { guard text != oldValue else { return }; base.stringValue = text; fill.stringValue = text; fitFont() } }
    /// The most room the name may take; it shrinks to fit.
    var availableWidth: CGFloat = 300 { didSet { if abs(availableWidth - oldValue) > 0.5 { fitFont() } } }
    var isFilling = false { didSet { if isFilling != oldValue { restart() } } }
    /// Dark text (for a light background) instead of white.
    var isDark = false {
        didSet {
            base.textColor = isDark ? NSColor(calibratedWhite: 0, alpha: 0.38) : NSColor(calibratedWhite: 1, alpha: 0.46)
            fill.textColor = isDark ? NSColor(calibratedWhite: 0, alpha: 0.85) : .white
        }
    }

    static let fullSize: CGFloat = 28
    static let smallestSize: CGFloat = 20
    /// One round: fill (most of it), hold, fade back.
    static let cycle: CFTimeInterval = 2.4

    private let base = NSTextField(labelWithString: "")
    private let fill = NSTextField(labelWithString: "")
    private let fillHolder = NSView()
    private let sweep = CAGradientLayer()
    private var sweptHeight: CGFloat = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        base.textColor = NSColor(calibratedWhite: 1, alpha: 0.32)
        fill.textColor = .white
        for label in [base, fill] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.init(490), for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        fillHolder.wantsLayer = true
        fillHolder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(base)
        addSubview(fillHolder)
        fillHolder.addSubview(fill)
        for (outer, inner) in [(self as NSView, base as NSView), (self, fillHolder), (fillHolder, fill)] {
            NSLayoutConstraint.activate([
                inner.leadingAnchor.constraint(equalTo: outer.leadingAnchor),
                inner.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
                inner.topAnchor.constraint(equalTo: outer.topAnchor),
                inner.bottomAnchor.constraint(equalTo: outer.bottomAnchor),
            ])
        }
        // From the bottom of the text (the layer's y = 0: the view isn't flipped) up.
        sweep.startPoint = CGPoint(x: 0.5, y: 0)
        sweep.endPoint = CGPoint(x: 0.5, y: 1)
        sweep.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor, NSColor.clear.cgColor]
        fillHolder.layer?.mask = sweep
        fitFont()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func fitFont() {
        var size = Self.fullSize
        let natural = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width
        if natural > availableWidth, natural > 0 {
            size = max(Self.smallestSize, (size * availableWidth / natural).rounded(.down))
        }
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        if base.font != font { base.font = font; fill.font = font }
    }

    override func layout() {
        super.layout()
        // The mask: opaque for the name's height, a soft edge, then clear for the name's height again. Sliding it up
        // fills the name in from the bottom.
        let height = bounds.height, edge = max(12, height * 0.6)
        let total = height * 2 + edge
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sweep.frame = CGRect(x: 0, y: -(height + edge), width: bounds.width, height: total)
        if total > 0 {
            sweep.locations = [0, NSNumber(value: Double(height / total)), NSNumber(value: Double((height + edge) / total)), 1]
        }
        CATransaction.commit()
        if abs(height - sweptHeight) > 0.5 { sweptHeight = height; restart() }
    }

    private func restart() {
        sweep.removeAllAnimations()
        if PhoneMotion.reduced {
            fillHolder.layer?.mask = nil
            return
        }
        guard isFilling, sweptHeight > 0 else { return }
        fillHolder.layer?.mask = sweep
        let edge = max(12, sweptHeight * 0.6)
        let start = sweep.position.y
        let slide = CAKeyframeAnimation(keyPath: "position.y")
        slide.values = [start, start + sweptHeight + edge, start + sweptHeight + edge]
        slide.keyTimes = [0, 0.64, 1]
        slide.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.45, 0, 0.35, 1), CAMediaTimingFunction(name: .linear)]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0, 0]
        fade.keyTimes = [0, 0.8, 0.96, 1]
        let round = CAAnimationGroup()
        round.animations = [slide, fade]
        round.duration = Self.cycle
        round.repeatCount = .infinity
        sweep.add(round, forKey: "fill")
    }
}

// MARK: - Toast

final class ToastView: NSVisualEffectView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private var hideWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
        appearance = NSAppearance(named: .vibrantDark)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.maximumNumberOfLines = 3
        // A long message wraps; it never pushes the window wider (a window gives way to anything above priority 500).
        // Just below a window's own size (500): the message keeps its natural width when there's room, but never
        // pushes the window wider. Long ones wrap at the phone's width (see layout).
        label.setContentCompressionResistancePriority(.init(490), for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Long messages wrap at the widest the toast can be on the phone (the phone's width less the margins).
    var maxWidth: CGFloat = 300 {
        didSet {
            let wrap = max(80, maxWidth - 28)
            guard abs(label.preferredMaxLayoutWidth - wrap) > 0.5 else { return }
            label.preferredMaxLayoutWidth = wrap
            label.invalidateIntrinsicContentSize()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String) {
        label.stringValue = text
        hideWork?.cancel()
        PhoneMotion.fade(self, to: 1, over: 0.15)
        PhoneMotion.settle(layer, from: 0.96)
        let work = DispatchWorkItem { [weak self] in
            if let self { PhoneMotion.fade(self, to: 0, over: 0.30) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(2.5, Double(text.count) / 18), execute: work)
    }
}
