// Copyright © 2026 xnpty
import AVFoundation
import Foundation

/// Measured in decoded sample frames, independent of the video cadence and
/// the output device’s own latency. Confined to the audio scheduling queue.
struct AudioReserve {
    enum Action { case start, prime, append, full }
    let rate: Int64
    private(set) var queued: Int64 = 0
    private(set) var started = false
    private(set) var targetMS: Int64 = 54
    private(set) var interruptions = 0
    private(set) var overflow = 0

    init(sampleRate: UInt32) { rate = Int64(max(sampleRate, 1)) }
    var queuedMS: Int64 { queued * 1_000 / rate }

    mutating func enqueue(_ frames: Int64) -> Action {
        guard frames > 0, queuedMS < 350 else {
            overflow += 1
            return .full
        }
        let first = queued == 0
        queued += frames
        if !started && queuedMS >= targetMS {
            started = true
            return .start
        }
        return first && !started ? .prime : .append
    }

    /// Short alerts may end before the reserve fills.
    mutating func startShortClip() -> Bool {
        guard !started, queued > 0 else { return false }
        started = true
        return true
    }

    /// A drain at the end of a track is normal. Only expand the next
    /// reserve if audio returns quickly, as with a Wi-Fi interruption.
    mutating func rendered(_ frames: Int64) -> Bool {
        queued = max(0, queued - frames)
        guard started, queued == 0 else { return false }
        started = false
        return true
    }

    mutating func resumed(after seconds: TimeInterval) {
        if seconds >= 0 && seconds < 0.35 {
            interruptions += 1
            targetMS = min(126, targetMS + 24)
        } else {
            targetMS = 54
        }
    }
}

/// The receiver forwards the native RTP sample clock, which wraps at 32 bits.
/// Bridge only a short, whole-packet loss between matching stereo buffers.
/// Never interpolate across a seek, stream reset or format change.
struct AudioContinuity {
    private var previous: (UInt32, AVAudioPCMBuffer)?

    mutating func accept(_ next: AVAudioPCMBuffer, time: UInt32) -> AVAudioPCMBuffer? {
        defer { previous = (time, next) }
        guard let (lastTime, last) = previous,
              last.format == next.format, last.frameLength == next.frameLength,
              last.frameLength > 1, next.format.commonFormat == .pcmFormatFloat32,
              !next.format.isInterleaved else { return nil }
        let step = last.frameLength
        let distance = time &- lastTime
        guard distance > step, distance % step == 0, distance / step <= 4 else { return nil }
        let missing = distance - step
        guard Double(missing) <= next.format.sampleRate * 0.04,
              let repair = AVAudioPCMBuffer(pcmFormat: next.format, frameCapacity: missing),
              let a = last.floatChannelData, let b = next.floatChannelData,
              let out = repair.floatChannelData else { return nil }
        repair.frameLength = missing
        // Mirror the adjacent samples and crossfade at both ends so the
        // waveform meets the real audio without a step or an inserted click.
        let n = Int(step), count = Int(missing)
        func reflected(_ i: Int) -> Int {
            let p = i % (n * 2)
            return p < n ? p : 2*n - p - 1
        }
        for i in 0..<count {
            let x = Float(i) / Float(count - 1)
            let mix = x * x * (3 - 2*x)
            let left = n - 1 - reflected(i), right = reflected(count - i - 1)
            for c in 0..<Int(next.format.channelCount) {
                out[c][i] = a[c][left] * (1 - mix) + b[c][right] * mix
            }
        }
        return repair
    }
}
