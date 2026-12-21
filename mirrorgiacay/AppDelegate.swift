import AppKit
import CoreServices
import CoreMedia
import CoreVideo

#if !MIRRORGIACAY_UI_TESTS
@main
#endif
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MirrorWindowController!
    private var launchIntro: LaunchIntroController?
    private lazy var aboutWindow = AboutWindow()
    private var onboarding: OnboardingWindowController?

    static func main() {
        // Allows a signed Intel or Apple silicon build to be checked without
        // opening a window, asking for permissions or connecting to a phone.
        if CommandLine.arguments.dropFirst().first == "--diagnostics" {
            exit(checkVideoPipeline() ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        _ = delegate
    }

    private static func checkVideoPipeline() -> Bool {
        #if arch(x86_64)
        let architecture = "x86_64"
        #elseif arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "unknown"
        #endif
        print("MirrorGiaCay \(UpdateChecker.currentVersion) (\(architecture))")
        var source: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 128, 256, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  nil, &source) == kCVReturnSuccess, let source,
              CVPixelBufferLockBaseAddress(source, []) == kCVReturnSuccess else { return false }
        for i in 0..<CVPixelBufferGetPlaneCount(source) {
            let count = CVPixelBufferGetBytesPerRowOfPlane(source, i) * CVPixelBufferGetHeightOfPlane(source, i)
            if let pixels = CVPixelBufferGetBaseAddressOfPlane(source, i) { memset(pixels, 128, count) }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        var format: CMVideoFormatDescription?
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: source,
                                                           formatDescriptionOut: &format) == noErr, let format,
              CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: source, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return false }
        let display = CGSize(width: 64, height: 128)
        let output = VideoDetail().render(sample, for: display, detail: .sharp)
        guard let buffer = CMSampleBufferGetImageBuffer(output),
              let image = StillRenderer.softwareImage(buffer), image.width == 64, image.height == 128,
              let pixels = image.dataProvider?.data, let bytes = CFDataGetBytePtr(pixels),
              bytes[0] == 255, (127...133).contains(bytes[1]) else { return false }
        print("PASS  NV12 → Sharp → 64×128 → CPU snapshot")
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Refresh the installed bundle's service declarations after an in-place upgrade.
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.deletingLastPathComponent().lastPathComponent == "Applications" {
            let result = LSRegisterURL(bundleURL as CFURL, true)
            Log.info("AirPlay receiver app registration \(result)")
        }
        Log.info("MirrorGiaCay \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "?") build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "?") starting on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        AirDropRadio.shared.recoverAtLaunch()
        windowController = MirrorWindowController()
        windowController.onShowConnection = { [weak self] in
            self?.launchIntro?.close()
            self?.launchIntro = nil
        }
        NSApp.mainMenu = buildMenu(for: windowController)
        if UserDefaults.standard.bool(forKey: "reconnectOnLaunch"), let connection = Connection.last {
            windowController.showWindow(nil)
            windowController.use(connection)
        } else {
            let intro = LaunchIntroController()
            launchIntro = intro
            intro.onFinish = { [weak self] preferWiFi in
                guard let self else { return }
                self.launchIntro = nil
                self.windowController.showWindow(nil)
                if preferWiFi {
                    self.windowController.use(.wifi)
                } else {
                    self.windowController.askHowToConnect()
                }
            }
            intro.showWindow(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showAbout() { aboutWindow.showWindow(nil) }

    @objc func checkForUpdates() { UpdateChecker.checkNow() }

    /// Open a new feedback form.
    @objc func sendFeedback() {
        NSWorkspace.shared.open(URL(string: "https://github.com/xnpty/mirrorgiacay/issues/new?template=feedback.yml")!)
    }

    /// Source and documentation.
    @objc func showSource() { NSWorkspace.shared.open(MirrorWindowController.repoPage) }

    /// The bug report form, which asks for the Mac, macOS, iPhone and iOS versions.
    @objc func reportProblem() {
        NSWorkspace.shared.open(URL(string: "https://github.com/xnpty/mirrorgiacay/issues/new?template=bug_report.yml")!)
    }

    /// The longer setup guide remains available from Help.
    @objc func showWelcome() {
        if let onboarding { onboarding.window?.makeKeyAndOrderFront(nil); return }
        let main = windowController!
        let controller = OnboardingWindowController()
        controller.phoneStatus = { main.connectionSummary }
        controller.onConnectPage = { connection in main.use(connection) }
        controller.onFinish = { [weak self] engine, connection in
            main.use(connection)
            main.showWindow(nil)
            main.setEngine(engine)
            DispatchQueue.main.async { self?.onboarding = nil }
        }
        onboarding = controller
        controller.window?.centerOnBuiltInScreen()
        controller.showWindow(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        windowController?.prepareToQuit()
    }

    @objc func showLog() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/mirrorgiacay.log")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func buildMenu(for windowController: MirrorWindowController) -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command],
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        func hidden(_ i: NSMenuItem) -> NSMenuItem {
            i.isHidden = true
            i.allowsKeyEquivalentWhenHidden = true
            return i
        }
        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))

        submenu("MirrorGiaCay", [
            item(L("About MirrorGiaCay", "Giới thiệu MirrorGiaCay"), #selector(showAbout), target: self),
            item(L("Check for Updates…", "Kiểm tra cập nhật…"), #selector(checkForUpdates), target: self),
            .separator(),
            item(L("Hide MirrorGiaCay", "Ẩn MirrorGiaCay"), #selector(NSApplication.hide(_:)), "h"),
            item(L("Hide Others", "Ẩn ứng dụng khác"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(L("Show All", "Hiện tất cả"), #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item(L("Quit MirrorGiaCay", "Thoát MirrorGiaCay"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu(L("File", "Tệp"), [
            item(L("Save Screenshot to Desktop", "Lưu ảnh chụp vào Màn hình nền"), #selector(MirrorWindowController.saveScreenshot), "s"),
            .separator(),
            item(L("Close Window", "Đóng cửa sổ"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        let compose = item(L("Type on iPhone…", "Nhập trên iPhone…"),
                           #selector(MirrorWindowController.composeText), "t", target: windowController)
        compose.isHidden = !windowController.remote.offersTextEditor
        windowController.composeMenuItem = compose
        submenu(L("Edit", "Sửa"), [
            item(L("Undo", "Hoàn tác"), Selector(("undo:")), "z"),
            item(L("Redo", "Làm lại"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(L("Cut", "Cắt"), #selector(NSText.cut(_:)), "x"),
            item(L("Copy", "Sao chép"), #selector(NSText.copy(_:)), "c"),
            item(L("Paste", "Dán"), #selector(MirrorView.paste(_:)), "v"),
            item(L("Select All", "Chọn tất cả"), #selector(NSText.selectAll(_:)), "a"),
            compose,
            .separator(),
            item(L("Emoji & Symbols", "Biểu tượng & Ký hiệu"), #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.command, .control]),
        ])
        // the system's View menu and shortcuts.
        submenu(L("View", "Xem"), [
            item(L("Home Screen", "Màn hình chính"), #selector(MirrorWindowController.pressHome), "1"),
            item(L("App Switcher", "Bộ chuyển đổi ứng dụng"), #selector(MirrorWindowController.openAppSwitcher), "2"),
            item("Spotlight", #selector(MirrorWindowController.openSpotlight), "3"),
            item(L("Control Center", "Trung tâm điều khiển"), #selector(MirrorWindowController.openControlCenter), "4"),
            .separator(),
            item(L("Larger", "Lớn hơn"), #selector(MirrorWindowController.zoomIn), "+"),
            hidden(item("Zoom In", #selector(MirrorWindowController.zoomIn), "=")),
            item(L("Smaller", "Nhỏ hơn"), #selector(MirrorWindowController.zoomOut), "-"),
            item(L("Actual Size", "Kích cỡ thực"), #selector(MirrorWindowController.actualSize), "0"),
            item(L("iPhone Size", "Kích cỡ iPhone"), #selector(MirrorWindowController.iPhoneSize), "9"),
            item(L("Match Display Pixels", "Khớp điểm ảnh màn hình"), #selector(MirrorWindowController.matchPixels)),
            .separator(),
            detailMenu(for: windowController),
        ])
        submenu("AirPlay", [
            item(L("AirPlay Video and Sound…", "Hình và tiếng qua AirPlay…"), #selector(MirrorWindowController.openAirPlay), "5", target: windowController),
            item(L("Stop AirPlay", "Dừng AirPlay"), #selector(MirrorWindowController.stopAirPlay), "5", [.command, .option], target: windowController),
            .separator(),
            item(L("Mute iPhone Sound on Mac", "Tắt tiếng iPhone trên máy Mac"), #selector(MirrorWindowController.toggleSound), target: windowController),
        ])
        submenu(L("Device", "Thiết bị"), [
            // MirrorGiaCay's first shortcuts still work.
            hidden(item("Home", #selector(MirrorWindowController.pressHome), "h", [.command, .shift])),
            hidden(item("App Switcher", #selector(MirrorWindowController.openAppSwitcher), "h", [.command, .shift, .control])),
            item(L("Volume Up", "Tăng âm lượng"), #selector(MirrorWindowController.volumeUp), up),
            item(L("Volume Down", "Giảm âm lượng"), #selector(MirrorWindowController.volumeDown), down),
            item(L("Lock", "Khóa màn hình"), #selector(MirrorWindowController.lockPhone), "l"),
            .separator(),
            item(L("Control iPhone", "Điều khiển iPhone"), #selector(MirrorWindowController.toggleControl), "k"),
            engineMenu(for: windowController),
            item(L("AirPlay Video and Sound…", "Hình và tiếng qua AirPlay…"), #selector(MirrorWindowController.openAirPlay), target: windowController),
            item(L("Mute iPhone Sound on Mac", "Tắt tiếng iPhone trên máy Mac"), #selector(MirrorWindowController.toggleSound)),
            item(L("Reconnect", "Kết nối lại"), #selector(MirrorWindowController.reconnect), "r"),
            .separator(),
            item(L("Connect with USB", "Kết nối qua USB"), #selector(MirrorWindowController.connectWithCable)),
            item(L("Connect over Wi-Fi", "Kết nối qua Wi-Fi"), #selector(MirrorWindowController.connectOverWiFi)),
            item(L("Pair iPhone over Wi-Fi…", "Ghép đôi iPhone qua Wi-Fi…"),
                 #selector(MirrorWindowController.pairOverWiFi), target: windowController),
            item(L("Use While Locked…", "Dùng khi khóa…"), #selector(MirrorWindowController.useAppleMirroring)),
            item(L("Reconnect at Launch", "Kết nối lại khi mở"), #selector(MirrorWindowController.toggleLaunchConnection)),
            item(L("Pause AirDrop Radio on Wi-Fi", "Tạm dừng AirDrop khi dùng Wi-Fi"), #selector(MirrorWindowController.toggleAirDropPause)),
            .separator(),
            item(L("Show Latency…", "Xem độ trễ…"), #selector(MirrorWindowController.showLatency)),
        ])
        submenu(L("Window", "Cửa sổ"), [
            item(L("Keep on Top", "Luôn ở trên cùng"), #selector(MirrorWindowController.toggleKeepOnTop), "t", [.command, .option]),
            item(L("Show Real Time and Battery", "Hiện giờ và mức pin thực"), #selector(MirrorWindowController.toggleRealStatusBar)),
            item(L("Minimize", "Thu nhỏ"), #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        submenu(L("Help", "Trợ giúp"), [
            item(L("Setup Guide…", "Hướng dẫn thiết lập…"), #selector(showWelcome), target: self),
            .separator(),
            item(L("Send Feedback…", "Gửi phản hồi…"), #selector(sendFeedback), target: self),
            item(L("Report a Problem…", "Báo cáo sự cố…"), #selector(reportProblem), target: self),
            item(L("MirrorGiaCay Source…", "Mã nguồn MirrorGiaCay…"), #selector(showSource), target: self),
            .separator(),
            item(L("Show Log File", "Hiện tệp nhật ký"), #selector(showLog), target: self),
        ])
        return main
    }

    private func detailMenu(for windowController: MirrorWindowController) -> NSMenuItem {
        let title = L("Sharpness", "Độ nét")
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        for detail in PictureDetail.allCases {
            let item = NSMenuItem(title: detail.title, action: #selector(MirrorWindowController.selectDetail(_:)), keyEquivalent: "")
            item.tag = detail.rawValue
            item.target = windowController
            menu.addItem(item)
        }
        holder.submenu = menu
        return holder
    }

    private func engineMenu(for windowController: MirrorWindowController) -> NSMenuItem {
        let holder = NSMenuItem(title: L("Control Engine", "Phương thức điều khiển"), action: nil, keyEquivalent: "")
        let menu = NSMenu(title: L("Control Engine", "Phương thức điều khiển"))
        for (title, action) in [(L("Native (built in, faster)", "Native (tích hợp sẵn)"), #selector(MirrorWindowController.useNativeEngine)),
                                ("Python", #selector(MirrorWindowController.usePythonEngine))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = windowController
            menu.addItem(item)
        }
        holder.submenu = menu
        return holder
    }
}

extension MirrorWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { validate(menuItem) }
}
