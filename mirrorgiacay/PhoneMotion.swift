import AppKit
import Accelerate
import CoreImage
import CoreVideo
import Metal

/// On Macs without Metal, use Accelerate for NV12 stills. Live sharpening runs in
/// Accelerate on both architectures and doesn't depend on the Core Image context.
enum StillRenderer {
    static let accelerated = MTLCreateSystemDefaultDevice() != nil
    static let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: !accelerated])

    static func image(_ buffer: CVPixelBuffer, maximumSide: CGFloat? = nil) -> CGImage? {
        if !accelerated, let frame = softwareImage(buffer) { return frame }
        let input = CIImage(cvPixelBuffer: buffer)
        let long = max(input.extent.width, input.extent.height)
        let factor = min(1, (maximumSide ?? long) / max(1, long))
        let fitted = input.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        return context.createCGImage(fitted, from: fitted.extent.integral, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) ?? softwareImage(buffer)
    }

    /// Some Intel graphics drivers return an empty image from Core Image even
    /// with software rendering requested. Convert the actual NV12 planes instead.
    static func softwareImage(_ buffer: CVPixelBuffer) -> CGImage? {
        let type = CVPixelBufferGetPixelFormatType(buffer)
        let full = type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard full || type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(buffer) == 2,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width.isMultiple(of: 2), height.isMultiple(of: 2),
              let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        guard var conversion = VideoColor.conversion(for: buffer) else { return nil }
        var luma = vImage_Buffer(data: y, height: UInt(height), width: UInt(width),
                                 rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
        var chroma = vImage_Buffer(data: uv, height: UInt(height / 2), width: UInt(width / 2),
                                   rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        var dst = vImage_Buffer(data: canvas.data, height: UInt(height), width: UInt(width), rowBytes: canvas.bytesPerRow)
        guard vImageConvert_420Yp8_CbCr8ToARGB8888(&luma, &chroma, &dst, &conversion, nil, 255, 0) == 0
            else { return nil }
        return canvas.makeImage()
    }
}

/// Localized controls follow the Mac's language. This also respects per-app language settings.
func L(_ english: String, _ vietnamese: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("vi") == true ? vietnamese : english
}

@MainActor
enum PhoneMotion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func duration(_ value: TimeInterval) -> TimeInterval { reduced ? 0 : value }

    static func fade(_ view: NSView, to opacity: CGFloat, over time: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration(time)
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            view.animator().alphaValue = opacity
        }
    }

    /// Animate the presentation only. Hit targets and the model geometry never bounce.
    static func settle(_ layer: CALayer?, from scale: CGFloat, duration: TimeInterval = 0.32) {
        guard !reduced, let layer else { return }
        let animation = CASpringAnimation(keyPath: "transform.scale")
        animation.mass = 1
        animation.stiffness = 340
        animation.damping = 30
        animation.fromValue = scale
        animation.toValue = 1
        animation.duration = duration
        layer.add(animation, forKey: "settle")
    }
}

/// The hidden margins stay transparent until hover. The image, input and rotation
/// all use this same inner rect, so there is no resize when the controls appear.
enum PhoneGeometry {
    static let headroom: CGFloat = 34
    static let rim: CGFloat = 7
    static let horizontalPadding = 2 * rim
    static let verticalPadding = headroom + rim
    static let minimumWidth: CGFloat = 244

    static func outerSize(for screen: CGSize) -> CGSize {
        CGSize(width: screen.width + horizontalPadding, height: screen.height + verticalPadding)
    }

    /// Window frames use screen coordinates (Y up).
    static func screenRect(_ window: CGRect) -> CGRect {
        CGRect(x: window.minX + rim, y: window.minY + rim,
               width: max(0, window.width - horizontalPadding), height: max(0, window.height - verticalPadding))
    }

    static func windowSize(video: CGSize, longSide: CGFloat, in area: CGSize) -> CGSize {
        guard video.width > 0, video.height > 0 else { return .zero }
        let short = min(video.width, video.height)
        let long = max(video.width, video.height)
        let scale = min(max(longSide / long, minimumWidth / short),
                        max(1, area.width - horizontalPadding - 2) / video.width,
                        max(1, area.height - verticalPadding - 5) / video.height)
        return outerSize(for: CGSize(width: (video.width * scale).rounded(),
                                     height: (video.height * scale).rounded()))
    }

