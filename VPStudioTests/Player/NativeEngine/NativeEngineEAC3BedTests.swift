import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// Separate from the transport suite so these authored tones can be checked
/// without creating any player or audio renderer.
@Suite("E-AC-3 bed, decode only")
struct NativeEngineEAC3BedTests {
    @Test func compressedAccessUnitsDecodeToTheAuthoredCenterTone() async throws {
        let file = "NativeMediaEAC3.mkv"
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(file)
        defer { pipeline.stop() }
        try #require(pipeline.usesPassthrough)
        let track = try #require(opened.selectedAudio)
        #expect(opened.audioTracks.first { $0.index == track }?.channels == 6)
        pipeline.start(at: 0)
        let ready = await NativeEngineFixtures.wait(10) { pipeline.audio.level.count >= 8 }
        try #require(ready)
        let units = try (0..<8).map { _ -> Data in
            let popped = pipeline.audio.pop()
            let sample = try #require(popped)
            let format = try #require(CMSampleBufferGetFormatDescription(sample))
            #expect(CMFormatDescriptionGetMediaSubType(format) == kAudioFormatEnhancedAC3)
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            let length = CMBlockBufferGetDataLength(block)
            try #require(length > 4 && length < 65_536)
            var bytes = Data(count: length)
            let status = bytes.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
            }
            try #require(status == noErr)
            #expect(bytes.starts(with: [0x0b, 0x77]))
            return bytes
        }
        // Decode the queue's bytes, not a second read of the source packets.
        let input = try await NativeEngineFixtures.input(file)
        let power = try await Task.detached {
            try input.withContext { context -> [Double] in
                let stream = try #require(context.pointee.streams[Int(track)])
                let decoder = try NativeEngineAudioDecoder(stream: stream)
                var allocated = av_packet_alloc()
                defer { av_packet_free(&allocated) }
                let packet = try #require(allocated)
                var power = Array(repeating: 0.0, count: 6)
                func measure(_ buffers: [CMSampleBuffer]) throws {
                    for sample in buffers {
                        let format = try #require(CMSampleBufferGetFormatDescription(sample))
                        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
                        try #require(asbd.mBytesPerFrame == 24 && asbd.mChannelsPerFrame == 6)
                        let block = try #require(CMSampleBufferGetDataBuffer(sample))
                        let length = CMBlockBufferGetDataLength(block)
                        try #require(length > 0 && length.isMultiple(of: 24))
                        var values = [Float](repeating: 0, count: length / 4)
                        let status = values.withUnsafeMutableBytes {
                            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
                        }
                        try #require(status == noErr)
                        for (i, value) in values.enumerated() { power[i % 6] += Double(value * value) }
                    }
                }
                for (index, bytes) in units.enumerated() {
                    let status = av_new_packet(packet, Int32(bytes.count))
                    try #require(status == 0)
                    defer { av_packet_unref(packet) }
                    bytes.copyBytes(to: try #require(packet.pointee.data), count: bytes.count)
                    packet.pointee.pts = av_rescale_q(Int64(index * 1_536), AVRational(num: 1, den: 48_000), stream.pointee.time_base)
                    try measure(decoder.decode(packet))
                }
                try measure(decoder.decode(nil))
                return power
            }
        }.value
        // Independent FFmpeg decode: the fixture has a centre tone, NOT six
        // tones or an Atmos object mix. Reject digital silence or a channel swap.
        #expect(power[2] > 1 && power[2].isFinite, "\(power)")
        for channel in [0, 1, 3, 4, 5] { #expect(power[channel] < 0.01, "\(power)") }
    }
}
