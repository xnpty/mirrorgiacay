import AppKit

/// Pick a candidate only. WiFiFinder verifies the OS pairing and device
/// identifier against the actual sender before any input service is opened.
enum PhoneDiscovery: Equatable {
    case none, multiple, usb(USBMux.Device), network(USBMux.Device)

    static func matches(udid: String, selected: String, host: Data, peer: Data?) -> Bool {
        guard let peer, !udid.isEmpty, !selected.isEmpty else { return false }
        return RemoteControl.normalize(udid) == RemoteControl.normalize(selected)
            && WiFiAddress.normalizedHost(host) == peer
    }

    static func select(_ devices: [USBMux.Device], preferred: String?, peer: Data?) -> Self {
        let usable = devices.filter { !$0.udid.isEmpty }
        let usb = usable.filter { $0.connectionType == "USB" }
        let network = usable.filter { $0.connectionType == "Network" }
        let wanted = preferred.map(RemoteControl.normalize)
        func samePhone(_ device: USBMux.Device) -> Bool { RemoteControl.normalize(device.udid) == wanted }
        func distinct(_ devices: [USBMux.Device]) -> [USBMux.Device] {
            var seen = Set<String>()
            return devices.filter { seen.insert(RemoteControl.normalize($0.udid)).inserted }
        }
        if let peer {
            let matches = distinct(network.filter {
                $0.networkAddress.flatMap { WiFiAddress(sockaddr: $0) }?.host == peer
            })
            if matches.count > 1 { return .multiple }
            if let match = matches.first { return .network(match) }
        }
        if usb.count == 1 { return .usb(usb[0]) }
        if usb.count > 1 {
            if peer == nil, let chosen = usb.first(where: samePhone) { return .usb(chosen) }
            return .multiple
        }
        let candidates = distinct(network)
        if let chosen = candidates.first(where: samePhone) { return .network(chosen) }
        // A phone that was already on Wi-Fi must not silently replace the
        // one whose cable was just removed. A matching sender above or a new
        // USB selection is allowed to change the target.
        if candidates.count == 1 {
            guard wanted == nil else { return .none }
            if let peer, let raw = candidates[0].networkAddress, let address = WiFiAddress(sockaddr: raw),
               address.host.count == peer.count && address.host != peer { return .none }
            return .network(candidates[0])
        }
        return candidates.isEmpty ? .none : .multiple
    }
}

/// The system pairing UI is available separately from the AirPlay code.
@MainActor
enum SystemPairing {
    static var application: URL? {
        guard let developerTools = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")
        else { return nil }
        for path in ["Contents/Applications/DeviceHub.app", "Contents/Developer/Applications/DeviceHub.app"] {
            let url = developerTools.appendingPathComponent(path)
            if let bundle = Bundle(url: url), bundle.bundleIdentifier?.hasPrefix("com.apple.") == true,
               let file = bundle.executableURL, FileManager.default.isExecutableFile(atPath: file.path) { return url }
        }
        return nil
    }
}

/// AirPlay can deliver a picture before this Mac has a trusted input connection.
/// Keep the user's choice separate from the progress of that connection.
enum ControlSetup: Equatable {
    enum Cable: Equatable {
        case nothing, multiple, untrusted, developerMode, needsWiFiSwitch(udid: String, name: String), ready
    }

    case viewOnly, pair, multiple, trust, developerMode, enableWiFi, enablingWiFi
    case searching, notFound, connecting, preparing(String), problem(String), wirelessPairing

    var busy: Bool {
        switch self {
        case .preparing, .enablingWiFi, .connecting: return true
        default: return false
        }
    }

    static func pending(enabled: Bool, input: RemoteControl.State, hasPhone: Bool, cable: Cable,
                        wireless: WirelessSession.State, enablingWiFi: Bool,
                        canPairWirelessly: Bool = false, progress: String? = nil) -> Self? {
        guard enabled else { return .viewOnly }
        guard !input.isReady else { return nil }
        if enablingWiFi { return .enablingWiFi }
        switch cable {
        case .multiple: return .multiple
        case .untrusted: return .trust
        case .developerMode: return .developerMode
        case .needsWiFiSwitch: return .enableWiFi
        case .ready, .nothing: break
        }
        if let progress { return .preparing(progress) }
        guard hasPhone else { return canPairWirelessly ? .wirelessPairing : .pair }
        switch wireless {
        case .needsCable: return canPairWirelessly ? .wirelessPairing : .pair
        case .developerModeOff: return .developerMode
        case .failed(_, let reason): return .problem(reason)
        case .notFound: return .notFound
        case .off, .searching: return .searching
        case .connecting: return .connecting
        case .live:
            switch input {
            case .failed(let reason), .helperNotRunning(let reason): return .problem(reason)
            default: return .connecting
            }
        }
    }

