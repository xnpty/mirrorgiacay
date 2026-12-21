import AVFoundation
import CoreImage
import CoreMediaIO
import Foundation
import QuartzCore

/// Counts only consecutive failures on one USB feed. Transient late frames
/// should never tear down audio or the control tunnel.
struct USBVideoHealth {
    private(set) var missing = 0
    private(set) var damaged = 0
    private var lastRepair: CFTimeInterval?

    mutating func received() {
        missing = 0
        damaged = 0
    }

    mutating func missed(damaged: Bool, now: CFTimeInterval) -> Bool {
        missing += 1
        if damaged { self.damaged += 1 }
        guard self.damaged >= 8 || missing >= 30 else { return false }
        if let lastRepair, now - lastRepair < 5 { return false }
        lastRepair = now
        received()
        return true
    }

    static func format(_ available: [OSType], replacing previous: OSType? = nil) -> OSType? {
        let formats = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                       kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                       kCVPixelFormatType_32BGRA, kCVPixelFormatType_422YpCbCr8]
        let supported = formats.filter(available.contains)
        if let previous, previous != kCVPixelFormatType_32BGRA, supported.contains(kCVPixelFormatType_32BGRA) {
            return kCVPixelFormatType_32BGRA
        }
        return supported.first { $0 != previous } ?? supported.first
    }
}

/// Finds a USB-connected iPhone's screen
/// and runs an AVCaptureSession for it. All callbacks arrive on the main queue.
final class ScreenCapture: NSObject {
    enum State: Equatable {
        case askingPermission
        case permissionDenied
        case waitingForDevice
        case waitingForFrames(deviceName: String)
        case live(deviceName: String)
        case failed(String)
    }

    let session = AVCaptureSession()

    var onStateChange: ((State) -> Void)?
    /// Pixel size of the iPhone's screen stream; changes when the phone rotates.
    var onVideoSizeChange: ((CGSize, CVPixelBuffer?, CVPixelBuffer) -> Void)?
    /// Called (on a background queue) for every frame, with its arrival time. Used for latency measurement.
    var onFrame: ((CFTimeInterval, CVPixelBuffer) -> Void)?
    /// Every video sample as it arrives (frame queue), before anything else looks at it.
    var onSampleBuffer: ((CMSampleBuffer) -> Void)?

    private(set) var state: State = .waitingForDevice {
        didSet { if state != oldValue { let s = state; DispatchQueue.main.async { self.onStateChange?(s) } } }
    }
    private(set) var videoSize: CGSize = .zero
    private(set) var deviceName: String?
    private(set) var deviceUniqueID: String?

    /// On hold while Wi-Fi is the chosen connection: the cable's screen device is let go and not picked up again.
    var onHold = false {
        didSet {
            guard onHold != oldValue else { return }
            if onHold {
                deviceWentAway()
            } else if discovery != nil {
                rescan(reason: "cable chosen")
            }
        }
    }

    var soundVolume: Float = 1 {
        didSet { let v = soundVolume; sessionQueue.async { self.applySound(volume: v) } }
    }

    private let sessionQueue = DispatchQueue(label: "local.mirrorgiacay.session")
    private let frameQueue = DispatchQueue(label: "local.mirrorgiacay.frames", qos: .userInteractive)
    private var videoOutput: AVCaptureVideoDataOutput?      // session queue
    private var frameOutput: AVCaptureVideoDataOutput?      // frame queue
    private var generation = 0                             // main queue
    private var frameGeneration = 0                        // frame queue
    private let audioOutput = AVCaptureAudioPreviewOutput()
    private var currentDevice: AVCaptureDevice?
    private var audioAllowed = false
    private var discovery: AVCaptureDevice.DiscoverySession?
    private var devicesObservation: NSKeyValueObservation?
    private var pollTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    private let bufferLock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var lastFrameSize: CGSize = .zero
    private var gotFirstFrame = false
    private var frameCount = 0
    private var startedAt: CFTimeInterval = 0
    private var watchdog: DispatchWorkItem?
    // Video feed health, logged every 10 s (frame queue only).
    private var windowStart: CFTimeInterval = 0
    private var windowFrames = 0
    private var windowDropped = 0
    private var health = USBVideoHealth()
    private var windowAges: [Double] = []

    // MARK: Start

    func start() {
        state = .askingPermission
        requestPermissions { [weak self] videoOK, audioOK in
            guard let self else { return }
            guard videoOK else { self.state = .permissionDenied; return }
            self.audioAllowed = audioOK
            Self.allowScreenCaptureDevices()
            self.beginDiscovery()
        }
    }

