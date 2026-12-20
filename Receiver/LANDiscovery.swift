import Darwin
import Foundation

/// DNS-SD records for a single local receiver (RFC 6762 and RFC 6763). The
/// original receiver supplies both TXT records, including its pairing mode.
struct ReceiverRecords {
    static let videoType = "_airplay._tcp.local"
    static let audioType = "_raop._tcp.local"
    let name: String
    let audioName: String
    let host: String
    let port: UInt16
    let video: Data
    let audio: Data

    init?(name: String, port: UInt16, video: Data, audio: Data) {
        guard !name.isEmpty, name.utf8.count <= 50, !name.contains("."), port != 0,
              !audio.isEmpty, video.count + audio.count <= 780,
              let id = NetService.dictionary(fromTXTRecord: video)["deviceid"],
              let rawID = String(data: id, encoding: .ascii) else { return nil }
        let idText = rawID.replacingOccurrences(of: ":", with: "").uppercased()
        guard idText.count == 12, idText.allSatisfy(\.isHexDigit) else { return nil }
        self.name = name
        audioName = "\(idText)@\(name)"
        host = "\(name).local"
        self.port = port
        self.video = video
        self.audio = audio
    }

    /// One self-contained announcement. No peer-supplied bytes are echoed.
    func announcement(ip: [UInt8], goodbye: Bool = false) -> [UInt8] {
        guard ip.count == 4 else { return [] }
        var bytes: [UInt8] = [0,0, 0x84,0, 0,0, 0,7, 0,0, 0,0]
        func word(_ value: Int) -> [UInt8] {
            [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
        }
        func domain(_ value: String) -> [UInt8] {
            var result = [UInt8]()
            for label in value.split(separator: ".") {
                result.append(UInt8(label.utf8.count))
                result.append(contentsOf: label.utf8)
            }
            return result + [0]
        }
        func record(_ owner: String, _ type: Int, _ data: [UInt8]) {
            bytes += domain(owner)
            bytes += word(type)
            bytes += word(type == 12 ? 1 : 0x8001)
            bytes += [0, 0, 0, goodbye ? 0 : 120]
            bytes += word(data.count)
            bytes += data
        }
        for (instance, kind, txt) in [(name, Self.videoType, video), (audioName, Self.audioType, audio)] {
            let full = "\(instance).\(kind)"
            record(kind, 12, domain(full))
            record(full, 33, [0,0,0,0] + word(Int(port)) + domain(host))
            record(full, 16, Array(txt))
        }
        record(host, 1, ip)
        return bytes
    }

    /// Parse only question names, with bounds on compression, length and work.
    /// Ignore responses and unrelated local services entirely.
    func requested(in packet: ArraySlice<UInt8>) -> Bool {
        guard packet.startIndex == 0, packet.count >= 12, packet[2] & 0xf8 == 0 else { return false }
        func word(_ index: Int) -> Int {
            Int(packet[index]) << 8 | Int(packet[index + 1])
        }
        let questions = word(4)
        guard 1...64 ~= questions else { return false }
        var offset = 12
        func domain() -> String? {
            var cursor = offset
            var next: Int?
            var labels: [String] = []
            var size = 0
            for _ in 0..<64 {
                guard cursor < packet.count else { return nil }
                let length = Int(packet[cursor])
                if length == 0 {
                    offset = next ?? cursor + 1
                    return labels.joined(separator: ".").lowercased()
                }
                if length & 0xc0 == 0xc0 {
                    guard cursor + 1 < packet.count else { return nil }
                    let pointer = word(cursor) & 0x3fff
                    guard pointer >= 12 && pointer < cursor else { return nil }
                    if next == nil { next = cursor + 2 }
                    cursor = pointer
                    continue
                }
                cursor += 1
                size += length + 1
                guard length <= 63, size <= 255, cursor + length <= packet.count else { return nil }
                labels.append(String(decoding: packet[cursor..<cursor+length], as: UTF8.self))
                cursor += length
            }
            return nil
        }
        for _ in 0..<questions {
            guard let target = domain(), offset + 4 <= packet.count else { return false }
            let type = word(offset)
            let queryClass = word(offset + 2) & 0x7fff
            offset += 4
            guard queryClass == 1 || queryClass == 255 else { continue }
            if (type == 12 || type == 255) &&
                (target == Self.videoType || target == Self.audioType) { return true }
            if (type == 1 || type == 255) && target == host.lowercased() { return true }
            if [16, 33, 255].contains(type) &&
                (target == "\(name.lowercased()).\(Self.videoType)" ||
                 target == "\(audioName.lowercased()).\(Self.audioType)") { return true }
        }
        return false
    }
}

/// Small on-link IPv4 publisher for locally signed builds. Uses macOS sockets
/// subject to Local Network privacy on active Ethernet/Wi-Fi interfaces only.
/// This never changes a system service, network preference, or firewall rule.
final class LANDiscovery {
    enum Failure: LocalizedError {
        case noInterface, invalidRecord, io(String, Int32)
        var errorDescription: String? {
            switch self {
            case .noInterface: return "Connect this Mac to the same Wi-Fi network as your iPhone."
            case .invalidRecord: return "Invalid AirPlay receiver service records."
            case .io(let op, let code):
                if code == EPERM || code == EACCES || code == EHOSTUNREACH {
                    return "Local Network access unavailable (-65570). \(op) (\(code))"
                }
                return "Wi-Fi discovery failed. \(op) (\(code))"
            }
        }
    }

