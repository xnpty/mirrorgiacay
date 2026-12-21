// Offline AppKit checks. Compiled separately by tools/test-native-ui.sh.
// Never starts capture, opens a tunnel or sends an event to a physical device.
import AppKit
import AVFoundation
import ImageIO

/// AppKit doesn't expose public gesture event factories. Override only the fields
/// read by the phone, so the full view → controller → wire message path runs.
private final class TestGesture: NSEvent {
    var gesturePhase: NSEvent.Phase = .began
    var point = CGPoint.zero
    var degrees: Float = 0
    var zoom: CGFloat = 0
    var delta = CGPoint.zero
    var mods: NSEvent.ModifierFlags = []
    var momentum: NSEvent.Phase = []
    var time: TimeInterval = 10
    override var phase: NSEvent.Phase { gesturePhase }
    override var locationInWindow: NSPoint { point }
    override var rotation: Float { degrees }
    override var magnification: CGFloat { zoom }
    override var scrollingDeltaX: CGFloat { delta.x }
    override var scrollingDeltaY: CGFloat { delta.y }
    override var isDirectionInvertedFromDevice: Bool { true }
    override var momentumPhase: NSEvent.Phase { momentum }
    var precise = true
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var modifierFlags: NSEvent.ModifierFlags { mods }
    override var timestamp: TimeInterval { time }
}

private final class RecordingBackend: ControlBackend {
    var onExit: ((String) -> Void)?
    var onReply: ((String, Double, [String: Any]) -> Void)?
    var isRunning = true
    let supportsMultiTouch = true
    var supportsDirectTyping = true
    var deviceOSMajor: Int? = 27
    var messages: [[String: Any]] = []
    var requests: [String] = []
    func start(udid: String?) async throws {}
    func stop() { isRunning = false }
    func send(_ message: [String: Any], kind: String?) {
        messages.append(message)
        if let kind { requests.append(kind) }
    }
    var ops: [String] { messages.compactMap { $0["op"] as? String } }
    func reset() { messages = []; requests = [] }
}

@main
@MainActor
private enum MirrorUITests {
    static var assertions = 0
    static var failures = 0

    static func check(_ valid: Bool, _ name: String) {
        assertions += 1
        if !valid { print("FAIL   \(name)"); failures += 1 }
    }