    /// Opts this process in to iOS screen-capture devices. Without it, CoreMediaIO hides USB iPhones/iPads.
    static func allowScreenCaptureDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        let status = CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
                                               UInt32(MemoryLayout<UInt32>.size), &allow)
        Log.info("CoreMediaIO allow-screen-capture-devices -> status \(status)")
    }

    private func requestPermissions(_ done: @escaping (_ video: Bool, _ audio: Bool) -> Void) {
        func ask(_ type: AVMediaType, _ next: @escaping (Bool) -> Void) {
            switch AVCaptureDevice.authorizationStatus(for: type) {
            case .authorized: next(true)
            case .notDetermined: AVCaptureDevice.requestAccess(for: type) { ok in DispatchQueue.main.async { next(ok) } }
            default: next(false)
            }
        }
        ask(.video) { video in
            guard video else { done(false, false); return }
            ask(.audio) { audio in done(true, audio) }
        }
    }

    private func beginDiscovery() {
        var types: [AVCaptureDevice.DeviceType] = []
        if #available(macOS 14.0, *) {
            types = [.external]
        } else {
            types = [.externalUnknown]
        }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: nil, position: .unspecified)
        self.discovery = discovery
        devicesObservation = discovery.observe(\.devices, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.rescan(reason: "discovery changed") }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) { [weak self] _ in
            self?.rescan(reason: "device connected")
        })
        observers.append(center.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: .main) { [weak self] note in
            guard let self, let device = note.object as? AVCaptureDevice else { return }
            if device.uniqueID == self.currentDevice?.uniqueID { self.deviceWentAway() }
            self.rescan(reason: "device disconnected")
        })
        observers.append(center.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            Log.error("capture runtime error: \(error?.localizedDescription ?? "unknown")")
            self?.deviceWentAway()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.rescan(reason: "after runtime error") }
        })
        // CoreMediaIO can publish the iPhone a second or two after the opt-in, and DAL notifications are not always
        // delivered on Ventura, so also poll gently while nothing is connected.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.currentDevice == nil else { return }
            self.rescan(reason: "poll")
        }
        state = .waitingForDevice
        rescan(reason: "start")
    }

    /// The iPhone/iPad screen device is a "muxed" (audio+video) device whose model is "iOS Device".
    static func isIOSScreen(_ device: AVCaptureDevice) -> Bool {
        if device.isContinuityCamera { return false }
        return device.hasMediaType(.muxed) || device.modelID == "iOS Device"
    }

    private func candidateDevices() -> [AVCaptureDevice] {
        let found = discovery?.devices ?? []
        return found.filter(Self.isIOSScreen)
    }

    func isOnlyConnectedScreen(_ id: String) -> Bool {
        let screens = candidateDevices().filter { $0.isConnected }
        return currentDevice?.isConnected == true && currentDevice?.uniqueID == id
            && screens.count == 1 && screens.first?.uniqueID == id
    }

    func rescan(reason: String) {
        guard !onHold else { return }
        if let current = currentDevice, current.isConnected { return }
        guard let device = candidateDevices().first else {
            if currentDevice == nil, state != .permissionDenied { state = .waitingForDevice }
            return
        }
        Log.info("found iOS screen device '\(device.localizedName)' model=\(device.modelID) (\(reason))")
        use(device)
    }

    // MARK: Session

    private func use(_ device: AVCaptureDevice) {
        generation += 1
        let token = generation
        currentDevice = device
        deviceName = device.localizedName
        deviceUniqueID = device.uniqueID
        gotFirstFrame = false
        startedAt = CACurrentMediaTime()
        state = .waitingForFrames(deviceName: device.localizedName)
        scheduleWatchdog(for: device)
        let audio = audioAllowed
        let volume = soundVolume
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let session = self.session
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else { throw NSError(domain: "MirrorGiaCay", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "macOS would not let MirrorGiaCay open the iPhone screen."]) }
                session.addInput(input)
                guard let format = self.attachVideo(generation: token) else {
                    throw NSError(domain: "MirrorGiaCay", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "The iPhone did not provide a supported USB video format."])
                }
                if audio, volume > 0, session.canAddOutput(self.audioOutput) {
                    self.audioOutput.volume = volume
                    session.addOutput(self.audioOutput)
                }
                session.commitConfiguration()
                session.startRunning()
                Log.info("capture session running for '\(device.localizedName)' audio=\(audio) pixelFormat=\(Self.fourCC(format))")
                Self.logFrameRates(device)
                self.logTopology()
            } catch {
                session.commitConfiguration()
                Log.error("could not start capture: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    guard self.generation == token else { return }
                    self.currentDevice = nil
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Called inside a session configuration. Attach the output before querying
    /// formats. A muxed iPhone feed needs an explicit pixel format.
    private func attachVideo(generation token: Int, replacing previous: OSType? = nil) -> OSType? {
        let output = AVCaptureVideoDataOutput()
        guard session.canAddOutput(output) else { return nil }
        output.alwaysDiscardsLateVideoFrames = true
        session.addOutput(output)
        guard let format = USBVideoHealth.format(output.availableVideoPixelFormatTypes, replacing: previous) else {
            session.removeOutput(output)
            return nil
        }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        videoOutput = output
        frameQueue.async {
            if self.frameGeneration != token {
                self.health = USBVideoHealth()
                self.frameGeneration = token
                self.frameCount = 0
                self.windowStart = 0
                self.windowFrames = 0
                self.windowDropped = 0
                self.windowAges.removeAll(keepingCapacity: true)
            }
            self.frameOutput = output
        }
        output.setSampleBufferDelegate(self, queue: frameQueue)
        return format
    }

    /// Replace just the video tap. The last good frame stays on screen,
    /// and neither the audio output nor the paired device is disconnected.
    private func repairVideo(_ output: AVCaptureOutput, token: Int) {
        sessionQueue.async { [weak self] in
            guard let self, let old = self.videoOutput, old === output, self.session.outputs.contains(old) else { return }
            let previous = old.videoSettings[kCVPixelBufferPixelFormatTypeKey as String] as? OSType
            self.session.beginConfiguration()
            self.session.removeOutput(old)
            if let next = self.attachVideo(generation: token, replacing: previous) {
                old.setSampleBufferDelegate(nil, queue: nil)
                Log.info("USB video: recovered output using \(Self.fourCC(next))")
            } else if self.session.canAddOutput(old) {
                self.session.addOutput(old)
                Log.info("USB video: restored the previous output")
            } else {
                Log.error("USB video: could not restore capture output")
            }
            self.session.commitConfiguration()
        }
    }

    /// Muted means the sound path is taken out of the capture session, not just turned down, so the Mac does no
    /// audio work at all for the iPhone.
    private func applySound(volume: Float) {   // session queue
        audioOutput.volume = volume
        let attached = session.outputs.contains(audioOutput)
        let wanted = volume > 0 && audioAllowed && !session.inputs.isEmpty
        guard wanted != attached else { return }
        session.beginConfiguration()
        if wanted {
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        } else {
            session.removeOutput(audioOutput)
        }
        session.commitConfiguration()
        Log.info("iPhone sound on the Mac: \(wanted ? "on" : "off")")
    }

    private func deviceWentAway() {
        guard currentDevice != nil else { return }
        generation += 1
        watchdog?.cancel()
        Log.info("iPhone screen went away")
        currentDevice = nil
        deviceName = nil
        deviceUniqueID = nil
        frameQueue.async {
            self.frameOutput = nil
            self.bufferLock.lock()
            self.latestBuffer = nil
            self.lastFrameSize = .zero
            self.bufferLock.unlock()
        }
        sessionQueue.async { [self] in
            self.videoOutput?.setSampleBufferDelegate(nil, queue: nil)
            self.videoOutput = nil
            session.stopRunning()
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }
            session.commitConfiguration()
        }
        state = .waitingForDevice
    }

    /// A silent output cannot trigger the frame delegate's recovery.
    private func scheduleWatchdog(for device: AVCaptureDevice) {
        watchdog?.cancel()
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.currentDevice?.uniqueID == device.uniqueID, !self.gotFirstFrame else { return }
            Log.error("no video frames \(Int(CACurrentMediaTime() - self.startedAt)) s after start; running=\(self.session.isRunning)")
            self.frameQueue.async {
                guard self.frameGeneration == token, self.frameCount == 0, let output = self.frameOutput else { return }
                self.repairVideo(output, token: token)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self, self.generation == token, !self.gotFirstFrame else { return }
                self.state = .failed("No USB video received. Unlock your iPhone and reconnect the cable.")
            }
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func logTopology() {
        for input in session.inputs {
            for port in input.ports {
                Log.info("  input port media=\(port.mediaType.rawValue) enabled=\(port.isEnabled) format=\(port.formatDescription.map { Self.fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "nil")")
            }
        }
        for output in session.outputs {
            let conns = output.connections.map { c in
                "[\(c.inputPorts.map { $0.mediaType.rawValue }.joined(separator: ",")) enabled=\(c.isEnabled) active=\(c.isActive)]"
            }
            Log.info("  output \(type(of: output)) connections=\(conns.joined(separator: " "))")
        }
    }

    /// Logs the frame rates the iPhone feed offers and asks for the fastest. An earlier low-power-GPU clamp to 30 made
    /// every frame up to ~33 ms staler and halved the distinct swipe positions; the real cost on an old Mac is window
    /// compositing (governed by interactiveFPS, with the display layer's own backpressure dropping frames if the GPU
    /// falls behind), not the source sample rate — decode is cheap — so the source now runs native.
    /// `defaults write local.mirrorgiacay.app sourceFPS -int 30` caps it live (0 = the fastest offered).
    private static func logFrameRates(_ device: AVCaptureDevice) {
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        let text = ranges.map { String(format: "%.0f-%.0f", $0.minFrameRate, $0.maxFrameRate) }.joined(separator: ", ")
        Log.info("video feed: \(device.formats.count) format(s), frame rates [\(text)] fps, current min frame time \(String(format: "%.1f", device.activeVideoMinFrameDuration.seconds * 1000)) ms")
        guard let fastest = ranges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) else { return }
        let override = UserDefaults.standard.object(forKey: "sourceFPS") as? Int
        let target: Double
        switch override {
        case .some(let v) where v > 0: target = Double(v)              // user-chosen cap
        default: target = fastest.maxFrameRate                         // nil (default) or explicit 0 = the fastest offered
        }
        // Turn the target into a minimum frame duration (which caps the maximum fps), kept inside the supported range.
        let fps = max(min(target, fastest.maxFrameRate), fastest.minFrameRate)
        let duration = CMTime(value: 1, timescale: Int32(fps.rounded()))
        guard duration.isValid, duration != device.activeVideoMinFrameDuration else { return }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.unlockForConfiguration()
            Log.info(String(format: "asked the iPhone feed for %.0f fps", fps))
        } catch {
            Log.info("could not change the feed's frame rate: \(error.localizedDescription)")
        }
    }

    /// Frames per second, how old frames are when they reach MirrorGiaCay (from their capture timestamp), and drops.
    private func noteFrame(_ sampleBuffer: CMSampleBuffer, now: CFTimeInterval) {
        if windowStart == 0 { windowStart = now }
        windowFrames += 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if pts.isValid {
            let host = session.synchronizationClock.map { CMSyncConvertTime(pts, from: $0, to: CMClockGetHostTimeClock()) } ?? pts
            let age = (now - host.seconds) * 1000
            if age > -1000 && age < 10_000 { windowAges.append(age) }
        }
        let elapsed = now - windowStart
        guard elapsed >= 10 else { return }
        let ages = windowAges.sorted()
        let median = ages.isEmpty ? "n/a" : String(format: "%.0f ms", ages[ages.count / 2])
        Log.info(String(format: "video feed: %.1f fps, frame age median %@, dropped %d", Double(windowFrames) / elapsed, median, windowDropped))
        windowStart = now; windowFrames = 0; windowDropped = 0; windowAges.removeAll(keepingCapacity: true)
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let text = String(bytes: bytes, encoding: .macOSRoman) ?? "?"
        return bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) ? "'\(text)'" : String(code)
    }

    func reconnect() {
        deviceWentAway()
        rescan(reason: "user asked to reconnect")
    }

    // MARK: Screenshot

    /// Full-resolution image of the latest frame, or nil if nothing has arrived yet.
    func snapshot() -> CGImage? {
        bufferLock.lock(); let buffer = latestBuffer; bufferLock.unlock()
        guard let buffer else { return nil }
        return StillRenderer.image(buffer)
    }
}

