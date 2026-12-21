// Copyright © 2026 xnpty
// Manual rendering uses no audio device. All inputs are synthetic stereo PCM.
import AVFoundation
import Foundation

@main
enum AudioContinuityTests {
    static let rate: UInt32 = 48_000
    static let step: UInt32 = 480
    static let format = AirPlayAudioFormat(compressionType: 1, sampleRate: rate, framesPerPacket: step)!

    static func testReserve() {
        for (hz, count): (UInt32, Int64) in [(44_100, 352), (44_100, 480), (44_100, 1_024), (48_000, 480)] {
            var reserve = AudioReserve(sampleRate: hz)
            var starts = 0
            for tick in 0..<4_000 {
                // A repeated ~32 ms pause, then all delayed packets together.
                let delay = max(1, Int(hz) * 32 / (1_000 * Int(count)))
                let phase = tick % 47
                let arrivals = phase >= 10 && phase < 10 + delay ? 0 : (phase == 10 + delay ? delay + 1 : 1)
                for _ in 0..<arrivals {
                    let action = reserve.enqueue(count)
                    if action == .start { starts += 1 }
                    precondition(action != .full)
                }
                if reserve.started {
                    precondition(reserve.queued >= count)
                    precondition(!reserve.rendered(count), "starved under bounded network jitter")
                }
            }
            precondition(starts == 1 && reserve.interruptions == 0 && reserve.overflow == 0)
            precondition(reserve.rendered(reserve.queued))
            reserve.resumed(after: 0.010)
            precondition(reserve.targetMS > 54 && reserve.interruptions == 1)
            for _ in 0..<20 { reserve.resumed(after: 0.2) }
            precondition(reserve.targetMS == 126)
            reserve.resumed(after: 2)
            precondition(reserve.targetMS == 54)
        }
        var short = AudioReserve(sampleRate: rate)
        precondition(short.enqueue(480) == .prime && short.startShortClip() && !short.startShortClip())
        print("PASS   Audio reserve, 16,000 packet intervals, 44.1/48 kHz, 32 ms jitter, short alerts and recovery")
    }

    static func pcm(_ v: Int16) -> Data {
        let n = UInt16(bitPattern: v), opposite = UInt16(bitPattern: -v)
        return Data(Array(repeating: [UInt8(n >> 8), UInt8(n & 255), UInt8(opposite >> 8), UInt8(opposite & 255)],
                          count: Int(step)).joined())
    }

    static func testRepair() throws {
        let decoder = try AudioPacketDecoder(format: format)
        let a = decoder.decode(pcm(8_192))!, b = decoder.decode(pcm(16_384))!
        var continuity = AudioContinuity()
        let base = UInt32.max - step + 1
        precondition(continuity.accept(a, time: base) == nil)
        precondition(continuity.accept(a, time: 0) == nil, "RTP wrap")
        guard let recovered = continuity.accept(b, time: 2 * step) else { preconditionFailure("one missing packet") }
        let data = recovered.floatChannelData!
        precondition(recovered.frameLength == step && data[0][0] == 0.25 && data[0][Int(step) - 1] == 0.5)
        for frame in 0..<Int(step) {
            precondition(data[0][frame] == -data[1][frame] && (0.25...0.5).contains(data[0][frame]))
            if frame > 0 { precondition(abs(data[0][frame] - data[0][frame-1]) < 0.001) }
        }
        precondition(continuity.accept(a, time: 6 * step)?.frameLength == step * 3)
        precondition(continuity.accept(b, time: 85 * step) == nil, "seek")
        precondition(continuity.accept(a, time: 85 * step + 27) == nil, "no interpolation on irregular timestamp")
        print("PASS   Stereo transitions, wraparound, short packet loss and seeks")
    }

