import AVFoundation
import Testing
@testable import VPStudio

/// AV1, spatial, interlaced and other films are decoded by the app, and a decoded picture is large: whoever has passed one
/// on must not keep it.
@Suite("Pictures are let go of")
struct NativePicturesLetGoTests {
    private struct Kept { weak var picture: CVPixelBuffer? }

    private static func picture(_ number: Int) throws -> (sample: CMSampleBuffer, picture: CVPixelBuffer) {
        var picture: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &picture)
        let made = try #require(picture)
        let time = CMTime(value: CMTimeValue(number), timescale: 25)
        let sample = try CMSampleBuffer(imageBuffer: made, formatDescription: CMVideoFormatDescription(imageBuffer: made),
                                        sampleTiming: CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 25),
                                                                         presentationTimeStamp: time, decodeTimeStamp: .invalid))
        return (sample, made)
    }

    /// The list that hands them to the renderer kept the last 256: 0.8 GB in 1080p, 6.4 GB in 4K with 10 bits (F39; the
    /// YAWF Player's lead saw 25 GB with an 8K film in the simulator, December 25, 2026).
    @Test func aPictureHandedOverIsLetGoOf() throws {
        let queue = NativeEngineSampleQueue()
        var kept: [Kept] = []
        for number in 0..<6 {
            try autoreleasepool {
                let (sample, picture) = try Self.picture(number)
                kept.append(Kept(picture: picture))
                queue.append(sample, generation: 0)
            }
        }
        #expect(kept.allSatisfy { $0.picture != nil }, "those that wait are there")
        for number in 0..<4 {
            autoreleasepool { #expect(queue.pop().map { CMSampleBufferGetPresentationTimeStamp($0).value } == CMTimeValue(number)) }
        }
        let held = kept.map { $0.picture != nil }
        #expect(held == [false, false, false, false, true, true])
        let level = queue.level
        #expect(level.count == 2 && abs(level.seconds - 0.08) < 0.001, "\(level)")
        queue.reset()
        #expect(kept.allSatisfy { $0.picture == nil })
    }
}
