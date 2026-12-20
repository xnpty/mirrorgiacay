// Each generated file contains one Annex B access-unit delimiter per frame.
#if arch(x86_64)
import CoreVideo
import Foundation
import ReceiverBridge

@main enum CPUDecoderTests {
    static func main() throws {
        guard let decoder = MGCDecoderCreate() else { fatalError("CPU H.264 unavailable") }
        defer { MGCDecoderDestroy(decoder) }
        var frames = 0
        var times = [Double]()
        for (index, file) in CommandLine.arguments.dropFirst().enumerated() {
            let data = try Data(contentsOf: URL(fileURLWithPath: file))
            var cursor = data.startIndex
            var starts: [Int] = []
            while cursor < data.endIndex, let hit = data.range(of: Data([0,0,0,1,9]), in: cursor..<data.endIndex) {
                starts.append(hit.lowerBound)
                cursor = hit.upperBound
            }
            starts.append(data.endIndex)
            precondition(starts.count > 2)
            let oldFrameCount = frames
            for (start,end) in zip(starts,starts.dropFirst()) {
                try autoreleasepool {
                    var status: Int32 = -1
                    let before = DispatchTime.now().uptimeNanoseconds
                    let pixel = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> CVPixelBuffer? in
                        MGCDecode(decoder, raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: start), end-start, &status)
                    }
                    guard let pixel else { throw NSError(domain:"CPU H.264",code:Int(status)) }
                    times.append(Double(DispatchTime.now().uptimeNanoseconds - before)/1e6)
                    precondition(VideoColor.isUsable(pixel))
                    let w = CVPixelBufferGetWidth(pixel)
                    let h = CVPixelBufferGetHeight(pixel)
                    precondition((index % 2 == 0) == (w < h))
                    precondition(CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess)
                    let uv = CVPixelBufferGetBaseAddressOfPlane(pixel,1)!.assumingMemoryBound(to: UInt8.self)
                    let colors = Set(stride(from: 32,to: w-12, by: 12).map { uv[$0] })
                    precondition(colors.count >= 4)
                    CVPixelBufferUnlockBaseAddress(pixel,.readOnly)
                    frames += 1
                }
            }
            precondition(frames - oldFrameCount == starts.count-1)
        }
        times.sort()
        precondition(!times.isEmpty)
        print(String(format: "PASS   Intel CPU H.264, %d colour frames, %d orientation changes, median %.2f ms, p95 %.2f ms",
                     frames, CommandLine.arguments.count-2, times[times.count/2], times[Int(0.95*Double(times.count))]))
    }
}
#endif
