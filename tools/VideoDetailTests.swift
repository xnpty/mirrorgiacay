// Run with tools/test-native-ui.sh
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore

@main
enum VideoDetailTests {
    static func make(_ w: Int, _ h: Int, full: Bool = false) -> CMSampleBuffer {
        var image: CVPixelBuffer?
        let type = full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        precondition(CVPixelBufferCreate(nil, w, h, type, nil, &image) == 0)
        let buffer = image!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0...1 {
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let row = base.advanced(by: y * stride)
                if plane == 0 {
                    memset(row, 65, w / 2)
                    memset(row + w/2, 180, w - w/2)
                } else { memset(row, 124, w) }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        var format: CMVideoFormatDescription?
        precondition(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == 0)
        var time = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                      presentationTimeStamp: CMTime(value: 20, timescale: 60), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        precondition(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                                                              formatDescription: format!, sampleTiming: &time,
                                                              sampleBufferOut: &sample) == 0)
        return sample!
    }

    static func pixel(_ sample: CMSampleBuffer, _ x: Int, _ plane: Int = 0) -> UInt8 {
        let buffer = CMSampleBufferGetImageBuffer(sample)!
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * (CVPixelBufferGetHeightOfPlane(buffer, plane) / 2)
        return CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!.load(fromByteOffset: row + x, as: UInt8.self)
    }

    static func testPlayback() {
        let detail = VideoDetail(useIOSurfaces: false)
        let rgb = RGBDisplay()
        func fill(_ sample: CMSampleBuffer, _ y: UInt8, _ cb: UInt8, _ cr: UInt8) {
            let buffer = CMSampleBufferGetImageBuffer(sample)!
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            for plane in 0...1 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                for row in 0..<(h >> plane) {
                    let line = base.advanced(by: row * stride)
                    memset(line, 0xE9, stride)
                    if plane == 0 { memset(line, Int32(y), w) }
                    else {
                        for x in strideFromZero(w) {
                            line.storeBytes(of: cb, toByteOffset: x, as: UInt8.self)
                            line.storeBytes(of: cr, toByteOffset: x+1, as: UInt8.self)
                        }
                    }
                }
            }
        }
        func strideFromZero(_ w: Int) -> StrideTo<Int> { stride(from: 0, to: w, by: 2) }
        func pixelBGRA(_ sample: CMSampleBuffer) -> [Int] {
            let buffer = CMSampleBufferGetImageBuffer(sample)!
            precondition(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let p = CVPixelBufferGetBaseAddress(buffer)!
            return (0...3).map { Int(p.load(fromByteOffset: $0, as: UInt8.self)) }
        }
        let portrait = make(122, 264), landscape = make(264, 122)
        for sample in [portrait, landscape] {
            let buffer = CMSampleBufferGetImageBuffer(sample)!
            for region in 0..<3 {
                fill(sample, 173, 42, 26)
                precondition(VideoColor.isUsable(buffer), "actual green content must remain visible")
                CVPixelBufferLockBaseAddress(buffer, [])
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
                let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeightOfPlane(buffer, 1)
                let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
                let rows = region == 0 ? 0..<(h/4) : (region == 1 ? 0..<h : (h/4)..<(3*h/4))
                let start = region == 0 ? 0 : w/4/2*2
                let width = region == 0 ? w : (region == 1 ? w/4 : w/2)
                for row in rows { memset(uv + row*stride + start, 0, width) }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                precondition(!VideoColor.isUsable(buffer), "partial loss of chroma")
            }
        }
        print("PASS   Genuine green content accepted, cleared horizontal, vertical and central regions rejected")
        var errors = [String]()
        for source in [portrait, landscape, make(160, 80, full: true)] {
            let buffer = CMSampleBufferGetImageBuffer(source)!
            for value: UInt8 in [1, 8, 16, 19] {
                fill(source, 32, value, value)
                if VideoColor.isUsable(buffer, usb: true) { errors.append("clipped \(value)") }
            }
            for (cb, cr): (UInt8, UInt8) in [(30, 12), (42, 26), (54, 0), (0, 100), (128, 128)] {
                fill(source, 183, cb, cr)
                if !VideoColor.isUsable(buffer, usb: true) { errors.append("colour \(cb) \(cr)") }
            }
            for line in [0, 1, CVPixelBufferGetHeightOfPlane(buffer, 1) - 1] {
                fill(source, 92, 128, 128)
                CVPixelBufferLockBaseAddress(buffer, [])
                let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
                memset(uv + line * stride, 0, CVPixelBufferGetWidth(buffer))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                if VideoColor.isUsable(buffer, usb: true) { errors.append("missing UV row \(line)") }
            }
        }
        if !errors.isEmpty { print("FAIL   \(errors.count) USB errors \(errors.prefix(6))"); exit(1) }
        print("PASS   Clipped chroma and thin damaged rows rejected, highly saturated frames preserved")
        let cases: [(UInt8, UInt8, UInt8, [Int])] = [
            (16,128,128,[0,0,0,255]), (235,128,128,[255,255,255,255]),
            (173,42,26,[0,255,0,255]), (63,102,240,[0,0,255,255]), (32,240,118,[255,0,0,255])
        ]
        var accepted = 0
        var discarded = 0
        for i in 0..<1200 {
            autoreleasepool {
                let input = (i / 11).isMultiple(of: 2) ? portrait : landscape
                let buffer = CMSampleBufferGetImageBuffer(input)!
                let (y, u, v, expected) = cases[i % cases.count]
                let damaged = i % 12 == 0
                fill(input, y, damaged ? 0 : u, damaged ? 0 : v)
                let valid = VideoColor.isUsable(buffer)
                precondition(valid != damaged, "missing UV or false positive")
                guard valid else { discarded += 1; return }
                let mode = PictureDetail.allCases[i % 3]
                let view = input === portrait ? CGSize(width: 60, height: 130) : CGSize(width: 130, height: 60)
                let fitted = detail.render(input, for: view, detail: mode)
                guard let output = rgb.render(fitted) else { preconditionFailure("failed to convert valid frame") }
                let actual = pixelBGRA(output)
                precondition(zip(actual,expected).allSatisfy { abs($0.0 - $0.1) <= 3 }, "colour mismatch \(actual) vs \(expected)")
                precondition(CMSampleBufferGetPresentationTimeStamp(output) == CMSampleBufferGetPresentationTimeStamp(input))
                accepted += 1
            }
        }
        precondition(accepted == 1100 && discarded == 100)
        print("PASS   Intel BGRA, 1,100 correct colour frames, 100 corrupted frames skipped, 109 turns")
    }

