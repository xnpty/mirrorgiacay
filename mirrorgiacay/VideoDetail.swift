import Accelerate
import CoreMedia
import CoreVideo
import Foundation

/// The image arriving from the phone is always kept at its original resolution. Only the
/// copy submitted to the display layer is fitted to the physical pixels of the Mac screen.
enum PictureDetail: Int, CaseIterable {
    case original, sharp, extraSharp

    static var current: Self {
        get {
            let setting = UserDefaults.standard.object(forKey: "pictureDetail") as? Int
            return setting.flatMap(Self.init(rawValue:)) ?? .sharp
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "pictureDetail") }
    }
}

/// Shared by USB and Wi-Fi. Run synchronously on the frame queue, after the visibility
/// and backpressure checks. Never queue extra work, retain the capture pool or change a
/// decoder reference frame in place. Unsupported formats go straight to AVFoundation.
final class VideoDetail {
    private let lock = NSLock()
    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    private var configuration: Configuration?
    private var scratch: vImage_Buffer?
    private var useIOSurfaces: Bool
    private let allocationLimit = [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary

    init(useIOSurfaces: Bool = true) { self.useIOSurfaces = useIOSurfaces }

    private struct Configuration: Equatable {
        let width: Int
        let height: Int
        let type: OSType
    }

    deinit { scratch?.free() }

    /// NV12 uses one chroma pair per 2x2 block. Do not invent pixels if zoomed in,
    /// and don't use the old portrait dimensions to resample a new landscape frame.
    static func outputSize(source: CGSize, display: CGSize) -> CGSize {
        guard source.width >= 2, source.height >= 2, display.width >= 2, display.height >= 2,
              display.width.isFinite, display.height.isFinite,
              (source.width > source.height) == (display.width > display.height) else { return source }
        let ratio = min(display.width / source.width, display.height / source.height)
        guard ratio < 1 else { return source }
        func even(_ n: CGFloat) -> CGFloat { max(2, (n * ratio * 0.5).rounded() * 2) }
        return CGSize(width: even(source.width), height: even(source.height))
    }

    func render(_ sample: CMSampleBuffer, for display: CGSize, detail: PictureDetail) -> CMSampleBuffer {
        guard detail != .original, let source = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetPlaneCount(source) == 2 else { return sample }
        let type = CVPixelBufferGetPixelFormatType(source)
        guard type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
              type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return sample }
        let input = CGSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        // A nontrivial clean aperture needs AVFoundation's own crop and aspect handling.
        guard CVImageBufferGetCleanRect(source).size == input, lock.try() else { return sample }
        defer { lock.unlock() }
        let size = Self.outputSize(source: input, display: display)
        let config = Configuration(width: Int(size.width), height: Int(size.height), type: type)
        guard config.width >= 16, config.height >= 16, config.width % 2 == 0, config.height % 2 == 0,
              let dest = allocate(config), fill(dest, from: source, detail: detail) else { return sample }

        CVBufferRemoveAllAttachments(dest)
        CVBufferPropagateAttachments(source, dest)
        if size != input {
            CVBufferRemoveAttachment(dest, kCVImageBufferCleanApertureKey)
            CVBufferRemoveAttachment(dest, kCVImageBufferDisplayDimensionsKey)
            CVBufferRemoveAttachment(dest, kCVImageBufferPreferredCleanApertureKey)
        }
        if format.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: dest) }) ?? true {
            var next: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: dest,
                                                               formatDescriptionOut: &next) == noErr else { return sample }
            format = next
        }
        guard let format else { return sample }
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample),
                                        presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                                        decodeTimeStamp: CMSampleBufferGetDecodeTimeStamp(sample))
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: dest, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &result) == noErr else { return sample }
        return result ?? sample
    }

    private func allocate(_ config: Configuration) -> CVPixelBuffer? {
        if configuration != config {
            var info: [CFString: Any] = [
                kCVPixelBufferWidthKey: config.width, kCVPixelBufferHeightKey: config.height,
                kCVPixelBufferPixelFormatTypeKey: config.type
            ]
            if useIOSurfaces { info[kCVPixelBufferIOSurfacePropertiesKey] = [String: Any]() }
            var next: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, info as CFDictionary, &next) == kCVReturnSuccess,
                  let next, let luma = try? vImage_Buffer(width: config.width, height: config.height,
                                                          bitsPerPixel: 8) else { return nil }
            scratch?.free()
            scratch = luma
            pool = next
            format = nil
            configuration = config
        }
        guard let pool else { return nil }
        var image: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, allocationLimit, &image)
        if status != kCVReturnSuccess, status != kCVReturnWouldExceedAllocationThreshold, useIOSurfaces {
            // Headless and software-only displays may not provide IOSurfaces.
            useIOSurfaces = false
            configuration = nil
            return allocate(config)
        }
        guard status == kCVReturnSuccess else { return nil }
        return image
    }

    private func fill(_ dest: CVPixelBuffer, from source: CVPixelBuffer, detail: PictureDetail) -> Bool {
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(dest, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(dest, []) }
        func plane(_ buffer: CVPixelBuffer, _ index: Int) -> vImage_Buffer? {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, index) else { return nil }
            return vImage_Buffer(data: base, height: UInt(CVPixelBufferGetHeightOfPlane(buffer, index)),
                                 width: UInt(CVPixelBufferGetWidthOfPlane(buffer, index)),
                                 rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, index))
        }
        guard var y = plane(source, 0), var c = plane(source, 1), let outY = plane(dest, 0),
              var outC = plane(dest, 1), var temp = scratch else { return false }
        if y.width != outY.width || y.height != outY.height {
            guard vImageScale_Planar8(&y, &temp, nil, vImage_Flags(kvImageHighQualityResampling)) == kvImageNoError,
                  vImageScale_CbCr8(&c, &outC, nil, 0) == kvImageNoError else { return false }
            y = temp
        } else {
            guard vImageCopyBuffer(&c, &outC, 2, 0) == kvImageNoError else { return false }
        }

        // Sharpen luminance alone, leaving colour edges and flat areas alone. Limit the
        // correction per pixel to avoid bright outlines around white type on dark backgrounds.
        let full = CVPixelBufferGetPixelFormatType(dest) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        Self.sharpen(y, outY, strong: detail == .extraSharp, fullRange: full)
        return true
    }

    private static func sharpen(_ source: vImage_Buffer, _ output: vImage_Buffer, strong: Bool, fullRange: Bool) {
        let width = Int(source.width), height = Int(source.height)
        let limit = SIMD16<Int16>(repeating: strong ? 20 : 12)
        let lower = SIMD16<Int16>(repeating: fullRange ? 0 : 16)
        let upper = SIMD16<Int16>(repeating: fullRange ? 255 : 235)
        let floor = SIMD16<Int16>(repeating: 4)
        @inline(__always) func clamp(_ v: SIMD16<Int16>, _ lo: SIMD16<Int16>, _ hi: SIMD16<Int16>) -> SIMD16<Int16> {
            v.replacing(with: lo, where: v .< lo).replacing(with: hi, where: v .> hi)
        }
        // The final vector overlaps the preceding one
        // when needed, always inside the source row (including the two neighbours).
        for row in 0..<height {
            let center = source.data.advanced(by: row * source.rowBytes)
            let dest = output.data.advanced(by: row * output.rowBytes)
            guard row > 0, row < height - 1, width >= 18 else {
                memcpy(dest, center, width)
                continue
            }
            dest.storeBytes(of: center.load(as: UInt8.self), as: UInt8.self)
            dest.storeBytes(of: center.load(fromByteOffset: width - 1, as: UInt8.self), toByteOffset: width - 1, as: UInt8.self)
            var x = 1
            while true {
                @inline(__always) func pixels(_ offset: Int) -> SIMD16<Int16> {
                    SIMD16<Int16>(truncatingIfNeeded: center.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self))
                }
                let value = pixels(x)
                let surround = pixels(x - 1) &+ pixels(x + 1) &+ pixels(x - source.rowBytes) &+ pixels(x + source.rowBytes)
                let edge = (value &<< 2) &- surround
                // Give thin strokes a little more contrast after resizing.
                // Avoid magnifying near-flat codec noise in soft gradients.
                // A soft threshold keeps the whole calculation vectorized,
                // including on Intel Macs without wider SIMD instructions.
                let detail = edge &- clamp(edge, .zero &- floor, floor)
                let correction = strong ? ((detail &+ 2) &>> 2) : ((detail &* 3 &+ 8) &>> 4)
                let bounded = clamp(correction, .zero &- limit, limit)
                let result = SIMD16<UInt8>(truncatingIfNeeded: clamp(value &+ bounded, lower, upper))
                dest.storeBytes(of: result, toByteOffset: x, as: SIMD16<UInt8>.self)
                if x + 16 >= width - 1 { break }
                x = min(x + 16, width - 17)
            }
        }
    }
}