    static func testCompressedAudio() throws {
        // Drive one real player across system audio, video and a return to
        // system audio. Its output device stays at 48 kHz throughout.
        let player = AudioPlaybackEngine()
        try player.renderOffline(rate: 48_000)
        let session: UInt64 = 19
        for (kind, hz): (UInt8, UInt32) in [(8, 44_100), (4, 48_000), (8, 48_000), (4, 44_100)] {
            let format = AirPlayAudioFormat(compressionType: kind, sampleRate: hz, framesPerPacket: 0)!
            let length = format.framesPerPacket
            let source = AVAudioFormat(standardFormatWithSampleRate: Double(hz), channels: 2)!
            var description = format.streamDescription
            guard let encoded = AVAudioFormat(streamDescription: &description),
                  let encoder = AVAudioConverter(from: source, to: encoded)
            else { print("SKIP   System encoder unavailable for codec \(kind)"); continue }
            encoder.bitRate = 128_000
            let decoder = try AudioPacketDecoder(format: format)
            let pcm = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4_096)!
            var cursor = 0
            var accepted = 0
            player.configure(sessionID: session, format: format)
            for index in 0..<120 {
                let packet = AVAudioCompressedBuffer(format: encoded, packetCapacity: 1,
                                                    maximumPacketSize: max(4_096, encoder.maximumOutputPacketSize))
                var error: NSError?
                let status = encoder.convert(to: packet, error: &error) { requested, input in
                    let n = min(pcm.frameCapacity, requested)
                    pcm.frameLength = n
                    for i in 0..<Int(n) {
                        let t = Double(cursor+i)/Double(hz)
                        pcm.floatChannelData![0][i] = Float(sin(t * 2 * Double.pi * 440) * 0.5)
                        pcm.floatChannelData![1][i] = Float(cos(t * 2 * Double.pi * 660) * 0.5)
                    }
                    cursor += Int(n)
                    input.pointee = .haveData
                    return pcm
                }
                if let error { throw error }
                precondition(status == .haveData && packet.packetCount == 1 && packet.byteLength > 0)
                let data = Data(bytes: packet.data, count: Int(packet.byteLength))
                if index < 12 {
                    player.enqueue(sessionID: session, packet: data, sampleTime: UInt32(index) * length)
                }
                guard let decoded = decoder.decode(data) else { continue }
                if index > 8 {
                    precondition(decoded.frameLength == length, "unexpected frame count \(decoded.frameLength), expected \(length)")
                    for ch in 0...1 {
                        let samples = UnsafeBufferPointer(start: decoded.floatChannelData![ch], count: Int(length))
                        precondition(samples.allSatisfy { $0.isFinite } && samples.contains { abs($0) > 0.05 })
                    }
                    accepted += 1
                }
            }
            precondition(accepted == 111)
            precondition(player.liveForTesting(session), "player did not resume for codec \(kind) at \(hz) Hz")
            _ = try player.renderForTesting(2048)
            let mix = try player.renderForTesting(2048)
            for ch in 0...1 {
                let samples = UnsafeBufferPointer(start: mix.floatChannelData![ch], count: Int(mix.frameLength))
                precondition(samples.allSatisfy { $0.isFinite } && samples.contains { abs($0) > 0.05 },
                             "silent output after changing codec or rate")
            }
            if hz == 48_000 && kind == 4 {
                player.endSession(sessionID: session)
                precondition(!player.liveForTesting(session), "audio pause releases the decoder")
            }
            print("PASS   \(kind == 8 ? "AAC-ELD" : "AAC-LC") at \(hz) Hz, \(length) samples, decoded and rendered stereo")
        }
        player.endSession(sessionID: session)
        player.drainForTesting()
    }

    static func testPlayer() throws {
        let engine = AudioPlaybackEngine()
        let session: UInt64 = 42
        try engine.renderOffline(rate: Double(rate))
        engine.configure(sessionID: session, format: format)
        engine.drainForTesting()
        let payload = pcm(8_192)
        func push(_ index: Int) {
            engine.enqueue(sessionID: session, packet: payload, sampleTime: UInt32(index) * step)
        }
        for i in 0..<5 { push(i) }
        precondition(!engine.liveForTesting(session), "do not start on an empty player")
        push(5)
        precondition(engine.liveForTesting(session), "play once the reserve fills")
        var checked = 0
        for tick in 0..<600 {
            // Mix continuous audio despite repeated short pauses, recovered
            // bursts, periodic single-packet loss and repeated format notices.
            let phase = tick % 40
            if phase == 0 { engine.configure(sessionID: session, format: format) }
            if !(14...16).contains(phase) {
                let count = phase == 17 ? 4 : 1
                for i in (tick + 7 - count)...(tick + 6) where i % 57 != 30 { push(i) }
            }
            engine.drainForTesting()
            let output = try engine.renderForTesting(step)
            precondition(output.frameLength == step)
            let samples = output.floatChannelData!
            for i in 0..<Int(step) {
                precondition(abs(samples[0][i] - 0.25) < 0.0001 && abs(samples[1][i] + 0.25) < 0.0001,
                             "audio interruption at \(tick), frame \(i)")
                checked += 1
            }
        }
        engine.flush(sessionID: session)
        precondition(!engine.liveForTesting(session), "seek clears buffered audio")
        push(0)
        engine.endSession(sessionID: session)
        precondition(!engine.liveForTesting(session), "no late playback on a stopped session")
        print("PASS   Manual audio output, \(checked) consecutive stereo frames, no silent gaps, flush and stop")
    }

    static func main() throws {
        testReserve()
        try testRepair()
        try testCompressedAudio()
        try testPlayer()
    }
}