    static func testUSBFormats() {
        for type in [kCVPixelFormatType_32BGRA, kCVPixelFormatType_422YpCbCr8] {
            for (width, height) in [(122, 264), (264, 122)] {
                var image: CVPixelBuffer?
                precondition(CVPixelBufferCreate(nil, width, height, type, nil, &image) == kCVReturnSuccess)
                guard let image else { preconditionFailure("no packed buffer") }
                let bgra = type == kCVPixelFormatType_32BGRA
                func fill(_ pixel: UInt32) {
                    precondition(CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess)
                    defer { CVPixelBufferUnlockBaseAddress(image, []) }
                    let stride = CVPixelBufferGetBytesPerRow(image)
                    let base = CVPixelBufferGetBaseAddress(image)!
                    for y in 0..<height {
                        let row = base + y * stride
                        memset(row, 0xff, stride)
                        for x in 0..<(bgra ? width : width/2) {
                            row.storeBytes(of: pixel, toByteOffset: x * 4, as: UInt32.self)
                        }
                    }
                }
                fill(0)
                precondition(!VideoColor.isUsable(image, usb: true), "padding cannot mask a cleared surface")
                if !bgra {
                    fill(0xE010_5010)
                    precondition(!VideoColor.isUsable(image, usb: true), "clipped packed chroma")
                }
                fill(bgra ? 0xFF00_0000 : 0x1080_1080)
                precondition(VideoColor.isUsable(image, usb: true), "valid black content")
                fill(bgra ? 0xFF00_FF00 : 0xAD1A_AD2A)
                precondition(VideoColor.isUsable(image, usb: true), "valid green content")
            }
        }
        print("PASS   USB BGRA and 2vuy fallback, padding, opaque black, green, cleared surfaces and rotation")
    }

