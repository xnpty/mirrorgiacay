// Copyright © 2026 xnpty
// Local peers exercise the production TCP and HTTP/2 writers. No device,
// network services, pairing, or developer image is needed.
import Foundation

enum Log {
    static func info(_ value: String) {}
    static func error(_ value: String) {}
}

private class Pipe: ByteStream {
    private let condition = NSCondition()
    private var buffer = Data()
    private var closed = false

    func feed(_ bytes: Data) {
        condition.lock()
        buffer.append(bytes)
        condition.broadcast()
        condition.unlock()
    }

    func read(max: Int) throws -> Data {
        condition.lock()
        defer { condition.unlock() }
        while buffer.isEmpty && !closed { condition.wait() }
        let bytes = Data(buffer.prefix(max))
        buffer.removeFirst(bytes.count)
        return bytes
    }

    func write(_ data: Data) throws { fatalError("no peer") }
    func close() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }
}

private final class Phone: Pipe {
    enum Mode { case reopen, acceptProbe, lostProbe, silent, normal, noMSS, disconnect }
    let mode: Mode
    private var expected: UInt32 = 0
    private let lock = NSLock()
    private var bytes = Data()
    private var reopened = false
    private var probes = 0
    private var largest = 0
    var snapshot: (received: Data, probes: Int, largest: Int) {
        lock.lock(); defer { lock.unlock() }
        return (bytes, probes, largest)
    }
    init(_ mode: Mode) { self.mode = mode }

    override func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        if data.starts(with: Data("CDTunnel".utf8)) {
            let body = try JSONSerialization.data(withJSONObject: [
                "clientParameters": ["address": "fd00::2", "mtu": 16000] as [String:Any],
                "serverAddress": "fd00::1", "serverRSDPort": 58783
            ])
            feed(Data("CDTunnel".utf8) + Data([0, UInt8(body.count)]) + body)
            return
        }
        guard let sent = TCPSegment(data.dropFirst(40)) else { fatalError("invalid TCP packet") }
        let syn = sent.flags & TCPSegment.syn != 0
        let fullWindow = mode == .normal || mode == .noMSS
        let closed = bytes.count >= 4096 && !reopened && !fullWindow
        if syn {
            expected = sent.seq &+ 1
        } else if !sent.payload.isEmpty {
            largest = max(largest, sent.payload.count)
            if closed {
                probes += 1
                if mode == .lostProbe && probes == 1 { return }
                if mode == .reopen || mode == .lostProbe { reopened = true }
                if mode == .acceptProbe && sent.seq == expected {
                    reopened = true
                    bytes.append(sent.payload)
                    expected &+= UInt32(sent.payload.count)
                }
                // Deliberately reject the probe payload. The next ACK
                // reopens the receive window at exactly the previous offset.
            } else if sent.seq == expected {
                bytes.append(sent.payload)
                expected &+= UInt32(sent.payload.count)
            }
        } else { return }
        let allow: UInt16 = fullWindow || reopened ? 65535 : UInt16(max(0, 4096 - bytes.count))
        let fin = mode == .disconnect && bytes.count == 4096
        feed(TCPSegment.packet(from: UserTunnel.ipv6("fd00::1")!, to: UserTunnel.ipv6("fd00::2")!,
                               sourcePort: sent.destinationPort, destinationPort: sent.sourcePort,
                               seq: syn ? 10 : 11, ack: expected, flags: (syn ? TCPSegment.syn : 0) |
                                   TCPSegment.ack | (fin ? TCPSegment.fin : 0),
                               window: allow, mss: syn && mode != .noMSS ? 1440 : nil))
    }
}

private final class XPCPeer: Pipe {
    private let refill: Bool
    private var started = Set<UInt8>()
    private(set) var received: [Data] = []
    private(set) var ends: [UInt8] = []
    private(set) var transfers: [UInt64] = []

    static func frame(_ type: UInt8, id: UInt8, payload: [UInt8]) -> Data {
        Data([0, 0, UInt8(payload.count), type, 0, 0, 0, 0, id] + payload)
    }
    init(refill: Bool = false) {
        self.refill = refill
        super.init()
        feed(Self.frame(4, id: 0, payload: []))
    }
    override func write(_ data: Data) throws {
        guard refill, data.count >= 9, data[3] == 0 else { return }
        let id = data[8]
        let payload = data.subdata(in: 9..<data.count)
        if id >= 5 {
            if started.insert(id).inserted {
                guard let (header, used) = try XPCWrapper.parse(payload), used == payload.count,
                      header.flags.contains(.fileTxStreamRequest) else { throw NativeError("no transfer header") }
                transfers.append(header.messageID)
                received.append(Data())
            } else if data[4] == 1 {
                ends.append(id)
            } else {
                received[received.count - 1].append(payload)
            }
        }
        if !payload.isEmpty {
            let amount: [UInt8] = [0, 0, UInt8(payload.count >> 8), UInt8(truncatingIfNeeded: payload.count)]
            feed(Self.frame(8, id: 0, payload: amount) + Self.frame(8, id: id, payload: amount))
        }
    }
    func addCredit(to id: UInt8) {
        feed(Self.frame(8, id: id, payload: [0, 0, 0, 1]))
    }
}