    static func frame(video: CGSize, longSide: CGFloat, in area: CGRect, from old: CGRect, turning: Bool) -> CGRect {
        let size = windowSize(video: video, longSide: longSide, in: area.size)
        // On rotation keep the phone's centre. For a normal zoom keep the title bar at hand.
        let y = turning ? old.midY - size.height / 2 : old.maxY - size.height
        return CGRect(x: min(max((old.midX - size.width / 2).rounded(), area.minX), area.maxX - size.width),
                      y: min(max(y.rounded(), area.minY), area.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// CoreDevice's display directions are clockwise, Core Animation on macOS uses Y up.
    /// When control is disabled all we know is the aspect. Use opposite arcs on the way back.
    static func angle(from old: String?, to new: String?, landscape: Bool) -> CGFloat {
        let quarter: CGFloat = .pi / 2
        let orientations = ["rot0", "rot90", "rot180", "rot270"]
        let initial = old.flatMap { orientations.firstIndex(of: $0) } ?? (landscape ? 0 : 3)
        if let new, let final = orientations.firstIndex(of: new) {
            let change = (final - initial + 4) % 4
            if change == 1 { return -quarter }
            if change == 3 { return quarter }
        }
        if !landscape, initial == 1 { return quarter }
        return landscape ? quarter : -quarter
    }

    /// Avoid clipping a corner at the widest point of the turn, even on small displays.
    static func turnScale(for phone: CGSize, in screen: CGSize) -> CGFloat {
        let diagonal = hypot(phone.width, phone.height)
        guard diagonal > 0 else { return 1 }
        return min(0.97, min(screen.width, screen.height) / diagonal)
    }
}

/// A temporary, nonactivating surface gives the rotating phone room outside the old and
/// new window bounds. The real window is resized once, behind the turn. Neither snapshot
/// is stretched across changing aspect ratios and no private window APIs are required.
@MainActor
final class PhoneTurn {
    private let panel: NSPanel
    private let carrier = CALayer()
    private let incoming = CALayer()
    private let destination: CGPoint
    private let finalScale: CGFloat
    private let midScale: CGFloat
    private let toRect: CGRect
    private var started = false
    private var fallback: DispatchWorkItem?
    private var finishWork: DispatchWorkItem?
    private var finished = false
    private weak var owner: NSWindow?
    private let completion: () -> Void
    static let duration: TimeInterval = 0.46

    private static func still(_ image: CVPixelBuffer) -> CGImage? {
        StillRenderer.image(image, maximumSide: 1800)
    }

    init?(owner: NSWindow, to frame: CGRect, radius: CGFloat, old: CVPixelBuffer?, new: CVPixelBuffer,
          availableSize: CGSize? = nil,
          completion: @escaping () -> Void) {
        guard let old, let before = Self.still(old), let after = Self.still(new),
              let screen = availableSize ?? owner.screen?.visibleFrame.size else { return nil }
        self.owner = owner
        self.completion = completion
        let a = PhoneGeometry.screenRect(owner.frame), b = PhoneGeometry.screenRect(frame)
        toRect = b
        let side = ceil(max(hypot(a.width, a.height), hypot(b.width, b.height))) + 96
        let area = CGRect(x: a.midX - side / 2, y: a.midY - side / 2, width: side, height: side)
            .union(CGRect(x: b.midX - side / 2, y: b.midY - side / 2, width: side, height: side)).integral
        destination = CGPoint(x: b.midX - area.minX, y: b.midY - area.minY)
        finalScale = max(b.width, b.height) / max(a.width, a.height)
        midScale = min(1, finalScale) * PhoneGeometry.turnScale(for: a.size, in: screen)

        panel = TurnPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.level = owner.level
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.setFrame(area, display: false)
        let surface = NSView(frame: CGRect(origin: .zero, size: area.size))
        surface.wantsLayer = true
        panel.contentView = surface

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        carrier.bounds = CGRect(origin: .zero, size: a.size)
        carrier.position = CGPoint(x: a.midX - area.minX, y: a.midY - area.minY)
        carrier.shadowColor = NSColor.black.cgColor
        carrier.shadowRadius = 18
        carrier.shadowOpacity = 0.28
        carrier.shadowOffset = CGSize(width: 0, height: -6)
        carrier.shadowPath = CGPath(roundedRect: carrier.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let phone = CALayer()
        phone.frame = carrier.bounds
        phone.contents = before
        phone.contentsGravity = .resizeAspectFill
        phone.cornerCurve = .continuous
        phone.cornerRadius = radius
        phone.masksToBounds = true
        phone.backgroundColor = NSColor.black.cgColor
        incoming.position = CGPoint(x: a.width / 2, y: a.height / 2)
        incoming.bounds = CGRect(x: 0, y: 0, width: a.height, height: a.width)
        incoming.contents = after
        incoming.contentsGravity = .resizeAspectFill
        incoming.opacity = 0
        phone.addSublayer(incoming)
        carrier.addSublayer(phone)
        surface.layer?.addSublayer(carrier)
        CATransaction.commit()
    }

    /// Give the existing control channel a short chance to tell us which way the
    /// phone turned. A missing or slow reply can never block the picture.
    func present(oldOrientation: String?, waitForDirection: Bool) {
        guard let owner else { return }
        panel.order(.above, relativeTo: owner.windowNumber)
        panel.displayIfNeeded()
        owner.alphaValue = 0
        let work = DispatchWorkItem { [weak self] in self?.play(from: oldOrientation, to: nil) }
        fallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (waitForDirection ? 0.065 : 0), execute: work)
    }

    func play(from old: String?, to new: String?) {
        guard !started, !finished else { return }
        started = true
        fallback?.cancel()
        let angle = PhoneGeometry.angle(from: old, to: new, landscape: toRect.width > toRect.height)
        let duration = Self.duration
        let ease = CAMediaTimingFunction(controlPoints: 0.34, 0.02, 0.2, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        incoming.setAffineTransform(CGAffineTransform(rotationAngle: -angle))
        let blend = CAKeyframeAnimation(keyPath: "opacity")
        blend.values = [0, 0, 1, 1]
        blend.keyTimes = [0, 0.30, 0.88, 1]
        blend.duration = duration
        incoming.opacity = 1
        incoming.add(blend, forKey: "changeContents")

        // Animate explicit angles, not interpolated 4×4 matrices. The surface stays
        // rigid and all four rounded corners keep their shape throughout the turn.
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = angle
        turn.timingFunction = ease
        turn.duration = duration
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = carrier.position
        move.toValue = destination
        move.timingFunction = ease
        move.duration = duration
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [1, midScale, finalScale]
        scale.keyTimes = [0, 0.38, 1]
        scale.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
        scale.duration = duration
        carrier.position = destination
        carrier.setAffineTransform(CGAffineTransform(rotationAngle: angle).scaledBy(x: finalScale, y: finalScale))
        carrier.add(turn, forKey: "quarterTurn")
        carrier.add(move, forKey: "centre")
        carrier.add(scale, forKey: "fit")
        CATransaction.commit()

        let finish = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            self.owner?.alphaValue = 1
            // WindowServer may discard an animation when the window goes offscreen,
            // changes Spaces, or becomes occluded. Release the input gate even when
            // AppKit has no presentation to complete. end() is idempotent.
            let fade: TimeInterval = 0.09
            let cleanup = DispatchWorkItem { [weak self] in self?.end() }
            self.finishWork = cleanup
            DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.05, execute: cleanup)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = fade
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in self?.end() }
            })
        }
        finishWork = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: finish)
    }

    func end() {
        guard !finished else { return }
        finished = true
        fallback?.cancel()
        finishWork?.cancel()
        owner?.alphaValue = 1
        panel.orderOut(nil)
        completion()
    }

    /// Only the phone within the transparent panel needs to fit on the display.
    /// AppKit must not move the surrounding padding below the menu bar.
    private final class TurnPanel: NSPanel {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
}