    static func main() {
        testUSBFormats()
        testPlayback()
        let detail = VideoDetail()
        let nearFlat = make(64, 64)
        let flatBuffer = CMSampleBufferGetImageBuffer(nearFlat)!
        CVPixelBufferLockBaseAddress(flatBuffer, [])
        let row = CVPixelBufferGetBaseAddressOfPlane(flatBuffer, 0)! + CVPixelBufferGetBytesPerRowOfPlane(flatBuffer, 0) * 32
        row.storeBytes(of: UInt8(66), toByteOffset: 12, as: UInt8.self)
        row.storeBytes(of: UInt8(64), toByteOffset: 20, as: UInt8.self)
        CVPixelBufferUnlockBaseAddress(flatBuffer, [])
        for mode in [PictureDetail.sharp, .extraSharp] {
            let sample = detail.render(nearFlat, for: CGSize(width: 64, height: 64), detail: mode)
            precondition(sample !== nearFlat && pixel(sample, 12) == 66 && pixel(sample, 20) == 64,
                         "do not amplify one-step compression noise")
        }
        for w in [16, 18, 20, 32, 34, 62, 106, 388, 1170] {
            let size = CGSize(width: w, height: 64)
            for full in [true, false] {
                let input = make(w, 64, full: full)
                let normal = detail.render(input, for: size, detail: .original)
                let a = detail.render(input, for: size, detail: .sharp)
                let b = detail.render(input, for: size, detail: .extraSharp)
                let x = w / 2
                precondition(normal === input && a !== input && b !== input, "unexpected fallback")
                precondition(pixel(input, x-1) == 65 && pixel(input, x) == 180)
                precondition(pixel(a, 1) == 65 && pixel(b, w-1) == 180, "flat areas")
                precondition(pixel(a, 1, 1) == 124 && pixel(b, w-1, 1) == 124, "chroma")
                precondition(CMSampleBufferGetPresentationTimeStamp(a) == CMSampleBufferGetPresentationTimeStamp(input))
                precondition(CVBufferHasAttachment(CMSampleBufferGetImageBuffer(a)!, kCVImageBufferYCbCrMatrixKey))
                if w >= 18 {
                    precondition(pixel(a, x-1) == 53 && pixel(a, x) == 192, "sharp edge")
                    precondition(pixel(b, x-1) == 45 && pixel(b, x) == 200, "bounded edge")
                }
            }
        }
        print("PASS   Flat fields, edges, plane strides, NV12 video/full, metadata, timestamps and original frame")
        let input = make(1170, 2532)
        let requested = [CGSize(width: 360, height: 779), CGSize(width: 720, height: 1558), CGSize(width: 1170, height: 2532)]
        for screen in requested {
            var times: [Double] = []
            let target = VideoDetail.outputSize(source: requested.last!, display: screen)
            for _ in 0..<80 {
                autoreleasepool {
                    let start = CACurrentMediaTime()
                    let sample = detail.render(input, for: screen, detail: .sharp)
                    times.append((CACurrentMediaTime() - start)*1000)
                    let result = CMSampleBufferGetImageBuffer(sample)!
                    precondition(sample !== input && CVPixelBufferGetWidth(result) == Int(target.width)
                                 && CVPixelBufferGetHeight(result) == Int(target.height))
                    precondition(abs(Int(pixel(sample, 0, 1)) - 124) <= 1)
                }
            }
            times.sort()
            print(String(format: "PASS   1170×2532 → %d×%d  CPU median %.2f ms, p95 %.2f ms",
                         Int(target.width), Int(target.height), times[40], times[75]))
        }
        let landscape = CGSize(width: 2532, height: 1170)
        precondition(VideoDetail.outputSize(source: landscape, display: requested[1]) == landscape)
        precondition(VideoDetail.outputSize(source: landscape, display: CGSize(width: 5000, height: 2400)) == landscape)
        precondition(VideoDetail.outputSize(source: landscape, display: .zero) == landscape)
        print("PASS   Rotation, missing display and upscaling guards")
    }
}
