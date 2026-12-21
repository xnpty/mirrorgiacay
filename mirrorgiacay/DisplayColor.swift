import Accelerate
import CoreMedia
import CoreVideo
import Foundation

/// Validate the actual planes, not the colour of the picture. Black, pure
/// green, blank application screens and colour bars are all valid content.
enum VideoColor {
    static func isNV12(_ buffer: CVPixelBuffer) -> Bool {
        let type = CVPixelBufferGetPixelFormatType(buffer)
        return type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
               type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    /// Some USB decoders clamp cleared chroma to the video-range floor
    /// (16,16) instead of leaving (0,0). Neither pair encodes a real green.
    /// Check both components together so a saturated single channel survives.
    @inline(__always)
    private static func missingChroma(_ pair: UInt16) -> Bool {
        pair & 0xff < 20 && pair >> 8 < 20
    }

    static func isUsable(_ buffer: CVPixelBuffer, usb: Bool = false) -> Bool {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w > 0, h > 0 else { return false }
        guard isNV12(buffer) else { return !usb || usablePackedUSB(buffer, width: w, height: h) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              CVPixelBufferGetWidthOfPlane(buffer, 0) >= w, CVPixelBufferGetHeightOfPlane(buffer, 0) >= h,
              CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) >= w,
              CVPixelBufferGetWidthOfPlane(buffer, 1) >= (w+1)/2,
              CVPixelBufferGetHeightOfPlane(buffer, 1) >= (h+1)/2,
              CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) >= (w+1)/2*2,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetBaseAddressOfPlane(buffer, 0) != nil,
              let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return false }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        // A cleared CbCr plane renders as green, even when the luma plane is
        // correct. A neutral chroma pair is 128,128. No valid RGB colour
        // produces 0,0. Ignore row padding, which the producer needn't fill.
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        if usb {
            // A line near the edge can lie entirely between grid samples.
            // Only probe the visible portion, never the extended pixels.
            let rect = CVImageBufferGetCleanRect(buffer)
            let left = max(0, min(cw - 1, Int(rect.minX / 2)))
            let right = min(cw - 1, max(left, Int((rect.maxX - 1) / 2)))
            let top = max(0, min(ch - 1, Int(rect.minY / 2)))
            let bottom = min(ch - 1, max(top, Int((rect.maxY - 1) / 2)))
            for y in top...bottom {
                let row = uv + y * stride
                let center = (left + right) / 2
                if missingChroma(row.loadUnaligned(fromByteOffset: center * 2, as: UInt16.self)),
                   missingChroma(row.loadUnaligned(fromByteOffset: (left + center) / 2 * 2, as: UInt16.self)),
                   missingChroma(row.loadUnaligned(fromByteOffset: (center + right) / 2 * 2, as: UInt16.self)) {
                    return false
                }
            }
        }
        // One populated tile cannot vouch for the rest of the image. Check a
        // grid inside the visible pixels to catch partially cleared frames
        // and strips, including after rotation. Never inspect row padding.
        let rows = min(ch, 16), columns = min(cw, 12)
        var missing = 0
        var emptyColumns: UInt16 = (1 << columns) - 1
        for row in 0..<rows {
            let line = uv.advanced(by: (2 * row + 1) * ch / (2 * rows) * stride)
            var rowValid = false
            for col in 0..<columns {
                let x = (2 * col + 1) * cw / (2 * columns) * 2
                let pair = line.loadUnaligned(fromByteOffset: x, as: UInt16.self)
                if usb ? missingChroma(pair) : pair == 0 {
                    missing += 1
                } else {
                    rowValid = true
                    emptyColumns &= ~(1 << col)
                }
            }
            if !rowValid { return false }
        }
        return emptyColumns == 0 && missing * 12 < rows * columns
    }

    private static func usablePackedUSB(_ buffer: CVPixelBuffer, width: Int, height: Int) -> Bool {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let bgra = format == kCVPixelFormatType_32BGRA
        guard bgra || format == kCVPixelFormatType_422YpCbCr8 else { return false }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let groups = bgra ? width : (width + 1) / 2
        guard stride >= groups * 4, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        // 2vuy stores Cb,Y0,Cr,Y1. In BGRA a cleared surface has no alpha
        // or colour at all. Opaque black and green must remain displayable.
        let rows = min(16, height), columns = min(12, groups)
        for y in 0..<rows {
            let line = base + (2 * y + 1) * height / (2 * rows) * stride
            var valid = false
            for x in 0..<columns {
                let offset = (2 * x + 1) * groups / (2 * columns) * 4
                let word = line.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                if bgra ? word != 0 : ((word & 255) >= 20 || ((word >> 16) & 255) >= 20) {
                    valid = true
                    break
                }
            }
            if !valid { return false }
        }
        return true
    }

    static func conversion(for buffer: CVPixelBuffer) -> vImage_YpCbCrToARGB? {
        let full = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let space = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let matrix = space == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String
            ? kvImage_YpCbCrToARGBMatrix_ITU_R_601_4 : kvImage_YpCbCrToARGBMatrix_ITU_R_709_2
        var range = vImage_YpCbCrPixelRange(Yp_bias: full ? 0 : 16, CbCr_bias: 128, YpRangeMax: full ? 255 : 235,
                                           CbCrRangeMax: full ? 255 : 240, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
        var conversion = vImage_YpCbCrToARGB()
        guard vImageConvert_YpCbCrToARGB_GenerateConversion(matrix!, &range, &conversion,
                      kvImage420Yp8_CbCr8, kvImageARGB8888, 0) == kvImageNoError else { return nil }
        return conversion
    }
}