@main
enum TransferChecks {
    private static var failures = 0
    private static func check(_ value: Bool, _ message: String) {
        if !value { failures += 1 }
        print((value ? "PASS" : "FAIL") + "   " + message)
    }
    static func main() throws {
        let data = Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0) })
        for mode in [Phone.Mode.reopen, .acceptProbe, .lostProbe, .silent, .normal, .noMSS, .disconnect] {
            let phone = Phone(mode)
            let tunnel = try UserTunnel(transport: phone, resendAfter: 0.08)
            defer { tunnel.close() }
            let connection = try tunnel.connect(port: 58783, writeTimeout: 1.0)
            let stop = DispatchWorkItem { connection.fail("test safety cutoff") }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5, execute: stop)
            let start = ProcessInfo.processInfo.systemUptime
            var errorText = ""
            do { try connection.write(data) } catch { errorText = error.localizedDescription }
            stop.cancel()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let state = phone.snapshot
            if mode == .disconnect {
                check(errorText.contains("closed") && elapsed < 0.8, "a peer FIN immediately releases a blocked upload")
            } else if mode == .silent {
                check(errorText.contains("stopped responding") && elapsed < 2.0, "stalled writes cannot wait forever")
            } else {
                check(errorText.isEmpty && state.received == data, "exact bytes after \(mode) transfer")
                check(state.largest <= (mode == .noMSS ? 1220 : 1440), "maximum segment size for \(mode)")
            }
            if mode == .reopen { check(state.probes > 0, "probe after a lost receive-window update") }
            if mode == .lostProbe { check(state.probes >= 2, "retry a lost probe without duplicating data") }
        }

        let peer = XPCPeer()
        let xpc = try RemoteXPCConnection(stream: peer, flowTimeout: 0.20)
        defer { xpc.close() }
        // A different stream keeps sending WINDOW_UPDATE. It must not
        // extend the deadline of the blocked upload.
        let otherStream = DispatchSource.makeTimerSource(queue: .global())
        otherStream.setEventHandler { peer.addCredit(to: 3) }
        otherStream.schedule(deadline: .now(), repeating: 0.03)
        otherStream.resume()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) { otherStream.cancel() }
        let start = ProcessInfo.processInfo.systemUptime
        var stopped = false
        do { try xpc.sendFile(transferID: 1, data) } catch { stopped = true }
        otherStream.cancel()
        check(stopped && ProcessInfo.processInfo.systemUptime - start < 0.8,
              "unrelated HTTP/2 updates cannot keep a blocked file alive")
        try verifyFiles()
        try verifyGate()
        try verifyEarlyExit(data)
        try verifySocketTimeout()
        if failures > 0 { exit(1) }
    }

    private static func verifyFiles() throws {
        let files = [("image", Data(repeating: 0xa9, count: 19_717_632)), ("trustcache", Data(repeating: 2, count: 34_177)),
                     ("im4m", Data(repeating: 3, count: 9011)), ("info", Data(repeating: 4, count: 1338)),
                     ("volumehash", Data(repeating: 5, count: 48))]
        let peer = XPCPeer(refill: true)
        let connection = try RemoteXPCConnection(stream: peer, flowTimeout: 2)
        defer { connection.close() }
        var statuses = [String]()
        try Cryptexd.sendFiles(files, on: connection, cancelled: { false }, status: { statuses.append($0) })
        check(peer.received == files.map { $0.1 }, "iOS 27 transfer preserves all five files at full size")
        check(peer.transfers == [1, 2, 3, 4, 5] && peer.ends == [5, 7, 9, 11, 13], "each file has its own stream and end marker")
        check(statuses.count == 11 && statuses.first?.contains("(0%)") == true &&
              statuses.last?.contains("(100%)") == true, "setup progress covers the entire upload")
        let second = XPCPeer(refill: true)
        let pending = try RemoteXPCConnection(stream: second, flowTimeout: 2)
        defer { pending.close() }
        var stop = false, cancelled = false
        do {
            try Cryptexd.sendFiles(files, on: pending, cancelled: { stop }, status: { _ in stop = true })
        } catch is CancellationError { cancelled = true }
        check(cancelled && second.ends.isEmpty && second.received.count <= 1, "switching transport cancels the old upload")
        var upload = DeveloperImage.Upload(total: 1_000, timeout: 0)
        var expired = false
        do { try upload.report(12, cancelled: { false }, status: { _ in }) }
        catch { expired = error.localizedDescription.contains("stopped responding") }
        check(expired, "trickling bytes cannot extend the total upload deadline")
    }

    private static func verifyGate() throws {
        let gate = DeveloperPreparationGate()
        let first = try gate.acquire("phone", cancelled: { false }, status: { _ in })
        let other = try gate.acquire("other", cancelled: { false }, status: { _ in })
        check(!first && !other, "different phones can prepare independently")
        gate.release("other")
        var skipped = false
        do { _ = try gate.acquire("phone", cancelled: { true }, status: { _ in }) }
        catch is CancellationError { skipped = true }
        check(skipped, "a cancelled waiter does not take another phone session's slot")
        let queued = try gate.acquire("phone", cancelled: { false }, status: { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) { gate.release("phone") }
        })
        check(queued, "USB and Wi-Fi serialize preparation for one iPhone")
        gate.release("phone")
    }

    private static func verifyEarlyExit(_ data: Data) throws {
        let peer = XPCPeer()
        let xpc = try RemoteXPCConnection(stream: peer, flowTimeout: 1.5)
        defer { xpc.close() }
        let reason = XPCWrapper(flags: [.alwaysSet, .reply, .dataPresent], messageID: 1,
                                payload: .dict([("error", .int64(37))])).encoded()
        DispatchQueue.global().asyncAfter(deadline:.now() + 0.05) {
            peer.feed(XPCPeer.frame(0, id: 3, payload: Array(reason)))
        }
        var rejected = false
        let start = ProcessInfo.processInfo.systemUptime
        do {
            try Cryptexd.sendFiles([("image", data)], on: xpc, cancelled: { false }, status: { _ in })
        } catch { rejected = error.localizedDescription.contains("cryptexd install: error 37") }
        check(rejected && ProcessInfo.processInfo.systemUptime - start < 1,
              "an early rejection surfaces the phone error while HTTP/2 is blocked")

        let blocked = XPCPeer()
        let cancelling = try RemoteXPCConnection(stream: blocked, flowTimeout: 1.5)
        defer { cancelling.close() }
        let began = ProcessInfo.processInfo.systemUptime
        var stopped = false
        do {
            try cancelling.sendFile(transferID: 1, data, cancelled: { ProcessInfo.processInfo.systemUptime - began > 0.06 })
        } catch is CancellationError { stopped = true }
        check(stopped && ProcessInfo.processInfo.systemUptime - began < 1,
              "cancellation reaches an uploader even without a flow-control event")
        let closed = XPCPeer()
        let closing = try RemoteXPCConnection(stream: closed, flowTimeout: 1.5)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.06) { closing.close() }
        let then = ProcessInfo.processInfo.systemUptime
        var ended = false
        do { try closing.sendFile(transferID: 1, data) } catch { ended = error.localizedDescription.contains("closed") }
        check(ended && ProcessInfo.processInfo.systemUptime - then < 1, "closing a tunnel wakes waiting file writers")
        let ack = XPCPeer(refill: true)
        let ready = try RemoteXPCConnection(stream: ack, flowTimeout: 1.5)
        defer { ready.close() }
        let marker = XPCWrapper(flags: [.alwaysSet, .fileTxStreamResponse, .dataPresent], messageID: 1,
                                payload: .dict([("ack", .bool(true))])).encoded()
        ack.feed(XPCPeer.frame(0, id: 5, payload: Array(marker)))
        try ready.sendFile(transferID: 1, data)
        ack.feed(XPCPeer.frame(0, id: 3, payload: Array(reason)))
        let final = try ready.receive(timeout: 1)
        check(final["error"] != nil, "file acknowledgements do not masquerade as the install reply")
    }

    private static func verifySocketTimeout() throws {
        var fds: [Int32] = [-1, -1]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let stream = SocketStream(fd: fds[0])
        defer { stream.close(); Darwin.close(fds[1]) }
        var limit = timeval()
        var length = socklen_t(MemoryLayout<timeval>.size)
        precondition(getsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &limit, &length) == 0)
        check(limit.tv_sec == 15, "underlying socket has a bounded write timeout")
        limit = timeval(tv_sec: 0, tv_usec: 100_000)
        precondition(setsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &limit, length) == 0)
        let start = ProcessInfo.processInfo.systemUptime
        var timedOut = false
        do { try stream.write(Data(repeating: 13, count: 8 * 1024 * 1024)) }
        catch { timedOut = error.localizedDescription.contains("stopped responding") }
        check(timedOut && ProcessInfo.processInfo.systemUptime - start < 2, "blocked kernel write returns a recoverable error")
    }
}