    var title: String {
        switch self {
        case .viewOnly: return L("View Only", "Chỉ xem")
        case .pair: return L("Pair with this Mac", "Ghép đôi với máy Mac này")
        case .wirelessPairing: return L("Pair over Wi-Fi", "Ghép đôi qua Wi-Fi")
        case .preparing: return L("Preparing control", "Đang chuẩn bị điều khiển")
        case .multiple: return L("Choose one iPhone", "Chọn một iPhone")
        case .trust: return L("Trust this Mac", "Tin cậy máy Mac này")
        case .developerMode: return L("Turn on Developer Mode", "Bật Chế độ nhà phát triển")
        case .enableWiFi: return L("Allow Wi-Fi control", "Cho phép điều khiển qua Wi-Fi")
        case .enablingWiFi: return L("Turning on Wi-Fi…", "Đang bật Wi-Fi…")
        case .searching: return L("Connecting controls…", "Đang kết nối điều khiển…")
        case .notFound: return L("Set Up Wi-Fi Control", "Thiết lập điều khiển Wi-Fi")
        case .connecting: return L("Connecting controls…", "Đang kết nối điều khiển…")
        case .problem: return L("Control unavailable", "Chưa thể điều khiển")
        }
    }

    static var firstControlSetup: String {
        L("For each new iPhone, connect by USB once, unlock it and tap Trust. Click Turn On Wi-Fi if asked. Next time, use the same Wi-Fi without a cable.",
          "Lần đầu với mỗi iPhone, cắm USB, mở khóa và chọn Tin cậy. Bấm Bật Wi-Fi nếu được hỏi. Từ lần sau, dùng chung mạng Wi-Fi để điều khiển không dây.")
    }

    var detail: String {
        switch self {
        case .viewOnly:
            return L("Mouse and keyboard control is off. Click Enable Control or press ⌘K to turn it on.",
                     "Điều khiển bằng chuột và bàn phím đang tắt. Bấm Bật điều khiển hoặc nhấn ⌘K để bật.")
        case .pair: return Self.firstControlSetup
        case .notFound:
            return L("AirPlay is connected. For control, connect this iPhone by USB once, unlock it and tap Trust. Click Turn On Wi-Fi to use it wirelessly next time.",
                     "AirPlay đã kết nối. Lần đầu, cắm iPhone này qua USB, mở khóa và chọn Tin cậy. Bấm Bật Wi-Fi để lần sau điều khiển không dây.")
        case .wirelessPairing:
            return L("Connect by USB once and tap Trust for future Wi-Fi control. On iOS 27 or later, you can also choose Pair Wirelessly → + → Pair Nearby Device.",
                     "Lần đầu, cắm USB và chọn Tin cậy để lần sau điều khiển qua Wi-Fi. Từ iOS 27, bạn cũng có thể chọn Ghép đôi không dây → + → Ghép đôi thiết bị ở gần.")
        case .preparing(let status): return status
        case .multiple:
            return L("Connect only the iPhone you’re mirroring to this Mac by USB. Unlock it and tap Trust if asked.",
                     "Chỉ kết nối iPhone đang chiếu với máy Mac này qua USB. Mở khóa và chọn Tin cậy nếu được hỏi.")
        case .trust:
            return L("Keep the USB cable connected. Unlock your iPhone and confirm Trust on both devices when prompted. Control will reconnect automatically.",
                     "Giữ cáp USB kết nối. Mở khóa iPhone và chọn Tin cậy trên cả hai thiết bị khi được hỏi. Ứng dụng sẽ tự kết nối lại.")
        case .developerMode:
            return L("On iPhone, go to Settings → Privacy & Security → Developer Mode. Turn it on, restart and confirm. If it’s missing, connect by USB and unlock the iPhone.",
                     "Trên iPhone, mở Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển. Bật, khởi động lại và xác nhận. Nếu chưa thấy mục này, cắm USB và mở khóa iPhone.")
        case .enableWiFi:
            return L("Keep only this iPhone connected by USB. Click Turn On Wi-Fi, then unplug once control is ready. Next time, use Wi-Fi without a cable.",
                     "Chỉ cắm USB cho iPhone đang chiếu. Bấm Bật Wi-Fi và rút cáp khi đã điều khiển được. Từ lần sau, bạn có thể điều khiển không dây.")
        case .enablingWiFi:
            return L("Keep your iPhone unlocked and connected by USB.", "Giữ iPhone mở khóa và kết nối qua USB.")
        case .searching:
            return L("Join the same Wi-Fi as this Mac and unlock your iPhone. Looking for a trusted connection to the phone on screen.",
                     "Dùng cùng mạng Wi-Fi với Mac và mở khóa iPhone. Đang tìm kết nối đã ghép đôi với đúng iPhone đang chiếu.")
        case .connecting:
            return L("Keep the iPhone unlocked while this Mac connects the mouse and keyboard. Video and sound can continue.",
                     "Giữ iPhone mở khóa trong lúc máy Mac kết nối chuột và bàn phím. Bạn vẫn có thể xem và nghe.")
        case .problem(let reason): return reason
        }
    }

    var button: String {
        switch self {
        case .wirelessPairing: return L("Pair Wirelessly…", "Ghép đôi không dây…")
        case .preparing, .connecting: return L("Connecting…", "Đang kết nối…")
        case .viewOnly: return L("Enable Control", "Bật điều khiển")
        case .enableWiFi: return L("Turn On Wi-Fi", "Bật Wi-Fi")
        case .enablingWiFi: return L("Turning On…", "Đang bật…")
        default: return L("Try Again", "Thử lại")
        }
    }
}
