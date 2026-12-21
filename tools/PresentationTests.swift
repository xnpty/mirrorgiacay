// Offline, Intel-only throughput test of decoding, detail and RGB presentation.
// No receiver, window or device. The simulated clock consumes up to one output
// on each 60 Hz tick and never counts duplicate pictures.
#if arch(x86_64)
import AVFoundation
import CoreVideo
import Foundation
import QuartzCore
import ReceiverBridge

@main
enum PresentationTests {
    static func units(_ path: String) throws -> [Data] {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        var start = bytes.startIndex, offsets = [Int]()
        while start < bytes.endIndex,
              let match = bytes.range(of: Data([0,0,0,1,9]), in: start..<bytes.endIndex) {
            offsets.append(match.lowerBound)
            start = match.upperBound
        }
        offsets.append(bytes.endIndex)
        return zip(offsets, offsets.dropFirst()).map { bytes.subdata(in: $0..<$1) }
    }

    static func main() throws {
        let files = CommandLine.arguments.dropFirst()
        precondition(files.count == 2)
        let input = try files.map(units)
        let queue = AirPlayImageQueue()
        guard let decoder = MGCDecoderCreate() else { fatalError("CPU decoder unavailable") }
        defer { MGCDecoderDestroy(decoder) }
        let budget = 1.0 / 60.0
        var counts = [Int]()
        for (index, stream) in input.enumerated() {
            let size = index == 0 ? CGSize(width: 720, height: 1558) : CGSize(width: 1558, height: 720)
            let clock = CACurrentMediaTime()
            var displayed = 0
            var decode = [Double]()
            var age = [Double]()
            for i in 0..<(stream.count+1) {
                let tick = clock + Double(i)*budget
                let delay = tick - CACurrentMediaTime()
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                if let picture = queue.take() {
                    precondition((picture.pixels.width < picture.pixels.height) == (index == 0))
                    displayed += 1
                    age.append((CACurrentMediaTime() - picture.received)*1000)
                }
                if i == stream.count { break }
                autoreleasepool {
                    let start = CACurrentMediaTime()
                    var status: Int32 = -1
                    let pixel: CVPixelBuffer? = stream[i].withUnsafeBytes { raw in
                        MGCDecode(decoder, raw.bindMemory(to: UInt8.self).baseAddress!, raw.count, &status)
                    }
                    guard let pixel, VideoColor.isUsable(pixel) else { preconditionFailure("Missing frame \(i), \(status)") }
                    decode.append((CACurrentMediaTime() - start)*1000)
                    var description: CMVideoFormatDescription?
                    var sample: CMSampleBuffer?
                    var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(i), timescale: 60),
                                                  decodeTimeStamp: .invalid)
                    precondition(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &description) == 0)
                    precondition(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: description!,
                                                                          sampleTiming: &time, sampleBufferOut: &sample) == 0)
                    queue.submit(sample!, display: size, detail: .sharp)
                }
            }
            let elapsed = CACurrentMediaTime() - clock
            queue.finishWork()
            queue.clear()
            precondition(displayed > 0)
            counts.append(displayed)
            age.sort()
            decode.sort()
            print(String(format: "PACING  %dx%d, %d/%d frames at 60 Hz, %.2f fps, decode p95 %.2f ms, frame age p95 %.2f ms",
                         Int(size.width), Int(size.height), displayed, stream.count, Double(displayed)/elapsed,
                         decode[Int(Double(decode.count)*0.95)], age[Int(Double(age.count)*0.95)]))
        }
        precondition(counts.count == 2)
    }
}
#endif