extension ScreenCapture: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === frameOutput else { return }
        windowDropped += 1
        if health.missed(damaged: false, now: CACurrentMediaTime()) {
            Log.info("USB video: consecutive missing frames, reconfiguring video")
            repairVideo(output, token: frameGeneration)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === frameOutput else { return }
        let now = CACurrentMediaTime()
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer),
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer), VideoColor.isUsable(buffer, usb: true) else {
            windowDropped += 1
            if health.damaged == 0 { Log.info("USB video: skipped incomplete frame") }
            if health.missed(damaged: true, now: now) {
                Log.info("USB video: consecutive damaged frames, reconfiguring video")
                repairVideo(output, token: frameGeneration)
            }
            return
        }
        health.received()
        onSampleBuffer?(sampleBuffer)
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        bufferLock.lock()
        let sizeChanged = size != lastFrameSize
        let previous = sizeChanged ? latestBuffer : nil
        latestBuffer = buffer
        if sizeChanged { lastFrameSize = size }
        bufferLock.unlock()
        onFrame?(now, buffer)
        noteFrame(sampleBuffer, now: now)
        frameCount += 1
        if sizeChanged || frameCount == 1 {
            let first = frameCount == 1
            let token = frameGeneration
            DispatchQueue.main.async {
                guard self.generation == token else { return }
                if first {
                    self.gotFirstFrame = true
                    self.watchdog?.cancel()
                    Log.info(String(format: "first video frame after %.1f s, format %@", now - self.startedAt,
                                    Self.fourCC(CVPixelBufferGetPixelFormatType(buffer))))
                }
                if sizeChanged {
                    self.videoSize = size
                    Log.info("iPhone screen is \(Int(size.width))x\(Int(size.height))")
                    self.onVideoSizeChange?(size, previous, buffer)
                }
                if first, let name = self.deviceName { self.state = .live(deviceName: name) }
            }
        }
    }
}
