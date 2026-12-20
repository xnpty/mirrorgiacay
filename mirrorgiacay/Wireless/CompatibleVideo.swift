import Accelerate
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import QuartzCore

/// Some iPhones accept normal development screenshots over a trusted connection,
/// but only offer continuous H.264 on a later OS. Keep a single request in flight.
/// Frames are decoded in memory, never written to the clipboard or filesystem.
final class CompatibleVideo {
    static let service = "com.apple.coredevice.screencaptureservice"
    private static let feature = "com.apple.coredevice.feature.capturescreenshot"
    private let connection: RemoteXPCConnection
    private let decoder = WirelessImageDecoder()
    private var requested: CFTimeInterval?
    private var frames = 0
    private var transferSeconds = 0.0
    private var decodeSeconds = 0.0
    private var bytes = 0
    private var lastReport = CACurrentMediaTime()

    init(device: NativeDevice) throws {
        // A full display image can be several MiB. With just 64 KiB
        // outstanding, sending one can take dozens of Wi-Fi round trips.
        connection = try device.open(Self.service, receiveWindowScale: 5)
    }

    func close() { connection.close() }

    static func picture(_ output: XPC) throws -> Data {
        guard case .data(let png)? = output["image"], !png.isEmpty else {
            throw NativeError("The iPhone did not return a display image.")
        }
        return png
    }

    /// Start the next capture while the local CPU is decoding this one. Keep
    /// at most one request outstanding so that slow Wi-Fi cannot build a queue.
    private func request() throws {
        guard requested == nil else { return }
        let command = CoreDevice.envelope(feature: Self.feature, action: "com.apple.coredevice.action.capturescreenshot",
            input: .dict([("displayUniqueID", .null), ("requestedFormat", .string("png"))]))
        requested = CACurrentMediaTime()
        try connection.send(command, wantingReply: true)
    }

    func next(discardOld: Bool) throws -> (CMSampleBuffer, CVPixelBuffer, CFTimeInterval) {
        if discardOld, requested != nil {
            _ = try connection.receive(timeout: 10)
            requested = nil
        }
        try request()
        let start = requested ?? CACurrentMediaTime()
        let result = try CoreDevice.output(try connection.receive(timeout: 10), feature: Self.feature)
        let arrival = CACurrentMediaTime()
        requested = nil
        let png = try Self.picture(result)
        try request()
        let (sample, buffer) = try decoder.frame(png, at: arrival)
        let now = CACurrentMediaTime()
        frames += 1
        transferSeconds += arrival - start
        decodeSeconds += now - arrival
        bytes += png.count
        if now - lastReport >= 8 {
            let n = Double(frames)
            Log.info(String(format: "Wi-Fi images: %.1f fps, %.0f KiB/frame, request %.0f ms, decode %.0f ms",
                            n / (now - lastReport), Double(bytes) / 1024 / n, 1000 * transferSeconds / n, 1000 * decodeSeconds / n))
            frames = 0
            transferSeconds = 0
            decodeSeconds = 0
            bytes = 0
            lastReport = now
        }
        return (sample, buffer, arrival)
    }
}

/// Preserve display size and colour in a full-range NV12 sample so both wireless
/// sources use the same sharpness, snapshot, rotation and interaction paths.
final class WirelessImageDecoder {
    private var bitmap: CGContext?
    private var pool: CVPixelBufferPool?
    private var conversion = vImage_ARGBToYpCbCr()
    private var format: CMVideoFormatDescription?

    private func prepare(width: Int, height: Int) throws -> CGContext {
        if let bitmap, bitmap.width == width && bitmap.height == height { return bitmap }
        var range = vImage_YpCbCrPixelRange(Yp_bias: 0, CbCr_bias: 128, YpRangeMax: 255, CbCrRangeMax: 255,
                                            YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height
        ]
        var next: CVPixelBufferPool?
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &next) == kCVReturnSuccess,
              let next,
              vImageConvert_ARGBToYpCbCr_GenerateConversion(kvImage_ARGBToYpCbCrMatrix_ITU_R_709_2, &range,
                  &conversion, kvImageARGB8888, kvImage420Yp8_CbCr8, 0) == kvImageNoError else {
            throw NativeError("Unable to prepare Wi-Fi picture buffers.")
        }
        bitmap.setBlendMode(.copy)
        self.bitmap = bitmap
        pool = next
        format = nil
        return bitmap
    }

    func frame(_ png: Data, at time: CFTimeInterval) throws -> (CMSampleBuffer, CVPixelBuffer) {
        guard png.count <= 48 * 1024 * 1024, png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = values[kCGImagePropertyPixelWidth] as? Int, let h = values[kCGImagePropertyPixelHeight] as? Int,
              (2...8192).contains(w), (2...8192).contains(h), w * h <= 20_000_000,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NativeError("Invalid display image from the iPhone.")
        }
        // NV12 uses pairs of pixels. For an odd dimension, extend only the outermost pixel.
        let width = w + w % 2, height = h + h % 2
        let bitmap = try prepare(width: width, height: height)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var pixel: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else {
            throw NativeError("Unable to allocate a Wi-Fi frame.")
        }
        try convert(bitmap, into: pixel)
        CVBufferSetAttachment(pixel, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixel, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixel, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        if format == nil {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel,
                                                               formatDescriptionOut: &format) == noErr else {
                throw NativeError("Unsupported Wi-Fi frame format.")
            }
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 60000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard let format, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else {
            throw NativeError("Unable to prepare the Wi-Fi frame for display.")
        }
        return (sample, pixel)
    }

    private func convert(_ bitmap: CGContext, into buffer: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw NativeError("Frame unavailable.") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        func plane(_ index: Int) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(buffer, index),
                          height: UInt(CVPixelBufferGetHeightOfPlane(buffer, index)),
                          width: UInt(CVPixelBufferGetWidthOfPlane(buffer, index)),
                          rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, index))
        }
        var rgb = vImage_Buffer(data: bitmap.data, height: UInt(bitmap.height), width: UInt(bitmap.width),
                                rowBytes: bitmap.bytesPerRow)
        var y = plane(0), uv = plane(1)
        guard vImageConvert_ARGB8888To420Yp8_CbCr8(&rgb, &y, &uv, &conversion, nil, 0) == kvImageNoError else {
            throw NativeError("Unable to convert the Wi-Fi frame.")
        }
    }
}
