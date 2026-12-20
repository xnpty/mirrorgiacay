#if arch(x86_64)
import CoreVideo
import Foundation
import ReceiverBridge

/// Decode each complete access unit on the receiver's video thread. The UI
/// always takes the latest decoded frame, including after a turn.
final class IntelVideo: VideoDataSink {
    var onFrame: ((VideoPipeline.Frame) -> Void)?
    var onError: ((String) -> Void)?
    private let lock = NSLock()
    private let decoderLock = NSLock()
    private var decoder = MGCDecoderCreate()
    private var pending: CVPixelBuffer?
    private var missed = 0
    private var delivered = false
    private var lastPicture: TimeInterval = ProcessInfo.processInfo.systemUptime

    func enqueue(_ accessUnit: Data) {
        decoderLock.lock()
        defer { decoderLock.unlock() }
        guard !accessUnit.isEmpty else { return }
        var status: Int32 = -1
        let pixel: CVPixelBuffer? = accessUnit.withUnsafeBytes { data in
            guard let decoder, let ptr = data.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return MGCDecode(decoder, ptr, data.count, &status)
        }
        guard let pixel else {
            missed += 1
            if missed >= 15, ProcessInfo.processInfo.systemUptime - lastPicture > 1.2 {
                lastPicture = ProcessInfo.processInfo.systemUptime
                missed = 0
                let reason = "Intel H.264 decoder stalled (\(status))"
                DispatchQueue.main.async { [weak self] in self?.onError?(reason) }
            }
            return
        }
        missed = 0
        lastPicture = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let scheduled = pending != nil
        pending = pixel
        lock.unlock()
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let pixel = self.pending
            self.pending = nil
            self.lock.unlock()
            if let pixel {
                let size = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
                self.onFrame?(.init(pixelBuffer: pixel, size: size, isFirstFrame: !self.delivered))
                self.delivered = true
            }
        }
    }

    func reset() {
        decoderLock.lock()
        lock.lock()
        pending = nil
        lock.unlock()
        if let decoder {
            MGCDecoderDestroy(decoder)
            self.decoder = nil
        }
        decoderLock.unlock()
    }

    deinit { reset() }
}
#endif
