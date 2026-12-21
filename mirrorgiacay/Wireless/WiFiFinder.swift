import Darwin
import Foundation

/// An address of the iPhone on the local network (IPv4, or IPv6 with its interface), as Bonjour resolved it.
struct WiFiAddress: Equatable {
    /// A `sockaddr_in` or `sockaddr_in6`, port ignored.
    let sockaddr: Data

    var isIPv4: Bool { sockaddr.count >= 2 && sockaddr[sockaddr.startIndex + 1] == UInt8(AF_INET) }

    /// Compare host bytes only. Bonjour, usbmuxd and the receiver use different
    /// ports, padding and (for IPv4 mapped into IPv6) different families.
    var host: Data {
        let bytes = isIPv4 ? sockaddr.subdata(in: 4..<8) : sockaddr.subdata(in: 8..<24)
        return Self.normalizedHost(bytes) ?? Data()
    }

    static func normalizedHost(_ bytes: Data) -> Data? {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        if bytes.count == 16 && bytes.prefix(12) == Data(repeating: 0, count: 10) + Data([255, 255]) {
            return Data(bytes.suffix(4))
        }
        return Data(bytes)
    }

    /// Build a socket address for the current AirPlay sender. Link-local IPv6
    /// needs the interface supplied by Bonjour or usbmuxd, so wait for that.
    init?(peer: Data) {
        guard let host = Self.normalizedHost(peer) else { return nil }
        let v4 = host.count == 4
        if !v4 && host[0] == 0xfe && host[1] & 0xc0 == 0x80 { return nil }
        let size = v4 ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
        var address = Data(repeating: 0, count: size)
        address[0] = UInt8(size)
        address[1] = UInt8(v4 ? AF_INET : AF_INET6)
        address.replaceSubrange(v4 ? 4..<8 : 8..<24, with: host)
        self.init(sockaddr: address)
    }

    /// "192.168.1.20" or "fe80::1%en0": what is remembered between launches.
    var text: String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let ok = sockaddr.withUnsafeBytes { raw -> Bool in
            let sa = raw.baseAddress!.assumingMemoryBound(to: Darwin.sockaddr.self)
            return getnameinfo(sa, socklen_t(sockaddr.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
        }
        return ok ? String(cString: host) : "?"
    }

    init?(sockaddr data: Data) {
        guard data.count >= 2 else { return nil }
        let family = Int32(data[data.startIndex + 1])
        guard family == AF_INET || family == AF_INET6 else { return nil }
        let count = family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
        guard data.count >= count else { return nil }
        sockaddr = Data(data.prefix(count))
    }

    /// From remembered text.
    init?(text: String) {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(text, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }
        self.init(sockaddr: Data(bytes: first.pointee.ai_addr, count: Int(first.pointee.ai_addrlen)))
    }

    /// A TCP connection to `port`, given up after `timeout`. Once connected, the socket finds out within about 10 s
    /// that the phone went away (keep-alive), and a write that can't go out for 5 s fails instead of hanging.
    func connect(port: UInt16, timeout: TimeInterval) throws -> Int32 {
        var address = sockaddr
        address.withUnsafeMutableBytes { raw in
            // sin_port and sin6_port are both at offset 2.
            raw.storeBytes(of: port.bigEndian, toByteOffset: 2, as: UInt16.self)
        }
        let fd = socket(isIPv4 ? AF_INET : AF_INET6, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw NativeError("Wi-Fi: socket() failed") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let result = address.withUnsafeBytes { raw in
            Darwin.connect(fd, raw.baseAddress!.assumingMemoryBound(to: Darwin.sockaddr.self), socklen_t(address.count))
        }
        if result != 0 && errno != EINPROGRESS {
            let why = String(cString: strerror(errno)); Darwin.close(fd)
            throw NativeError("Wi-Fi: can't reach the iPhone (\(why))")
        }
        if result != 0 {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let n = poll(&p, 1, Int32(timeout * 1000))
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
            guard n > 0, error == 0 else {
                Darwin.close(fd)
                throw NativeError(n == 0 ? "Wi-Fi: the iPhone didn't answer" : "Wi-Fi: can't reach the iPhone (\(String(cString: strerror(error))))")
            }
        }
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))   // touches go out at once
        setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, socklen_t(MemoryLayout<Int32>.size))
        var idle: Int32 = 4, interval: Int32 = 2, count: Int32 = 3
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &interval, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &count, socklen_t(MemoryLayout<Int32>.size))
        var sendTimeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        // A shallow receive buffer (~1/8 s of video). A big one let TCP stack up to a second of encoded H.264
        // during a Wi-Fi throughput dip, which then played out behind the live edge (bufferbloat) and read as lag;
        // a small advertised window back-pressures the phone's encoder to stay near the live edge instead.
        var buffer: Int32 = 512 * 1024
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }
}