    static func all<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
        root.subviews.flatMap { view -> [T] in
            if let v = view as? T { return [v] }
            return all(view, type)
        }
    }

    static func save(_ view: NSView, name: String) {
        guard let path = ProcessInfo.processInfo.environment["MIRRORGIACAY_PREVIEWS"] else { return }
        let folder = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        let png = image.representation(using: .png, properties: [:])
        try? png?.write(to: folder.appendingPathComponent(name + ".png"))
    }

    // Render the same offscreen view twice. The rim may change the transparent
    // corners, but every opaque pixel of the phone must stay identical.
    static func rgba(_ view: NSView) -> [UInt8] {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return [] }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage else { return [] }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { storage in
            let context = CGContext(data: storage.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    static func testMenu(_ controller: MirrorWindowController) {
        let delegate = AppDelegate()
        let main = delegate.buildMenu(for: controller)
        check(main.items.first?.title == "MirrorGiaCay", "app menu name")
        let about = main.items.first?.submenu?.items.first
        check(about?.action == #selector(AppDelegate.showAbout) && about?.target === delegate, "About menu")
        let project = "xnpty/mirrorgiacay"
        check(MirrorWindowController.repoPage.absoluteString == "https://github.com/\(project)", "source link")
        check(UpdateChecker.latestReleaseAPI.absoluteString == "https://api.github.com/repos/\(project)/releases/latest", "update link")
        check(UpdateChecker.latestReleasePage.absoluteString == "https://github.com/\(project)/releases/latest", "release link")
        check(UpdateChecker.isNewer("v2.3.4", than: "1.0.0") && UpdateChecker.isNewer("2.3.4", than: "2.0.0") &&
              !UpdateChecker.isNewer("v2.3.4", than: "2.3.4"), "release update and equal-tag comparison")
        check(UpdateChecker.isNewer("v3.6", than: "2.3.4") && !UpdateChecker.isNewer("v3.6.0", than: "3.6"),
              "two-component release tag updates an older version exactly once")
        check(UpdateChecker.isNewer("v3.7", than: "3.6") && !UpdateChecker.isNewer("v3.7", than: "3.7"),
              "3.6 recognizes the 3.7 update without prompting 3.7 users again")
        let edit = main.item(withTitle: L("Edit", "Sửa"))?.submenu
        let compose = edit?.items.first { $0.action == #selector(MirrorWindowController.composeText) }
        check(compose?.keyEquivalent == "t" && compose?.isHidden == true && compose?.target === controller,
              "manual editor hidden until a supported older phone connects")
        check(edit?.items.first { $0.action == #selector(MirrorView.paste(_:)) }?.keyEquivalent == "v", "paste shortcut")
        let device = main.item(withTitle: L("Device", "Thiết bị"))?.submenu
        check(device?.items.contains { $0.action == #selector(MirrorWindowController.useAppleMirroring) } == true, "system app handoff")
        let air = main.item(withTitle: "AirPlay")?.submenu
        let entry = air?.items.first { $0.action == #selector(MirrorWindowController.openAirPlay) }
        check(entry?.keyEquivalent == "5" && entry?.keyEquivalentModifierMask == .command, "AirPlay shortcut")
        check(entry?.target === controller, "AirPlay is accessible while reading the welcome page")
        check(device?.items.contains { $0.action == #selector(MirrorWindowController.openAirPlay) } == true, "Device menu shortcut to AirPlay")
        #if canImport(AirPlayLink)
        check(AirPlaySession.available, "native AirPlay integration")
        #endif
        guard let view = main.item(withTitle: L("View", "Xem"))?.submenu else {
            check(false, "View menu")
            return
        }
        let actions = [#selector(MirrorWindowController.pressHome), #selector(MirrorWindowController.openAppSwitcher),
                       #selector(MirrorWindowController.openSpotlight), #selector(MirrorWindowController.openControlCenter)]
        for (i, action) in actions.enumerated() {
            let entry = view.items.first { $0.action == action }
            check(entry?.keyEquivalent == String(i + 1) && entry?.keyEquivalentModifierMask == .command, "shortcut \(i + 1)")
        }
        let levels = view.item(withTitle: L("Sharpness", "Độ nét"))?.submenu?.items ?? []
        check(levels.map(\.title) == PictureDetail.allCases.map(\.title), "all sharpness levels")
        check(levels.allSatisfy { $0.target === controller }, "sharpness directed to phone")
        for item in levels { _ = controller.validate(item) }
        check(levels.filter { $0.state == .on }.map(\.tag) == [PictureDetail.current.rawValue], "one active sharpness")
        print("Checked MirrorGiaCay menus, shortcuts and active video setting")
    }

    static func testGeometry() {
        let sizes = [CGSize(width: 1170, height: 2532), CGSize(width: 750, height: 1334),
                     CGSize(width: 1320, height: 2868), CGSize(width: 2048, height: 2732)]
        let displays = [CGRect(x: 0, y: 26, width: 1280, height: 675),
                        CGRect(x: -2048, y: -120, width: 2048, height: 1080)]
        for display in displays {
            for size in sizes {
                let landscape = CGSize(width: size.height, height: size.width)
                var previous = CGRect(x: display.maxX - 360, y: display.minY, width: 360, height: 600)
                for long: CGFloat in [300, 660, 980, 2560] {
                    for video in [size, landscape, size] {
                        let frame = PhoneGeometry.frame(video: video, longSide: long, in: display, from: previous, turning: true)
                        let visible = PhoneGeometry.screenRect(frame)
                        check(display.contains(frame), "window stays on screen \(frame)")
                        check(abs(visible.width - visible.height * video.width / video.height) <= 1.5, "no stretch \(frame)")
                        check(min(visible.width, visible.height) >= PhoneGeometry.minimumWidth, "minimum size")
                        let scale = PhoneGeometry.turnScale(for: visible.size, in: display.size)
                        check(hypot(visible.width, visible.height) * scale <= min(display.width, display.height) + 0.5, "turn fits")
                        previous = frame
                    }
                }
            }
        }
        check(PhoneGeometry.angle(from: "rot0", to: "rot90", landscape: true) == -.pi/2, "clockwise")
        check(PhoneGeometry.angle(from: "rot90", to: "rot0", landscape: false) == .pi/2, "reverse clockwise")
        check(PhoneGeometry.angle(from: "rot0", to: "rot270", landscape: true) == .pi/2, "counterclockwise")
        check(PhoneGeometry.angle(from: "rot270", to: "rot0", landscape: false) == -.pi/2, "reverse counterclockwise")
        check(PhoneGeometry.angle(from: nil, to: nil, landscape: true) == -PhoneGeometry.angle(from: nil, to: nil, landscape: false),
              "view-only return arc")
        let input = NativeControl.toPanel(0.25, 0.75, "rot90")
        check(input.0 == 0.75 && input.1 == 0.75, "90-degree touch mapping")
        let reverse = NativeControl.toPanel(0.25, 0.75, "rot270")
        check(reverse.0 == 0.25 && reverse.1 == 0.25, "270-degree touch mapping")
        let se = DeviceSpec.lookup(productType: "iPhone12,8", deviceClass: "iPhone", videoSize: sizes[1])
        check(HomeIndicator.rect(in: CGRect(origin: .zero, size: sizes[1]), spec: se).isEmpty, "no phantom Home on SE")
        print("Checked geometry on two displays, rotation directions and the Home hit area")
    }

    static func testReceiverPanel(_ window: NSWindow) {
        let receiver = AirPlaySession()
        guard let root = receiver.previewPanel(near: window, failure: "Bonjour error -65555") else {
            check(false, "missing AirPlay panel"); return
        }
        func visibleButtons() -> [NSButton] {
            root.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        }
        func text() -> String {
            root.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined()
        }
        check(receiver.active && !receiver.connected && !receiver.streaming, "error stays visible without becoming a stream")
        check(text().contains("-65555") && !text().contains("MirrorGiaCay-ABCD"), "no false advertisement")
        check(visibleButtons().count == 3, "stop, settings and retry")
        for button in visibleButtons() { check(root.bounds.contains(button.frame), "airplay action in bounds") }
        save(root.superview ?? root, name: "AirPlayBlocked")
        visibleButtons().last?.performClick(nil)
        check(receiver.active && !text().contains("-65555"), "retry keeps same panel")
        _ = receiver.previewPanel(near: window, failure: "Bonjour error -65570")
        check(visibleButtons().count == 3 && text().contains("-65570"), "policy denied can retry")
        _ = receiver.previewPanel(near: window, failure: "Listener failed")
        check(visibleButtons().count == 2 && text().contains("Listener failed"), "other failures omit permission settings")
        visibleButtons().last?.performClick(nil)
        _ = receiver.previewPanel(near: window, failure: nil)
        check(text().contains("MirrorGiaCay-ABCD"), "show exact name only when advertised")
        check(visibleButtons().count == 2 && visibleButtons().last?.isEnabled == false, "no unpaired gestures")
        receiver.canControl = true
        check(visibleButtons().last?.isEnabled == true, "paired Control Center button")
        root.window?.appearance = NSAppearance(named: .aqua)
        save(root.superview ?? root, name: "AirPlayLight")
        root.window?.appearance = NSAppearance(named: .darkAqua)
        save(root.superview ?? root, name: "AirPlayReady")
        visibleButtons().first?.performClick(nil)
        check(!receiver.active && !receiver.streaming, "stop from panel")
        print("Checked AirPlay permission, retry, pairing instructions and stop")
    }

    static func testPlaybackHandoff() {
        let sender = Data([192, 0, 2, 4])
        let different = Data([192, 0, 2, 7])
        for input in [true, false] {
            for live in [true, false] {
                for host in [sender, different] {
                    let reuse = WirelessSession.canAdoptSender(sender, host: host, hasInput: input, hasLivePreview: live)
                    check(reuse == (host == sender && input && !live), "airplay handoff only retains an idle screen connection")
                }
            }
        }
        check(!WirelessSession.canAdoptSender(Data(), host: Data(), hasInput: true, hasLivePreview: false),
              "an unknown sender cannot take over input")
        for key in ["enter", "escape"] {
            check(NativeControl.endsTyping(["op": "key", "name": key]), "release stream after \(key)")
        }
        for key in [0x28, 0x29, 0x58] {
            check(NativeControl.endsTyping(["op": "typekey", "usage": UInt8(key)]), "physical commit key \(key)")
        }
        for op in ["up", "path", "button", "doubleHome"] {
            check(NativeControl.endsTyping(["op": op]), "release keyboard after \(op)")
        }
        for op in ["down", "move", "ping", "display", "typekey", "type", "paste", "key"] {
            check(!NativeControl.endsTyping(["op": op, "usage": 4, "name": "backspace"]), "preserve keyboard during \(op)")
        }
        check(NativeControl.keyboardIdleSeconds(airPlay: false) == 20 &&
              NativeControl.keyboardIdleSeconds(airPlay: true) <= 2, "only shorten AirPlay keyboard stream")
        print("Checked AirPlay handoff, preview retirement and temporary keyboard capture")
    }

    static func testPhoneSwitching() {
        let defaults = UserDefaults.standard
        let keys = ["wifiPhoneUDID", "wifiPhoneName", "lastProductType", "controlEnabled", "wdaURL"]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        for key in keys { defaults.removeObject(forKey: key) }
        defaults.set("iPhone14,5", forKey: "lastProductType")
        let first = WiFiAddress(text: "192.0.2.12")!, second = WiFiAddress(text: "192.0.2.22")!
        let v6 = WiFiAddress(text: "2001:db8::111")!
        let mapped = WiFiAddress(text: "::ffff:192.0.2.22")!
        check(first.host != second.host && mapped.host == second.host, "IPv4 and IPv6 mapped address identity")
        check(WiFiAddress(peer: first.host)?.text == first.text, "IPv4 sender round trip")
        check(WiFiAddress(peer: v6.host)?.text == v6.text, "IPv6 sender round trip")
        check(WiFiAddress(peer: WiFiAddress(text: "fe80::1234")!.host) == nil, "link-local IPv6 needs an interface")
        check(WiFiAddress(sockaddr: Data(first.sockaddr.prefix(5))) == nil, "short network record rejected")
        check(WiFiAddress(peer: Data()) == nil, "missing peer rejected")
        let a = USBMux.Device(deviceID: 1, udid: "01-A", connectionType: "Network", networkAddress: first.sockaddr)
        let b = USBMux.Device(deviceID: 2, udid: "02-B", connectionType: "Network", networkAddress: second.sockaddr)
        let c = USBMux.Device(deviceID: 3, udid: "03-C", connectionType: "Network", networkAddress: mapped.sockaddr)
        let charging = USBMux.Device(deviceID: 4, udid: "01-A", connectionType: "USB")
        let other = USBMux.Device(deviceID: 5, udid: "02-B", connectionType: "USB")
        check(PhoneDiscovery.select([a,b], preferred: "01-A", peer: second.host) == .network(b), "second iPhone overrides cached first")
        check(PhoneDiscovery.select([b,charging,a], preferred: "01a", peer: second.host) == .network(b), "socket peer wins over another charging phone")
        check(PhoneDiscovery.select([a,b], preferred: nil, peer: nil) == .multiple, "multiple phones with no sender")
        check(PhoneDiscovery.select([b,c], preferred: "02-B", peer: second.host) == .multiple, "ambiguous address rejected")
        check(PhoneDiscovery.select([b,b], preferred: nil, peer: nil) == .network(b), "duplicate network records deduplicated")
        check(PhoneDiscovery.select([other,a], preferred: "01-A", peer: nil) == .usb(other), "new cable when stale Wi-Fi phone remains")
        check(PhoneDiscovery.select([other,charging], preferred: "01-A", peer: second.host) == .multiple, "never assume the old cable in an AirPlay session")
        check(PhoneDiscovery.select([b], preferred: "01-A", peer: second.host) == .network(b), "new network phone without USB")
        check(PhoneDiscovery.select([a], preferred: "02-B", peer: nil) == .none,
              "unplugging B does not switch input back to A")
        check(PhoneDiscovery.select([a], preferred: nil, peer: second.host) == .none,
              "unrelated Wi-Fi phone cannot become the new selection")
        check(USBMux.usbDevice(in: [other, charging, a], matching: "01a") == charging, "match USB device by capture ID")
        check(USBMux.usbDevice(in: [other, a], matching: "01a") == nil, "a different cable cannot receive input")
        check(USBMux.usbDevice(in: [other, charging], matching: nil) == nil, "no implicit first phone")
        check(USBMux.usbDevice(in: [other, a], matching: nil) == other, "single USB device when no identifier is provided")
        let opaque = UUID().uuidString
        func resolve(_ devices: [USBMux.Device], _ id: String, sole: Bool = true, name: String? = "Phone") -> USBMux.Device? {
            USBMux.captureDevice(in: devices, id: id, name: "Phone", soleScreen: sole) { _ in name }
        }
        check(resolve([a, charging], opaque) == charging, "opaque capture ID maps to one trusted wired phone")
        check(resolve([a, charging], opaque, name: nil) == nil, "opaque ID must wait for trust")
        check(resolve([a, charging], opaque, name: "Other") == nil, "wrong name fails closed")
        check(resolve([charging, other], opaque) == nil, "two USB phones cannot select an opaque capture")
        check(resolve([charging], opaque, sole: false) == nil, "multiple screen devices block name fallback")
        check(resolve([charging], "02-B") == nil, "a real mismatched UDID cannot fall back to a name")
        check(resolve([other, charging], "01a", sole: false, name: nil) == charging, "an exact wired identifier wins")
        check(resolve([a], opaque) == nil, "network devices do not qualify as USB input")
        check(resolve([charging], "") == nil, "a missing capture ID blocks control")
        check(VirtualKeyboard.streamFlag(for: "02-B") == VirtualKeyboard.streamFlag(for: "02b") &&
              VirtualKeyboard.streamFlag(for: "01-A") != VirtualKeyboard.streamFlag(for: "02-B"),
              "keyboard activity and recovery follow the correct device")
        check(PhoneDiscovery.matches(udid: "02b", selected: b.udid, host: mapped.host, peer: second.host), "verified peer can receive input")
        check(!PhoneDiscovery.matches(udid: a.udid, selected: b.udid, host: second.host, peer: second.host), "wrong device at same address refused")
        check(!PhoneDiscovery.matches(udid: a.udid, selected: a.udid, host: first.host, peer: second.host), "old paired device cannot receive new sender input")
        check(!PhoneDiscovery.matches(udid: a.udid, selected: a.udid, host: first.host, peer: nil), "no routing by device name alone")
        check(AirPlaySession.senderProductType("iPhone16,2") == "iPhone16,2", "iPhone product code")
        check(AirPlaySession.senderProductType("Custom iPhone 13") == nil, "a display name cannot select a model")
        check(DeviceSpec.modelName(productType: "iPhone99,9") == "iPhone", "unknown model has generic name")
        let controller = MirrorWindowController()
        check(controller.testingModelName == "iPhone", "ignore a cached iPhone 13 before discovery")
        var frame: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 360, 780, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &frame) == 0)
        let pixel = frame!
        CVPixelBufferLockBaseAddress(pixel, [])
        for plane in 0...1 {
            memset(CVPixelBufferGetBaseAddressOfPlane(pixel, plane), 128,
                   CVPixelBufferGetBytesPerRowOfPlane(pixel, plane) * CVPixelBufferGetHeightOfPlane(pixel, plane))
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        let old = RecordingBackend()
        controller.remote.connectForTesting(old)
        let (session, panel) = controller.previewAirPlay(model: "iPhone16,2", address: second.host, frame: pixel)
        check(controller.testingModelName == "iPhone 15 Pro Max", "sender model replaces cached model")
        check(controller.source == .wifi && session.streaming && session.last === pixel, "unpaired video stays live")
        check(!old.isRunning && !controller.remote.state.isReady, "old control session detached before first frame")
        check(controller.controlEnabled && controller.testingPairingCheck, "continue discovery after AirPlay starts")
        let menu = NSMenuItem(title: "", action: #selector(MirrorWindowController.toggleControl), keyEquivalent: "k")
        _ = controller.validate(menu)
        check(menu.state == .mixed && menu.title.contains("iPhone"), "menu reports setup pending")
        var incorrect = [String]()
        controller.remote.onToast = { incorrect.append($0) }
        controller.remote.liveTouch(.down, atNormalized: .init(x: 0.4, y: 0.4))
        controller.remote.key(.text("try"))
        check(incorrect.isEmpty && old.messages.isEmpty && session.showingHelpForTesting, "no false off toast or leaked input")
        controller.toggleControl()
        check(controller.controlEnabled && session.streaming && session.last === pixel, "Command-K during setup leaves video and control preference on")
        let buttons = all(panel, NSButton.self)
        func press(_ label: String) {
            let action = buttons.first { $0.title == label && !$0.isHidden }
            check(action != nil && action?.isEnabled == true, "action available \(label)")
            action?.performClick(nil)
        }
        press(L("View Only", "Chỉ xem"))
        check(!controller.controlEnabled && !controller.testingPairingCheck && session.controlSetup == .viewOnly, "respect view only")
        controller.remote.key(.text("discard"))
        check(!controller.controlEnabled && session.streaming, "a key doesn't enable control")
        press(ControlSetup.viewOnly.button)
        check(controller.controlEnabled && controller.testingPairingCheck, "re-enable control with same video")
        let setupSteps: [ControlSetup] = [.pair,.wirelessPairing,.multiple,.trust,.developerMode,.enableWiFi,.enablingWiFi,.searching,.notFound,.connecting,.preparing("Preparing…"),.problem("Check Wi-Fi."),.viewOnly]
        for step in setupSteps {
            session.updateControlSetup(step)
            let text = all(panel, NSTextField.self)
            check(text.contains { $0.stringValue == step.title }, "setup title \(step)")
            check(text.contains { $0.stringValue == step.detail }, "setup instructions \(step)")
            check(buttons.contains { !$0.isHidden && $0.title == step.button && $0.isEnabled == !step.busy }, "setup action \(step)")
            let visible = buttons.filter { !$0.isHidden }
            for (i, button) in visible.enumerated() {
                check(panel.bounds.contains(button.frame), "control button inside panel")
                check(!visible.dropFirst(i+1).contains { button.frame.intersects($0.frame) }, "buttons don't overlap")
            }
            if step == .developerMode { save(panel.superview ?? panel, name: "AirPlayDeveloper") }
            if step == .enableWiFi { save(panel.superview ?? panel, name: "AirPlayControl") }
            if step == .notFound { save(panel.superview ?? panel, name: "AirPlayNetwork") }
        }
        session.updateControlSetup(.searching)
        session.showPlaybackIssue("H.264 decoder stalled")
        session.updateControlSetup(.notFound)
        check(all(panel, NSTextField.self).contains { $0.stringValue == L("Video paused", "Video đang tạm dừng") },
              "input progress leaves recovery instructions visible")
        session.receive(pixel)
        check(session.controlSetup == .notFound && all(panel, NSTextField.self).contains { $0.stringValue == ControlSetup.notFound.title },
              "most recent setup status returns after video recovers")
        let current = RecordingBackend()
        controller.remote.connectForTesting(current)
        check(session.canControl && session.controlSetup == nil && !session.showingHelpForTesting, "ready dismisses only setup help")
        check(!controller.testingPairingCheck, "idle device checks stop once ready")
        controller.remote.liveTouch(.down, atNormalized: CGPoint(x: 0.5, y: 0.4))
        controller.remote.liveTouch(.up, atNormalized: CGPoint(x: 0.5, y: 0.4))
        controller.remote.key(.text("Tiếng Việt"))
        check(current.ops == ["down", "up", "type"] && old.messages.isEmpty, "only new target receives current input")
        controller.toggleControl()
        check(!controller.controlEnabled && !current.isRunning && session.streaming, "Command-K while ready turns input off")
        session.stop()
        check(session.peer == nil && session.productType == nil && !session.streaming, "sender identity expires with session")
        check(controller.testingModelName == "iPhone", "no stale model after disconnect")
        print("Checked Wi-Fi device handoff, sender binding, delayed pairing, view only, no leaked input and setup panel")
    }

    static func testControlStates() {
        typealias Input = RemoteControl.State
        let live = WirelessSession.State.live(name: "iPhone")
        func step(_ wifi: WirelessSession.State, _ cable: ControlSetup.Cable = .nothing,
                  _ input: Input = .off, enabled: Bool = true, hasPhone: Bool = true,
                  busy: Bool = false, wireless: Bool = false, progress: String? = nil) -> ControlSetup? {
            ControlSetup.pending(enabled: enabled, input: input, hasPhone: hasPhone, cable: cable,
                                 wireless: wifi, enablingWiFi: busy, canPairWirelessly: wireless, progress: progress)
        }
        check(step(.off, hasPhone: false) == .pair, "fresh Mac")
        check(step(.off, hasPhone: false, wireless: true) == .wirelessPairing, "nearby pairing available")
        check(step(.needsCable(name: "Phone")) == .pair, "unpaired device")
        check(step(.off, .untrusted) == .trust, "approve this Mac")
        check(step(.off, .needsWiFiSwitch(udid: "A", name: "Phone")) == .enableWiFi, "Wi-Fi disabled for this device")
        let unset: [String: Any] = ["SupportsWifiSyncing": true, "SupportsWifi": true, "EnableWifiDebugging": false]
        check(Lockdown.wifiConnectionsEnabled(in: unset) == false, "offer wireless setup on a newly trusted phone")
        check(Lockdown.wifiConnectionsEnabled(in: ["EnableWifiConnections": true]) == true, "honor explicit Wi-Fi opt-in")
        check(Lockdown.wifiConnectionsEnabled(in: ["EnableWifiConnections": false]) == false, "honor explicit Wi-Fi opt-out")
        check(Lockdown.wifiConnectionsEnabled(in: ["SupportsWifiSyncing": false]) == nil, "no unsupported Wi-Fi offer")
        check(Lockdown.wifiConnectionsEnabled(in: ["EnableWifiDebugging": true]) == nil, "debugging is not Wi-Fi sync")
        check(Lockdown.wifiConnectionsEnabled(in: nil) == nil, "missing domain remains unknown")
        check(ControlSetup.notFound.detail.contains("AirPlay") && ControlSetup.notFound.detail.contains("USB"),
              "separate connected video from missing input")
        check(step(.off, .ready, busy: true) == .enablingWiFi, "one write per user action")
        check(step(.developerModeOff(name: "Phone")) == .developerMode, "Developer Mode on this iPhone")
        check(step(.notFound(name: "Phone"), .nothing, .noPhone) == .notFound, "identify missing wireless control")
        check(step(.connecting(name: "Phone"), progress: "Download") == .preparing("Download"), "download progress stays visible")
        check(step(.searching(name: "Phone")) == .searching, "searching for phone")
        check(step(live, .ready, .noPhone) == .connecting, "wait for input readiness")
        check(step(live, .ready, .failed("issue")) == .problem("issue"), "show actual input error")
        check(step(live, .ready, .ready(iOS: nil)) == nil, "ready")
        check(step(.off, .untrusted, enabled: false) == .viewOnly, "control explicitly off")
        check(WirelessSession.setupFailure("Apple's signing server refused: test") != nil, "signing failures distinguished from discovery")
        check(WirelessSession.setupFailure("NOTFOUND") == nil, "no false signing status")
    }

    static func testTurn(_ window: NSWindow) {
        func frame(_ width: Int, _ height: Int, _ value: Int32) -> CVPixelBuffer {
            var out: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &out) == 0)
            let image = out!
            CVPixelBufferLockBaseAddress(image, [])
            for index in 0...1 {
                memset(CVPixelBufferGetBaseAddressOfPlane(image, index), index == 0 ? value : 128,
                       CVPixelBufferGetBytesPerRowOfPlane(image, index) * CVPixelBufferGetHeightOfPlane(image, index))
            }
            CVPixelBufferUnlockBaseAddress(image, [])
            return image
        }
        let portrait = frame(360, 780, 180)
        let landscape = frame(780, 360, 100)
        let receiver = AirPlaySession()
        var firsts: [Bool] = []
        var samples: [CMSampleBuffer] = []
        var resumed = 0
        receiver.onPicture = { sample, previous, pixel, first in
            check(CMSampleBufferGetImageBuffer(sample) === pixel, "AirPlay sample wraps the latest image")
            check(first ? previous == nil : previous === portrait, "AirPlay rotation gets the actual previous image")
            firsts.append(first)
            samples.append(sample)
        }
        receiver.onStop = { wasLive in if wasLive { resumed += 1 } }
        receiver.receive(portrait)
        for missing in [1, 4] {
            let damaged = frame(780, 360, 92)
            CVPixelBufferLockBaseAddress(damaged, [])
            let length = CVPixelBufferGetBytesPerRowOfPlane(damaged, 1) * CVPixelBufferGetHeightOfPlane(damaged, 1)
            memset(CVPixelBufferGetBaseAddressOfPlane(damaged, 1), 0, length / missing)
            CVPixelBufferUnlockBaseAddress(damaged, [])
            receiver.receive(damaged)
            check(receiver.last === portrait && firsts == [true], "retain last good image on partially cleared UV plane")
        }
        receiver.receive(landscape)
        check(firsts == [true,false] && receiver.last === landscape, "AirPlay live state")
        receiver.stop()
        receiver.stop()
        check(resumed == 1 && !receiver.streaming && receiver.last == nil, "resume paired mode only once")
        if samples.count == 2 {
            let queue = AirPlayImageQueue()
            queue.submit(samples[0], display: CGSize(width: 180, height: 390), detail: .sharp)
            queue.finishWork()
            let old = queue.take()
            check(old?.source === portrait && old?.pixels.width == 180, "presentation uses actual screen pixels")
            for i in 0..<120 {
                let wide = i % 2 != 0
                let target = wide ? CGSize(width: 390, height: 180) : CGSize(width: 180, height: 390)
                queue.submit(samples[i % 2], display: target, detail: .extraSharp)
            }
            queue.finishWork()
            let latest = queue.take()
            check(latest?.source === landscape && latest?.pixels.height == 180, "latest orientation wins")
            check(queue.take() == nil, "no queue of stale frames")
            var copy: CMSampleBuffer?
            var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            let nextFrame = frame(360, 780, 142)
            let result = CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: nextFrame,
                formatDescription: CMSampleBufferGetFormatDescription(samples[0])!, sampleTiming: &time, sampleBufferOut: &copy)
            if result == noErr, let copy {
                for age in [0.013, 0.020, 0.042] {
                    queue.submit(samples[0], display: .zero, detail: .original, received: 10)
                    queue.finishWork()
                    queue.submit(copy, display: .zero, detail: .original, received: 10.008)
                    queue.finishWork()
                    if age < 0.026 {
                        check(queue.take(now: 10 + age)?.source === portrait, "short burst uses the current refresh")
                    }
                    check(queue.take(now: 10 + age + 0.017)?.source === nextFrame, "newest frame survives a burst")
                    check(queue.take() == nil, "an old burst cannot add latency")
                }
                queue.submit(samples[0], display: .zero, detail: .original, received: 2)
                queue.submit(copy, display: .zero, detail: .original, received: 2.009)
                queue.finishWork()
                check(queue.take(now: 2.015, interactive: true)?.source === nextFrame && queue.take() == nil,
                      "interactive frame bypasses a queued burst")
                var ready = 0
                check(queue.take(interactive: true, ifEmpty: { ready += 1 }) == nil, "empty interactive refresh")
                queue.submit(copy, display: .zero, detail: .original)
                queue.finishWork()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                check(ready == 1 && queue.take()?.source === nextFrame, "wake on first prepared touch response")
                var paced = 0
                for i in 0..<60 {
                    let t = 1 + Double(i) / 30
                    queue.submit(samples[0], display: .zero, detail: .original, received: t + 0.001)
                    queue.submit(copy, display: .zero, detail: .original, received: t + 0.014)
                    queue.finishWork()
                    if queue.take(now: t + 1.0/60.0)?.source === portrait { paced += 1 }
                    if queue.take(now: t + 2.0/60.0)?.source === nextFrame { paced += 1 }
                }
                check(paced == 120, "120/120 unique ordered images across jittery 60 Hz refreshes")
                print("Checked \(paced)/120 ordered pictures with uneven arrival times and immediate touch priority")
            } else { check(false, "second sample for simulated Wi-Fi burst") }
            for (image, level) in [(old,191),(latest,98)] {
                guard let image, let data = image.pixels.dataProvider?.data,
                      let base = CFDataGetBytePtr(data) else { check(false,"image bytes"); continue }
                let rows = (0..<image.pixels.height)
                let valid = rows.allSatisfy { row in
                    let line = base.advanced(by: row * image.pixels.bytesPerRow)
                    return stride(from: 0, to: image.pixels.width, by: 8).allSatisfy { x in
                        abs(Int(line[4 * x + 1]) - level) < 3
                    }
                }
                check(valid, "whole immutable image, including first and last row")
            }
            queue.submit(samples[1], display: .zero, detail: .original)
            queue.clear()
            queue.finishWork()
            check(queue.take() == nil, "late frame never returns after disconnect")
            print("Checked atomic presentation, 120 rapid frame changes and clearing in-flight work")
        }
        if let still = StillRenderer.softwareImage(portrait),
           let data = still.dataProvider?.data, let px = CFDataGetBytePtr(data) {
            check(still.width == 360 && still.height == 780, "unchanged screen shot size")
            check(px[0] == 255 && abs(Int(px[1]) - 191) <= 2, "visible CPU snapshot, correct level")
        } else { check(false, "software snapshot unavailable") }
        var done = 0
        let target = CGRect(origin: CGPoint(x: 60, y: 120), size: PhoneGeometry.outerSize(for: CGSize(width: 780, height: 360)))
        let size = CGSize(width: 1440, height: 900)
        let missing = PhoneTurn(owner: window, to: target, radius: 48, old: nil, new: landscape, availableSize: size) {}
        check(missing == nil, "skip animation without old frame")
        guard let turn = PhoneTurn(owner: window, to: target, radius: 48, old: portrait, new: landscape,
                                   availableSize: size, completion: { done += 1 }) else {
            check(false, "turn creation")
            return
        }
        turn.play(from: "rot0", to: "rot90")
        turn.play(from: "rot0", to: "rot270")
        turn.end()
        turn.end()
        check(done == 1 && window.alphaValue == 1, "interrupted turn restores window exactly once")
        if let normal = PhoneTurn(owner: window, to: target, radius: 48, old: portrait, new: landscape,
                                  availableSize: size, completion: { done += 1 }) {
            window.alphaValue = 0
            normal.play(from: "rot0", to: "rot270")
            RunLoop.main.run(until: Date().addingTimeInterval(PhoneTurn.duration + 0.35))
            check(done == 2 && window.alphaValue == 1, "completed turn restores live window once")
            normal.end()
            check(done == 2, "completion is idempotent")
        } else { check(false, "normal turn creation") }
        print("Checked visible rotation snapshots and interrupted animation cleanup")
    }

    static func testLaunchIntro() {
        for choice in [true, false] {
            let intro = LaunchIntroController()
            var answers: [Bool] = []
            intro.onFinish = { answers.append($0) }
            guard let window = intro.window, let root = window.contentView else {
                check(false, "missing welcome window")
                return
            }
            root.layoutSubtreeIfNeeded()
            check(root.bounds.size == CGSize(width: 640, height: 680), "welcome size")
            let labels = root.subviews.compactMap { $0 as? NSTextField }
            check(labels.count == 9, "title and four welcome rows")
            check(labels.contains { $0.stringValue.contains("USB") && $0.stringValue.contains("Wi-Fi") &&
                $0.stringValue.contains(L("Trust", "Tin cậy")) }, "first USB pairing visible on welcome page")
            for label in labels where label.maximumNumberOfLines == 2 {
                let measured = (label.stringValue as NSString).boundingRect(
                    with: CGSize(width: label.bounds.width - 4, height: 200), options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: label.font!])
                check(measured.height <= label.bounds.height, "welcome instructions fit: \(label.stringValue)")
            }
            check(all(root, NSImageView.self).filter { $0.image != nil }.count == 4, "welcome symbols")
            let buttons = all(root, NSButton.self)
            check(buttons.count == 3, "link and two actions")
            if choice { save(root.superview ?? root, name: "Welcome") }
            let button = buttons.first { $0.keyEquivalent == (choice ? "\r" : "\u{1b}") }
            if choice { check(button?.title.contains("AirPlay") == true, "visible AirPlay action on welcome page") }
            button?.performClick(nil)
            button?.performClick(nil)
            check(answers == [choice], "welcome completes exactly once")
        }
        let network = USBMux.Device(deviceID: 1, udid: "A", connectionType: "Network")
        let other = USBMux.Device(deviceID: 2, udid: "B", connectionType: "Network")
        let usb = USBMux.Device(deviceID: 3, udid: "C", connectionType: "USB")
        check(MirrorWindowController.finderPhone(in: [network]) == network, "paired network phone candidate")
        check(MirrorWindowController.finderPhone(in: [network, other]) == nil, "ambiguous network phones")
        check(MirrorWindowController.finderPhone(in: [usb]) == nil, "USB is not wireless")
        print("Checked welcome artwork, actions and paired Wi-Fi discovery")
    }

    static func testChooser(_ controller: MirrorWindowController, _ win: NSWindow, _ phone: MirrorView) {
        let root = win.contentView!
        var choices: [Connection?] = []
        ConnectionChooser.show(on: win, suggested: .cable, cancellable: false) { choices.append($0) }
        root.layoutSubtreeIfNeeded()
        guard let chooser = all(root, ConnectionChooser.self).first else { check(false, "chooser"); return }
        check(win.firstResponder === chooser, "chooser receives keyboard")
        check(choices.isEmpty && controller.connection == nil, "no implicit capture")
        check(chooser.bounds.size == phone.bounds.size, "chooser fits phone")
        check(win.title == "MirrorGiaCay", "app name in the window title")
        check(all(chooser, NSTextField.self).contains { $0.stringValue == "MirrorGiaCay" }, "app name in the chooser")
        let host = root as! PhoneWindowRoot
        host.onPointer?(CGPoint(x: root.bounds.midX, y: root.bounds.maxY - 6))
        root.layoutSubtreeIfNeeded()
        func checkJoinedTitle() {
            guard let bar = all(root, PhoneBar.self).first,
                  let material = all(root, PhoneSurround.self).first,
                  let backingIndex = root.subviews.firstIndex(of: material),
                  let phoneIndex = root.subviews.firstIndex(of: phone) else {
                check(false, "missing joined title bar")
                return
            }
            check(backingIndex < phoneIndex, "backdrop is behind the phone")
            check(material.hitTest(.zero) == nil, "backdrop never intercepts a click")
            check(bar.frame.minY == phone.frame.maxY && bar.frame.width == root.bounds.width, "title meets phone exactly")
            check(!bar.frame.intersects(phone.frame) && bar.frame.height == PhoneGeometry.headroom, "no title controls over phone")
            check(material.frame == root.bounds, "one piece of glass around entire body")
            check(phone.frame == PhoneGeometry.screenRect(root.bounds), "no change in screen dimensions")
            check(phone.frame.minY == 7 && phone.frame.minX == 7 && root.bounds.maxX - phone.frame.maxX == 7, "outside rim")
        }
        checkJoinedTitle()
        let glassPixels = rgba(root)
        save(root, name: "Window")
        if let frameView = root.superview { save(frameView, name: "WindowFrame") }
        let fixed = phone.frame
        host.onPointer?(CGPoint(x: root.bounds.midX, y: root.bounds.midY))
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        check(all(root, PhoneSurround.self).first?.isHidden == true, "glass hides away from top")
        check(all(root, PhoneBar.self).first?.isHidden == true, "buttons hide away from top")
        check(win.standardWindowButton(.closeButton)?.isHidden == true, "traffic lights hide")
        check(phone.frame == fixed, "hover does not move phone")
        let barePixels = rgba(root)
        if barePixels.count == glassPixels.count, !glassPixels.isEmpty {
            var count = 0, changed = 0, rim = 0
            for i in stride(from: 0, to: barePixels.count, by: 4) {
                if barePixels[i + 3] == 255 {
                    count += 1
                    if barePixels[i] != glassPixels[i] || barePixels[i + 1] != glassPixels[i + 1]
                        || barePixels[i + 2] != glassPixels[i + 2] || glassPixels[i + 3] != 255 { changed += 1 }
                } else if glassPixels[i + 3] > barePixels[i + 3] { rim += 1 }
            }
            check(count > 100000 && changed == 0, "no opaque pixels moved during hover")
            if NSScreen.main == nil { check(rim > 10000, "rim visible outside phone") }
            print("Checked \(count) opaque phone pixels on hover, \(changed) changed")
        } else { check(false, "cannot compare phone renders") }
        if let frameView = root.superview { save(frameView, name: "Normal") }
        host.onPointer?(CGPoint(x: root.bounds.midX, y: phone.frame.maxY - 10))
        check(all(root, PhoneSurround.self).first?.isHidden == false, "show only at phone top")
        host.onPointer?(nil)
        host.onPointer?(CGPoint(x: root.bounds.midX, y: root.bounds.maxY - 13))
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        check(all(root, PhoneSurround.self).first?.isHidden == false, "rapid re-entry cancels stale hide")
        let buttons = all(chooser, NSButton.self).filter { !$0.isHidden && !$0.title.isEmpty }
        check(buttons.count == 2, "two transport choices")
        if AirPlaySession.available {
            check(buttons.contains { $0.title.contains("AirPlay") }, "visible AirPlay action on connection page")
        }
        for button in buttons {
            let hit = phone.convert(button.bounds, from: button)
            check(phone.bounds.contains(hit) && hit.height >= 36, "choice is reachable \(hit)")
        }
        save(phone, name: "Launch")
        for (width, height) in [(244, 528), (528, 244), (700, 324), (360, 779)] {
            win.contentMinSize = .zero
            win.setContentSize(PhoneGeometry.outerSize(for: CGSize(width: CGFloat(width), height: CGFloat(height))))
            root.layoutSubtreeIfNeeded()
            checkJoinedTitle()
            for button in buttons { check(phone.bounds.contains(phone.convert(button.bounds, from: button)), "visible \(width)×\(height)") }
            save(phone, name: "Choose-\(width)")
        }
        func key(_ code: UInt16) {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: win.windowNumber, context: nil, characters: "",
                                            charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) {
                chooser.keyDown(with: event)
            }
        }
        key(125)
        key(36)
        key(36)
        check(choices.count == 1 && choices.first == .wifi, "arrow, return, exactly once")
        let limit = Date().addingTimeInterval(1.0)
        while ConnectionChooser.isShowing(on: win) && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        check(!ConnectionChooser.isShowing(on: win), "chooser removed")
        print("Checked startup, USB/Wi-Fi, compact layout and keyboard input")
    }

    static func testWiFiFrames() {
        let decoder = WirelessImageDecoder()
        let renderer = RGBDisplay()
        check(NativeDevice.versionLimited("Remote control requires iOS 27.0 or later on this device."), "iOS video version rejection")
        check(!NativeDevice.versionLimited("The phone is locked."), "locked is not a version error")
        check((try? CompatibleVideo.picture(.dict([("image", .data(Data()))]))) == nil, "no empty frames")
        check((try? CompatibleVideo.picture(.dict([]))) == nil, "no missing frames")
        check((try? decoder.frame(Data([0,1,2]), at: 0)) == nil, "reject non-PNG")
        for (w,h) in [(120,256), (256,120), (117,253), (120,256)] {
            let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h/2))
            let bytes = NSMutableData()
            let dest = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, context.makeImage()!, nil)
            check(CGImageDestinationFinalize(dest), "generate synthetic display image")
            do {
                let data = try CompatibleVideo.picture(.dict([("image",.data(bytes as Data))]))
                let (sample, pixel) = try decoder.frame(data, at: 2.25)
                check(CVPixelBufferGetWidth(pixel) == w + w%2 && CVPixelBufferGetHeight(pixel) == h + h%2, "wireless even dimensions")
                check(VideoColor.isUsable(pixel), "wireless colour plane")
                check(CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, "full-range output")
                check(CMSampleBufferGetPresentationTimeStamp(sample).seconds == 2.25, "wireless arrival timestamp")
                guard let image = StillRenderer.softwareImage(pixel), let raw = image.dataProvider?.data,
                      let pixels = CFDataGetBytePtr(raw) else { check(false, "wireless image unavailable"); continue }
                let top = 4 * (w/2) + (h/4) * image.bytesPerRow
                let bottom = top + (h/2) * image.bytesPerRow
                check(pixels[top+1] > 247 && pixels[top+2] < 6 && pixels[top+3] < 6, "red at top \(pixels[top+1]) \(pixels[top+2]) \(pixels[top+3])")
                check(pixels[bottom+3] > 247 && pixels[bottom+1] < 6, "blue at bottom")
                check(renderer.render(sample) != nil, "Wi-Fi display on Intel")
            } catch { check(false, "decode Wi-Fi test image \(error)") }
        }
        print("Checked synthetic Wi-Fi images, orientation, colour, resizing, timing and invalid input")
    }

    static func testKeyboard(_ controller: MirrorWindowController, _ win: NSWindow, _ phone: MirrorView) {
        let remote = controller.remote
        let backend = RecordingBackend()
        phone.isLive = true
        remote.connectForTesting(backend)
        func key(_ code: UInt16, _ chars: String, _ modifiers: NSEvent.ModifierFlags = []) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code)!
            phone.keyDown(with: e)
        }
        key(0, "A", .shift)
        check(backend.ops == ["typekey"] && backend.messages.first?["usage"] as? Int == 4 &&
              backend.messages.first?["shift"] as? Bool == true, "physical Shift-A")
        backend.reset()
        for code: UInt16 in [51,117,36,48,53,123,124,125,126] { key(code,"") }
        check(backend.messages.compactMap { $0["name"] as? String } ==
              ["backspace","forwardDelete","enter","tab","escape","left","right","down","up"], "editing and navigation")
        check(VirtualKeyboard.namedKeys["forwardDelete"] == 0x4c, "forward delete HID usage")
        let input = "Tiếng Việt 🇻🇳\nCà phê"
        backend.reset()
        phone.insertText(input, replacementRange: NSRange(location: NSNotFound, length: 0))
        check(backend.ops == ["type"] && backend.messages.first?["text"] as? String == input, "Character Viewer Unicode")
        backend.reset()
        remote.paste(input)
        check(backend.ops == ["paste"] && backend.messages.first?["text"] as? String == input, "one direct Unicode paste")
        backend.reset()
        let delegate = AppDelegate()
        let menu = delegate.buildMenu(for: controller)
        let compose = menu.item(withTitle: L("Edit", "Sửa"))!.submenu!.items.first {
            $0.action == #selector(MirrorWindowController.composeText)
        }!
        check(!controller.validate(compose) && compose.isHidden, "iOS 27 direct keyboard hides manual editor")
        backend.supportsDirectTyping = false
        var hints = 0
        let saved = remote.onKeyboardUnavailable
        remote.onKeyboardUnavailable = { hints += 1 }
        let originalFocus = win.firstResponder
        let windows = NSApp.windows.count
        for major: Int? in [27, 28, nil, 26, 18, 17] {
            backend.deviceOSMajor = major
            let manual = (major ?? 27) < 27
            check(controller.validate(compose) == manual && compose.isHidden != manual,
                  "manual editor gated by known OS version")
            if !manual { controller.composeText() }
            for code: UInt16 in [51, 53, 123, 36] { key(code, "") }
            key(0, "a")
            phone.insertText(input, replacementRange: NSRange(location: NSNotFound, length: 0))
            check(NSApp.windows.count == windows && win.firstResponder === originalFocus && backend.ops.isEmpty,
                  "no automatic editor, stolen focus or clipboard writes on key or Unicode input")
        }
        check(hints == 1, "one keyboard hint per connection")
        remote.onKeyboardUnavailable = saved
        remote.paste(input)
        check(backend.ops == ["copy"] && backend.messages.first?["text"] as? String == input, "explicit clipboard fallback")
        backend.reset()
        var copies = 0
        remote.onTextCopied = { copies += 1 }
        let session = remote.textSession
        let draft = PhoneTyping { value in
            if let value { remote.sendDraft(value, session: session) }
        }
        check(draft.editor.string.isEmpty, "manual editor starts with a blank draft")
        draft.editor.insertText(input, replacementRange: NSRange(location: 0, length: 0))
        check(draft.editor.string == input && draft.editor.selectedRange().location == input.utf16.count, "Mac editor input and selection")
        if let root = draft.window?.contentView { save(root.superview ?? root, name: "Keyboard") }
        draft.sendText()
        draft.sendText()
        check(backend.ops == ["copy"] && backend.messages.first?["text"] as? String == input &&
              draft.editor.string.isEmpty, "one copy and clear draft")
        check(copies == 0, "no premature copy acknowledgement")
        backend.onReply?("copy", 2.0, ["ok": true])
        check(copies == 1, "acknowledge confirmed copy")
        var cancelled = false
        let cancel = PhoneTyping { value in cancelled = value == nil }
        cancel.editor.string = "hi"
        cancel.cancelText()
        check(cancelled && cancel.editor.string.isEmpty, "cancel draft")
        let second = RecordingBackend()
        second.supportsDirectTyping = false
        second.deviceOSMajor = 26
        remote.connectForTesting(second)
        check(!remote.sendDraft(input, session: session) && second.ops.isEmpty, "no stale drafts after reconnect")
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for x in [20,1024] {
            let phoneRect = CGRect(x: x, y: 60, width: 372, height: 805)
            let frame = PhoneTyping.frame(for: CGSize(width: 368, height: 235), near: phoneRect, on: visible)
            check(visible.contains(frame) && !frame.intersects(phoneRect), "separate keyboard panel")
        }
        phone.isLive = false
        print("Checked physical keys, Vietnamese composition, copy, cancel and session isolation")
    }

    static func testTrackpad(_ phone: MirrorView, _ mock: RecordingBackend) {
        func number(_ item: [String: Any]?, _ key: String) -> CGFloat {
            item?[key] as? CGFloat ?? -10
        }
        let event = TestGesture()
        event.point = phone.convert(CGPoint(x: phone.videoRect.midX, y: phone.videoRect.midY), to: nil)
        phone.magnify(with: event)
        event.gesturePhase = .changed
        event.zoom = 0.5
        phone.magnify(with: event)
        event.gesturePhase = .ended
        event.zoom = 0
        phone.magnify(with: event)
        check(mock.ops == ["down", "move", "move", "up"], "pinch sequence")
        check(mock.messages.allSatisfy { $0["x2"] != nil && $0["y2"] != nil }, "two contacts throughout")
        check(number(mock.messages.last, "x2") > number(mock.messages.first, "x2") &&
              number(mock.messages.last, "x") < number(mock.messages.first, "x"), "pinch spreads about centre")
        mock.reset()
        event.gesturePhase = .began
        event.degrees = 90
        phone.rotate(with: event)
        phone.magnify(with: event)
        phone.cancelInteractions()
        check(mock.ops == ["down", "move", "up"], "rotation owns both contacts until cancelled")
        check(abs(number(mock.messages.last, "x2") - 0.5) < 0.002 &&
              number(mock.messages.last, "y2") < 0.5 && number(mock.messages.last, "y") > 0.5, "rotation sense")
        mock.reset()
        event.mods = [.shift]
        event.delta.y = 42
        phone.scrollWheel(with: event)
        event.time += 0.05
        event.gesturePhase = .ended
        event.delta.y = 0
        phone.scrollWheel(with: event)
        check(mock.ops.first == "down" && mock.ops.last == "up", "trackpad swipe lifts")
        check(number(mock.messages.last, "x") > 0.5 && abs(number(mock.messages.last, "y") - 0.5) < 0.002,
              "shift scroll changes only X")
        mock.reset()
        event.momentum = .began
        event.delta.y = 25
        phone.scrollWheel(with: event)
        check(mock.messages.isEmpty, "no second swipe for Mac inertia")
        event.momentum = []
        event.mods = []
        event.precise = false
        event.gesturePhase = []
        event.delta.y = 1
        phone.scrollWheel(with: event)
        check(mock.ops == ["down", "move"], "first wheel event moves immediately")
        event.time += 0.012
        phone.scrollWheel(with: event)
        check(mock.ops == ["down", "move", "move"], "wheel burst streams one finger")
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        check(mock.ops == ["down", "move", "move", "up"], "only the lift waits for wheel inactivity")
        mock.reset()
        phone.scrollWheel(with: event)
        phone.cancelInteractions()
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        check(mock.ops == ["down", "move", "up"], "cancelled wheel cannot lift a later gesture")
        mock.reset()
        let moves = PendingTouchMoves()
        let firstMove = moves.move(["x": 10])
        check(moves.move(["x": 20]) == nil, "coalesce consecutive moves")
        moves.boundary()
        let secondMove = moves.move(["x": 50])
        check(firstMove?()["x"] as? Int == 20 && moves.move(["x": 60]) == nil &&
              secondMove?()["x"] as? Int == 60, "adjacent gestures keep independent final positions")
        print("Checked two-finger pinch, trackpad rotation, shift-scroll and inertia")
    }

    static func testTouch(_ controller: MirrorWindowController, _ win: NSWindow, _ phone: MirrorView) {
        let mock = RecordingBackend()
        let remote = controller.remote
        phone.isLive = true
        remote.connectForTesting(mock)
        phone.videoSize = CGSize(width: 1170, height: 2532)
        phone.layoutSubtreeIfNeeded()
        let t = CACurrentMediaTime()
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ delay: Double) -> NSEvent {
            let point = phone.convert(NSPoint(x: x, y: y), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: t + delay,
                                      windowNumber: win.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let cx = phone.videoRect.midX, cy = phone.videoRect.midY
        let bar = HomeIndicator.rect(in: phone.videoRect, spec: phone.spec)
        let bottom = bar.midY
        check(phone.videoRect.maxY - bar.minY < 10, "Home starts in the last ten points")
        phone.mouseDown(with: mouse(.leftMouseDown, cx, bar.minY - 1, 0))
        phone.mouseUp(with: mouse(.leftMouseUp, cx, bar.minY - 1, 0.1))
        check(mock.ops == ["down", "up"], "one point above indicator belongs to app")
        mock.reset()
        check(bar.contains(CGPoint(x: cx, y: bottom)), "indicator location")
        phone.mouseDown(with: mouse(.leftMouseDown, cx, bottom, 0))
        check(mock.messages.isEmpty, "defer until Home tap or drag is known")
        phone.mouseUp(with: mouse(.leftMouseUp, cx, bottom, 0.1))
        check(mock.ops == ["button"] && mock.messages[0]["name"] as? String == "home", "Home without duplicate tap")
        mock.reset()
        phone.mouseDown(with: mouse(.leftMouseDown, cx, bottom, 0))
        phone.mouseDragged(with: mouse(.leftMouseDragged, cx, cy, 0.12))
        phone.mouseUp(with: mouse(.leftMouseUp, cx, cy, 0.21))
        check(mock.ops == ["down", "move", "up"], "bottom drag remains a swipe")
        check(mock.messages.allSatisfy { $0["edge"] as? Int == 3 } && mock.messages.first?["y"] as? CGFloat == 1,
              "drag from Home uses the actual bottom edge")
        mock.reset()
        let beforeTap = phone.layer?.sublayers?.map(ObjectIdentifier.init)
        let beforeAnimations = phone.layer?.sublayers?.map { $0.animationKeys() ?? [] }
        phone.mouseDown(with: mouse(.leftMouseDown, cx, cy, 0))
        check(phone.layer?.sublayers?.map(ObjectIdentifier.init) == beforeTap, "no click overlay added")
        check(phone.layer?.sublayers?.map { $0.animationKeys() ?? [] } == beforeAnimations, "no mouse press animation")
        phone.mouseUp(with: mouse(.leftMouseUp, cx, cy, 0.1))
        check(phone.layer?.sublayers?.map { $0.animationKeys() ?? [] } == beforeAnimations, "no release animation")
        check(mock.ops == ["down", "up"], "single tap")
        check(mock.messages.allSatisfy { $0["edge"] == nil }, "no edge flag on next tap")
        if let x = mock.messages.first?["x"] as? CGFloat, let y = mock.messages.first?["y"] as? CGFloat {
            check(abs(x - 0.5) + abs(y - 0.5) < 0.003, "centre normalized")
        } else { check(false, "missing tap coordinates") }
        mock.reset()
        phone.mouseDown(with: mouse(.leftMouseDown, cx, cy, 0))
        phone.mouseDragged(with: mouse(.leftMouseDragged, -20, cy, 0.15))
        phone.cancelInteractions()
        phone.mouseUp(with: mouse(.leftMouseUp, cx, cy, 0.3))
        check(mock.ops == ["down", "move", "up"], "focus loss releases held finger exactly once")
        check((mock.messages.last?["x"] as? CGFloat ?? -1) >= 0, "drag clamps to phone")
        mock.reset()
        phone.rightMouseDown(with: mouse(.rightMouseDown, cx, cy, 0))
        check(mock.ops == ["path"] && mock.requests == ["long press"], "secondary click long press")
        mock.reset()
        testTrackpad(phone, mock)
        phone.isTurning = true
        phone.mouseDown(with: mouse(.leftMouseDown, cx, cy, 0))
        phone.mouseUp(with: mouse(.leftMouseUp, cx, cy, 0.1))
        phone.isTurning = false
        check(mock.messages.isEmpty, "no accidental taps during turn")
        if let root = win.contentView as? PhoneWindowRoot,
           let button = all(root, BarButton.self).first(where: { $0.action == #selector(MirrorWindowController.openAppSwitcher) }) {
            root.onPointer?(NSPoint(x: root.bounds.midX, y: root.bounds.maxY - 12))
            root.layoutSubtreeIfNeeded()
            check(!button.isHidden && button.isEnabled, "switcher ready")
            let center = root.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
            check(root.hitTest(center) === button, "switcher receives the mouse event")
            let idle = rgba(button)
            button.isHighlighted = true
            check(!idle.isEmpty && rgba(button) == idle, "no white background when pressed")
            button.isHighlighted = false
            button.performClick(nil)
        } else { check(false, "App Switcher button not mounted") }
        check(mock.ops == ["path"] && mock.messages.first?["edge"] as? Int == 3, "switcher sends one bottom edge swipe")
        if let steps = mock.messages.first?["points"] as? [[Double]], let last = steps.last {
            check(steps.count > 20 && steps[0][1] == 1 && abs(last[1] - 0.56) < 0.001, "swipe begins at bottom")
            let still = steps.suffix(7)
            check(still.allSatisfy { abs($0[1] - 0.56) < 0.001 } && last[2] - (still.first?[2] ?? last[2]) >= 0.4,
                  "switcher hold survives path processing")
        } else { check(false, "no app switcher gesture") }
        for (orientation, edge) in [("rot0", 3), ("rot90", 4), ("rot180", 1), ("rot270", 2)] {
            let raw = NativeControl.panelEdge(3, rotation: orientation)
            let event = IndigoHID.event(.down, x: 0.5, y: 1, edge: raw)
            check(event["payload"]?["edge"]?.uint == UInt64(edge), "correct physical lower edge in \(orientation)")
        }
        mock.reset()
        remote.openAppSwitcher(hasHomeButton: true)
        check(mock.ops == ["doubleHome"], "physical Home double press")
        mock.reset()
        var answers: [String] = []
        remote.screenGeometryChanged { answers.append($0 ?? "nil") }
        remote.screenGeometryChanged { answers.append($0 ?? "nil") }
        for kind in mock.requests.filter({ $0.hasPrefix("display/") }) { mock.onReply?(kind, 1, ["orientation": "rot90"]) }
        check(answers == ["rot90"] && remote.orientation == "rot90", "ignore stale turn reply")
        mock.reset()
        phone.cancelInteractions()
        phone.videoSize = CGSize(width: 2532, height: 1170)
        win.setContentSize(PhoneGeometry.outerSize(for: CGSize(width: 779, height: 360)))
        win.contentView?.layoutSubtreeIfNeeded()
        let landscapeBar = HomeIndicator.rect(in: phone.videoRect, spec: phone.spec)
        let point = CGPoint(x: landscapeBar.midX, y: landscapeBar.midY)
        check(!HomeIndicator.contains(CGPoint(x: point.x, y: landscapeBar.minY - 1),
                                      in: phone.videoRect, spec: phone.spec), "landscape content above Home")
        phone.mouseDown(with: mouse(.leftMouseDown, point.x, point.y, 0))
        phone.mouseUp(with: mouse(.leftMouseUp, point.x, point.y, 0.1))
        check(mock.ops == ["button"], "Home after rotation")
        phone.isLive = false
        print("Checked AppKit mouse, Home, drag, long press, focus loss and rapid rotation")
    }

    static func testAbout() {
        let suite = "local.mirrorgiacay.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let about = AboutWindow(preferences: defaults)
        guard let view = about.window?.contentView,
              let languages = all(view, NSSegmentedControl.self).first else {
            check(false, "About language selector")
            return
        }
        check(languages.selectedSegment == 0 && about.window?.title == "About MirrorGiaCay", "About defaults to English")
        check(about.guideURL == MirrorWindowController.repoPage, "English guide URL")
        let fields = all(view, NSTextField.self)
        check(fields.contains { $0.stringValue == "Copyright © 2026 xnpty" }, "primary attribution")
        check(fields.contains { $0.stringValue.hasPrefix("Mirror and control") }, "English description")
        save(view, name: "About-EN")
        languages.selectedSegment = 1
        languages.sendAction(languages.action, to: languages.target)
        check(about.window?.title == "Giới thiệu MirrorGiaCay", "Vietnamese About title")
        check(fields.contains { $0.stringValue.hasPrefix("Phản chiếu và điều khiển") }, "Vietnamese description")
        check(about.guideURL.path.hasSuffix("/blob/main/README.vi.md"), "Vietnamese guide URL")
        check(all(view, NSButton.self).contains { $0.title == "Hướng dẫn" }, "Vietnamese guide button")
        check(AboutWindow(preferences: defaults).window?.title == "Giới thiệu MirrorGiaCay", "About language persists")
        save(view, name: "About-VI")
        languages.selectedSegment = 0
        languages.sendAction(languages.action, to: languages.target)
        check(about.guideURL == MirrorWindowController.repoPage, "switch back to English")
        print("Checked English and Vietnamese About, attribution, links and language preference")
    }

    static func testUSBRecovery() {
        var health = USBVideoHealth()
        for _ in 0..<80 {
            if health.missed(damaged: true, now: 0) {
                check(false, "isolated corruption must not reset USB")
            }
            health.received()
        }
        let first = (1...8).filter { _ in health.missed(damaged: true, now: 1) }
        check(first == [8], "eight damaged frames trigger one USB video repair")
        let early = (1...80).filter { _ in health.missed(damaged: false, now: 2) }
        check(early.isEmpty, "no restart loop during a burst of dropped frames")
        health.received()
        let missing = (1...30).filter { _ in health.missed(damaged: false, now: 7) }
        check(missing == [30], "a stream that sends only drop callbacks is repaired")
        let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let rgb = kCVPixelFormatType_32BGRA
        let offered = [rgb, full, nv12]
        check(USBVideoHealth.format(offered) == nv12, "keep the original sharpening path on a healthy feed")
        check(USBVideoHealth.format(offered, replacing: nv12) == rgb, "recover damaged chroma via packed BGRA")
        check(USBVideoHealth.format(offered, replacing: rgb) == nv12, "recover a stalled BGRA output")
        check(USBVideoHealth.format([full], replacing: full) == full, "a single supported format can be reopened")
        check(USBVideoHealth.format([]) == nil, "unsupported USB settings are not requested")
        check(WirelessSession.setupFailure("the iPhone stopped responding while receiving data (TCP write timeout)")?.contains("USB") == true,
              "Wi-Fi setup stalls give a recovery instruction")
    }

    static func main() {
        _ = NSApplication.shared
        testUSBRecovery()
        if let icon = NSImage(contentsOfFile: "mirrorgiacay/Assets.xcassets/AppIcon.appiconset/icon_512x512.png") {
            NSApp.applicationIconImage = icon
        }
        testAbout()
        testControlStates()
        testPlaybackHandoff()
        testPhoneSwitching()
        testGeometry()
        testWiFiFrames()
        testLaunchIntro()
        let controller = MirrorWindowController()
        testMenu(controller)
        guard let window = controller.window, let phone = window.phoneHost as? MirrorView else {
            print("FAIL   No mirror window"); exit(1)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        testReceiverPanel(window)
        let root = window.contentView as! PhoneWindowRoot
        check(all(root, PhoneBar.self).first?.isHidden == true, "toolbar hidden at launch")
        check(all(root, PhoneSurround.self).first?.isHidden == true, "frame hidden at launch")
        root.onPointer?(CGPoint(x: root.bounds.midX, y: root.bounds.midY))
        check(all(root, PhoneBar.self).first?.isHidden == true, "centre hover does not reveal glass")
        root.onPointer?(CGPoint(x: root.bounds.midX, y: phone.frame.maxY - 6))
        let bar = all(window.contentView!, PhoneBar.self).first
        check(bar != nil, "toolbar mounted")
        if let bar {
            let barFrame = bar.convert(bar.bounds, to: nil)
            check(barFrame.minY >= phone.frame.maxY, "bar above phone")
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(kind) {
                    let frame = button.convert(button.bounds, to: nil)
                    check(barFrame.contains(frame) && !button.isHidden, "traffic light placement \(frame) in \(barFrame)")
                } else { check(false, "missing window control") }
            }
        }
        testChooser(controller, window, phone)
        testTurn(window)
        phone.showConnecting(to: "iPhone")
        save(phone, name: "Connecting")
        phone.showEmptyState(symbol: "cable.connector", title: L("Connect Your iPhone", "Kết nối iPhone"),
                             detail: L("Unlock your iPhone and connect it to this Mac with a USB cable.",
                                       "Mở khóa iPhone rồi kết nối với máy Mac này bằng cáp USB."),
                             button: (L("Use Wi-Fi", "Dùng Wi-Fi"), {}), busy: true)
        save(phone, name: "Waiting")
        testTouch(controller, window, phone)
        testKeyboard(controller, window, phone)
        print("\(assertions) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