    private let records: ReceiverRecords
    private var interfaces: [Link] = []
    private var timer: DispatchSourceTimer?
    private var reportedQuery = false
    var onQuery: (() -> Void)?

    init(records: ReceiverRecords) throws {
        self.records = records
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { throw Failure.noInterface }
        defer { freeifaddrs(first) }
        var failure: Error = Failure.noInterface
        var indices = Set<UInt32>()
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            let required = UInt32(IFF_UP | IFF_RUNNING | IFF_MULTICAST)
            guard item.ifa_flags & required == required,
                  item.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
                  let label = item.ifa_name, String(cString: label).hasPrefix("en") else { continue }
            let index = if_nametoindex(label)
            guard index > 0, indices.insert(index).inserted else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            do {
                let link = try Link(ip: ip, index: index, records: records)
                try link.send()
                interfaces.append(link)
            } catch { failure = error }
        }
        guard !interfaces.isEmpty else { throw failure }
        for link in interfaces {
            link.listen { [weak self] in
                guard let self, !self.reportedQuery else { return }
                self.reportedQuery = true
                self.onQuery?()
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        self.timer = timer
        timer.schedule(deadline: .now() + 1, repeating: .seconds(55), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.announce() }
        timer.resume()
    }

    func announce() {
        for link in interfaces { try? link.send() }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        for link in interfaces { link.stop() }
        interfaces.removeAll()
    }

    deinit { stop() }

    private final class Link {
        let fd: Int32
        let records: ReceiverRecords
        let announcement: [UInt8]
        let goodbye: [UInt8]
        private var source: DispatchSourceRead?
        private var lastReply: UInt64 = 0
        private var receiveBuffer = [UInt8](repeating: 0, count: 4096)
        private var closed = false
        private static let multicast = in_addr(s_addr: inet_addr("224.0.0.251"))

        init(ip: in_addr, index: UInt32, records: ReceiverRecords) throws {
            let bytes = withUnsafeBytes(of: ip.s_addr) { Array($0) }
            self.records = records
            announcement = records.announcement(ip: bytes)
            goodbye = records.announcement(ip: bytes, goodbye: true)
            guard !announcement.isEmpty, announcement.count <= 1450 else { throw Failure.invalidRecord }
            let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard socket >= 0 else { throw Failure.io("Socket", errno) }
            func setting<T: BitwiseCopyable>(_ level: Int32, _ key: Int32, _ value: T) throws {
                var value = value
                if setsockopt(socket, level, key, &value, socklen_t(MemoryLayout<T>.size)) != 0 {
                    throw Failure.io("Socket option \(level)/\(key)", errno)
                }
            }
            do {
                try setting(SOL_SOCKET, SO_REUSEADDR, Int32(1))
                try setting(SOL_SOCKET, SO_REUSEPORT, Int32(1))
                try setting(IPPROTO_IP, IP_BOUND_IF, index)
                var address = sockaddr_in()
                address.sin_family = sa_family_t(AF_INET)
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_port = UInt16(5353).bigEndian
                let result = withUnsafePointer(to: &address) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                guard result == 0 else { throw Failure.io("UDP 5353", errno) }
                try setting(IPPROTO_IP, IP_MULTICAST_IF, ip)
                try setting(IPPROTO_IP, IP_MULTICAST_TTL, UInt8(255))
                try setting(IPPROTO_IP, IP_ADD_MEMBERSHIP, ip_mreq(imr_multiaddr: Self.multicast, imr_interface: ip))
            } catch {
                Darwin.close(socket)
                throw error
            }
            self.fd = socket
        }

        func listen(onQuery: @escaping () -> Void) {
            let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source = reader
            reader.setEventHandler { [weak self] in
                guard let self, !self.closed else { return }
                for _ in 0..<16 {
                    let count = self.receiveBuffer.withUnsafeMutableBytes {
                        recv(self.fd, $0.baseAddress, $0.count, MSG_DONTWAIT)
                    }
                    guard count > 0 else { break }
                    if self.records.requested(in: self.receiveBuffer.prefix(count)) {
                        onQuery()
                        let now = DispatchTime.now().uptimeNanoseconds
                        guard now - self.lastReply >= 1_000_000_000 else { continue }
                        self.lastReply = now
                        try? self.send()
                    }
                }
            }
            reader.setCancelHandler { [fd] in Darwin.close(fd) }
            reader.resume()
        }

        func send(goodbye end: Bool = false) throws {
            guard !closed else { return }
            let data = end ? goodbye : announcement
            var target = sockaddr_in()
            target.sin_family = sa_family_t(AF_INET)
            target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            target.sin_addr = Self.multicast
            target.sin_port = UInt16(5353).bigEndian
            let count = withUnsafePointer(to: &target) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    data.withUnsafeBytes {
                        sendto(fd, $0.baseAddress, $0.count, MSG_DONTWAIT, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            guard count == data.count else { throw Failure.io("Local multicast", errno) }
        }

        func stop() {
            guard !closed else { return }
            if let source {
                try? send(goodbye: true)
                source.cancel()
                self.source = nil
            } else { Darwin.close(fd) }
            closed = true
        }

        deinit { stop() }
    }
}
