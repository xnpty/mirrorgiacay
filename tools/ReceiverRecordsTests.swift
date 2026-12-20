// Offline DNS-SD tests. No listener, interface or device required.
import Foundation

@main
private enum ReceiverRecordsTests {
    static func main() {
        func text(_ value: String) -> [UInt8] { [UInt8(value.utf8.count)] + Array(value.utf8) }
        func domain(_ value: String) -> [UInt8] { value.split(separator: ".").flatMap { text(String($0)) } + [0] }
        let v = Data(text("deviceid=A0:B1:C2:D3:E4:F5") + text("pw=true"))
        let a = Data(text("ch=2") + text("pw=true"))
        let name = "mirrorgiacay-ABCD"
        guard let rr = ReceiverRecords(name: name, port: 50700, video: v, audio: a) else { fatalError("missing records") }
        precondition(rr.audioName == "A0B1C2D3E4F5@\(name)")
        precondition(ReceiverRecords(name: name, port: 0, video: v, audio: a) == nil)
        precondition(ReceiverRecords(name: name, port: 1, video: a, audio: v) == nil)
        precondition(ReceiverRecords(name: "bad.name", port: 1, video: v, audio: a) == nil)
        let ip: [UInt8] = [192,0,2,1]
        for bye in [false, true] {
            let out = rr.announcement(ip: ip, goodbye: bye)
            precondition(out.count < 1450 && out[2] == 0x84 && out[7] == 7)
            precondition(!rr.requested(in: out[...]))
            var cursor = 12
            var types: [Int] = []
            func word() -> Int {
                defer { cursor += 2 }
                return Int(out[cursor]) << 8 | Int(out[cursor+1])
            }
            var services: [String] = []
            for n in 0..<7 {
                var labels: [String] = []
                while out[cursor] > 0 {
                    let bytes = Int(out[cursor])
                    cursor += 1
                    labels.append(String(decoding: out[cursor..<(cursor + bytes)], as: UTF8.self))
                    cursor += bytes
                }
                cursor += 1
                let owner = labels.joined(separator: ".")
                let type = word()
                types.append(type)
                precondition(word() == (type == 12 ? 1 : 0x8001))
                precondition(word() == 0 && word() == (bye ? 0 : 120))
                let count = word()
                let data = Array(out[cursor..<(cursor + count)])
                cursor += count
                switch type {
                case 12:
                    services.append(owner)
                    precondition(data == domain("\(n == 0 ? name : rr.audioName).\(owner)"))
                case 33: precondition(data == [0,0,0,0,198,12] + domain(rr.host))
                case 16: precondition(data == Array(n == 2 ? v : a))
                case 1: precondition(data == ip && owner == rr.host)
                default: fatalError("bad record type")
                }
            }
            precondition(types == [12,33,16,12,33,16,1])
            precondition(services == ["_airplay._tcp.local", "_raop._tcp.local"])
            precondition(cursor == out.count)
        }
        var header: [UInt8] = [0,0,0,0,0,1,0,0,0,0,0,0]
        for target in ["_aIrPlAy._tcp.local", "_raop._tcp.local", name + "._airplay._tcp.local",
                       rr.audioName + "._raop._tcp.local", rr.host] {
            let q = header + domain(target) + [0,255,128,1]
            precondition(rr.requested(in: q[...]))
            for cut in 0..<q.count { precondition(!rr.requested(in: q.prefix(cut))) }
        }
        let unrelated = header + domain("_ipp._tcp.local") + [0,12,0,1]
        precondition(!rr.requested(in: unrelated[...]))
        precondition(!rr.requested(in: (header + [0xc0,12,0,255,0,1])[...]))
        header[5] = 2
        let first = domain("_ipp._tcp.local") + [0,12,0,1]
        let second = text("_airplay") + [0xc0,17,0,12,0,1]
        precondition(rr.requested(in: (header + first + second)[...]))
        print("PASS   AirPlay + RAOP service names, port, TXT, address, goodbye, compressed queries and truncation")
    }
}