/// The Intel display path hands AVFoundation one complete packed image, so
/// the compositor never has to pair a new luma surface with a separate UV
/// surface during a resolution change. Runs on the presentation queue only.
final class RGBDisplay {
    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    private var size = CGSize.zero
    private var surfaces = true
    private let limits = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary

    private func allocate(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        let requestedSize = CGSize(width: width, height: height)
        if pool == nil || requestedSize != size {
            var options: [CFString: Any] = [kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
            if surfaces { options[kCVPixelBufferIOSurfacePropertiesKey] = [String: Any]() }
            var next: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, options as CFDictionary, &next) == kCVReturnSuccess,
                  let next else { return nil }
            pool = next
            size = requestedSize
            format = nil
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &buffer)
        if status == kCVReturnWouldExceedAllocationThreshold { return nil }
        if status != kCVReturnSuccess, surfaces {
            surfaces = false
            self.pool = nil
            return allocate(width, height)
        }
        return status == kCVReturnSuccess ? buffer : nil
    }

    /// nil means keep the last good picture instead of changing formats under load.
    func render(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let source = CMSampleBufferGetImageBuffer(sample) else { return nil }
        guard VideoColor.isNV12(source) else { return sample }
        guard VideoColor.isUsable(source) else { return nil }
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        let matrix = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, nil) as? String
        guard width.isMultiple(of: 2), height.isMultiple(of: 2),
              matrix == nil || matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String ||
              matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String else { return sample }
        guard let dest = allocate(width, height), convert(source, to: dest) else { return nil }
        CVBufferRemoveAllAttachments(dest)
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey,
                    kCVImageBufferCleanApertureKey, kCVImageBufferPixelAspectRatioKey,
                    kCVImageBufferDisplayDimensionsKey] {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(dest, key, value, .shouldPropagate)
            }
        }
        if format.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: dest) }) ?? true {
            var next: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: dest,
                                                               formatDescriptionOut: &next) == noErr else { return nil }
            format = next
        }
        guard let format else { return nil }
        var output: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample),
                                        presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                                        decodeTimeStamp: CMSampleBufferGetDecodeTimeStamp(sample))
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: dest, formatDescription: format,
                                                        sampleTiming: &timing, sampleBufferOut: &output) == noErr else { return nil }
        return output
    }

    private func convert(_ source: CVPixelBuffer, to dest: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPlaneCount(source) == 2,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(dest, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(dest, []) }
        guard var conversion = VideoColor.conversion(for: source),
              let y = CVPixelBufferGetBaseAddressOfPlane(source, 0),
              let uv = CVPixelBufferGetBaseAddressOfPlane(source, 1),
              let pixels = CVPixelBufferGetBaseAddress(dest) else { return false }
        let w = UInt(CVPixelBufferGetWidth(source)), h = UInt(CVPixelBufferGetHeight(source))
        var luma = vImage_Buffer(data: y, height: h, width: w, rowBytes: CVPixelBufferGetBytesPerRowOfPlane(source, 0))
        var chroma = vImage_Buffer(data: uv, height: h/2, width: w/2, rowBytes: CVPixelBufferGetBytesPerRowOfPlane(source, 1))
        var output = vImage_Buffer(data: pixels, height: h, width: w, rowBytes: CVPixelBufferGetBytesPerRow(dest))
        let bgra: [UInt8] = [3, 2, 1, 0]
        return vImageConvert_420Yp8_CbCr8ToARGB8888(&luma, &chroma, &output, &conversion, bgra, 255, 0) == kvImageNoError
    }
}
