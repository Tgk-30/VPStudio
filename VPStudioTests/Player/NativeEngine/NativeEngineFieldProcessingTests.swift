import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native field cadence and comb removal", .serialized)
struct NativeEngineFieldProcessingTests {
    @Test func aMovingVerticalEdgeLosesItsCombsWithoutLosingTheLastPair() throws {
        let filter = NativeEngineDeinterlacer(timeBase: .init(num: 1, den: 25), sampleAspect: .init(num: 1, den: 1))
        var owned = av_frame_alloc()
        defer { av_frame_free(&owned) }
        let frame = try #require(owned)
        let width = 96, height = 64
        frame.pointee.width = Int32(width)
        frame.pointee.height = Int32(height)
        frame.pointee.format = AV_PIX_FMT_GRAY8.rawValue
        let allocated = av_frame_get_buffer(frame, 32)
        try #require(allocated >= 0)

        // Count single-line teeth, not changes between adjacent pictures.
        func combs(_ picture: UnsafeMutablePointer<AVFrame>) -> Int {
            let plane = picture.pointee.data.0!
            let stride = Int(picture.pointee.linesize.0)
            var score = 0
            for y in 4..<(height - 4) {
                for x in 0..<width {
                    let index = y * stride + x
                    let a = Int(plane[index - stride]), b = Int(plane[index]), c = Int(plane[index + stride])
                    if abs(a - b) > 120, abs(c - b) > 120, abs(a - c) < 12 { score += 1 }
                }
            }
            return score
        }

        var scores: [Int] = [], stamps: [Int64] = []
        func observe(_ picture: UnsafeMutablePointer<AVFrame>) {
            scores.append(combs(picture))
            stamps.append(picture.pointee.pts)
            #expect(picture.pointee.flags & AV_FRAME_FLAG_INTERLACED == 0)
            #expect(filter.outputTimeBase.num == 1 && filter.outputTimeBase.den == 50)
        }
        for tick in 0..<8 {
            let writable = av_frame_make_writable(frame)
            try #require(writable >= 0)
            frame.pointee.flags = AV_FRAME_FLAG_INTERLACED | AV_FRAME_FLAG_TOP_FIELD_FIRST
            frame.pointee.pts = Int64(tick)
            frame.pointee.duration = 1
            let pixels = try #require(frame.pointee.data.0)
            for y in 0..<height {
                let edge = 12 + 4 * (2 * tick + y % 2)
                let start = y * Int(frame.pointee.linesize.0)
                for x in 0..<width { pixels[start + x] = x < edge ? 235 : 16 }
            }
            #expect(combs(frame) == 224)
            try filter.process(frame, emit: observe)
        }
        try filter.finish(emit: observe)
        #expect(scores.count == 16 && scores.allSatisfy { $0 == 0 })
        #expect(stamps == (0..<16).map(Int64.init))
        try filter.finish(emit: observe)
        #expect(scores.count == 16)
    }

    @Test func autoAndOffRespectCadenceEvenWithoutTheContainerFieldOrder() async throws {
        // Synthetic 2 s, 25i, video only. Suppress the container hint to
        // exercise late discovery from the MPEG-2 pictures themselves.
        for mode: PlayerDeinterlacingMode in [.auto, .off] {
            let input = try await NativeEngineFixtures.input("NativeMediaInterlacedMPEG2.mkv")
            defer { input.close() }
            try await Task.detached {
                try input.withContext { context in
                    let video = try #require(context.pointee.streams?[0])
                    video.pointee.codecpar.pointee.field_order = AV_FIELD_UNKNOWN
                    let decoder = try NativeEngineVideoDecoder(stream: video, hardwareDecodingEnabled: false, deinterlacing: mode)
                    var owned = av_packet_alloc()
                    defer { av_packet_free(&owned) }
                    let packet = try #require(owned)
                    var times: [Double] = [], durations: [Double] = [], fieldCounts: [Int] = []
                    func observe(_ samples: [CMSampleBuffer]) throws {
                        for sample in samples {
                            let buffer = try #require(CMSampleBufferGetImageBuffer(sample))
                            fieldCounts.append(CVBufferCopyAttachment(buffer, kCVImageBufferFieldCountKey, nil) as? Int ?? 0)
                            times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                            durations.append(CMSampleBufferGetDuration(sample).seconds)
                        }
                    }
                    while av_read_frame(context, packet) >= 0 {
                        defer { av_packet_unref(packet) }
                        try observe(decoder.decode(packet))
                    }
                    try observe(decoder.decode(nil))
                    let fps = mode == .auto ? 50 : 25
                    #expect(times.count == fps * 2)
                    #expect(times.enumerated().allSatisfy { abs($0.element - Double($0.offset) / Double(fps)) < 0.001 })
                    #expect(durations.allSatisfy { abs($0 - 1.0 / Double(fps)) < 0.001 })
                    #expect(fieldCounts.allSatisfy { $0 == (mode == .auto ? 1 : 2) })
                }
            }.value
        }
    }
}