/// Finds a paired iPhone on the Wi-Fi network and opens lockdown to it.
///
/// The phone advertises `_apple-mobdev2._tcp` over Bonjour while "Show this iPhone when on Wi-Fi" is on. Its instance
/// name carries a Wi-Fi MAC address, but iOS uses a private address per network, so it can't be matched against the
/// pair record: every phone found is asked for its identity instead (over Wi-Fi lockdown answers that only in a
/// session, which a phone that isn't paired with this Mac refuses anyway).
/// The address that worked is remembered and tried first next time.
enum WiFiFinder {
    static let serviceType = "_apple-mobdev2._tcp."

    private static func addressKey(_ udid: String) -> String { "wifiAddress." + RemoteControl.normalize(udid) }

    /// Lockdown to the phone with this UDID over Wi-Fi.
    static func connect(udid: String, peer: Data? = nil, browseTime: TimeInterval = 3) throws -> Lockdown {
        let record: [String: Any]
        do { record = try USBMux.readPairRecord(udid: udid) } catch {
            throw NativeError("NOPAIR this Mac hasn't been paired with the iPhone (\(error.localizedDescription))")
        }
        var tried: [WiFiAddress] = []
        func attempt(_ address: WiFiAddress) -> Lockdown? {
            // A matching address is only a routing hint. Lockdown must still
            // authenticate this Mac's pairing and verify the phone's UDID.
            guard peer == nil || address.host == peer else { return nil }
            guard !tried.contains(address) else { return nil }
            tried.append(address)
            do {
                let lockdown = try Lockdown(link: .wifi(address), udid: udid, pairRecord: record, checkUDID: true)
                UserDefaults.standard.set(address.text, forKey: addressKey(udid))
                return lockdown
            } catch {
                Log.info("Wi-Fi: \(address.isIPv4 ? "IPv4" : "IPv6") address didn't work: \(error.localizedDescription)")
                return nil
            }
        }
        if let peer, let address = WiFiAddress(peer: peer), let lockdown = attempt(address) {
            return lockdown
        }
        if let saved = UserDefaults.standard.string(forKey: addressKey(udid)), let address = WiFiAddress(text: saved),
           let lockdown = attempt(address) {
            return lockdown
        }
        // macOS can already have a scoped address even when Bonjour's
        // response is delayed or another phone announces itself first.
        let target = RemoteControl.normalize(udid)
        for device in (try? USBMux.listDevices()) ?? [] where device.connectionType == "Network"
            && RemoteControl.normalize(device.udid) == target {
            if let data = device.networkAddress, let address = WiFiAddress(sockaddr: data),
               let lockdown = attempt(address) { return lockdown }
        }
        let found = Bonjour.browse(type: serviceType, for: browseTime)
        Log.info("Wi-Fi: \(found.count) iPhone or iPad address(es) on this network")
        for address in found.sorted(by: { $0.isIPv4 && !$1.isIPv4 }) {
            if let lockdown = attempt(address) { return lockdown }
        }
        throw NativeError(found.isEmpty ? "NOTFOUND the iPhone isn't on this Wi-Fi network" : "NOTFOUND none of the devices on this network is the iPhone")
    }
}

/// A short Bonjour search: every address of every instance of a service type found within the time given.
enum Bonjour {
    static func browse(type: String, for seconds: TimeInterval) -> [WiFiAddress] {
        let search = Search(type: type)
        let thread = Thread { search.run(until: Date().addingTimeInterval(seconds)) }
        thread.name = "mirrorgiacay Bonjour"
        thread.start()
        return search.wait(seconds + 1)
    }

    private final class Search: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
        let type: String
        private var browser: NetServiceBrowser?
        private var services: [NetService] = []
        private var addresses: [WiFiAddress] = []
        private var firstFound: Date?
        private let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()

        init(type: String) { self.type = type }

        /// On its own thread: the browser and the services it finds are scheduled on the run loop of the thread that
        /// makes them, which must then run.
        func run(until deadline: Date) {
            let browser = NetServiceBrowser()
            self.browser = browser
            browser.delegate = self
            browser.schedule(in: .current, forMode: .default)
            browser.searchForServices(ofType: type, inDomain: "local.")
            // Don't cut off a second phone that's still resolving.
            while Date() < deadline {
                RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.1)))
                lock.lock(); let first = firstFound; lock.unlock()
                if let first, Date().timeIntervalSince(first) > 0.7,
                   services.allSatisfy({ !($0.addresses ?? []).isEmpty }) { break }
            }
            browser.stop()
            for service in services { service.stop() }
            done.signal()
        }

        func wait(_ seconds: TimeInterval) -> [WiFiAddress] {
            _ = done.wait(timeout: .now() + seconds)
            lock.lock(); defer { lock.unlock() }
            return addresses
        }

        func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
            services.append(service)
            service.delegate = self
            service.schedule(in: .current, forMode: .default)
            service.resolve(withTimeout: 2)
        }

        func netServiceDidResolveAddress(_ sender: NetService) {
            lock.lock(); defer { lock.unlock() }
            for data in sender.addresses ?? [] {
                if let address = WiFiAddress(sockaddr: data), !addresses.contains(address) {
                    addresses.append(address)
                    if firstFound == nil { firstFound = Date() }
                }
            }
        }
    }
}
