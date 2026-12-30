import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Actual native fragment decode clocks")
struct NativeFragmentTimingTests {
    @Test func readsTheRealAACWritersClockAndDurationAcrossFragments() throws {
        let format = try #require(avformat_alloc_context())
        defer { avformat_free_context(format) }
        let stream = try #require(avformat_new_stream(format, nil))
        stream.pointee.index = 0
        stream.pointee.time_base = AVRational(num: 1, den: 48_000)
        let parameters = stream.pointee.codecpar!
        parameters.pointee.codec_type = AVMEDIA_TYPE_AUDIO
        parameters.pointee.codec_id = AV_CODEC_ID_AAC
        parameters.pointee.sample_rate = 48_000
        av_channel_layout_default(&parameters.pointee.ch_layout, 2)
        parameters.pointee.extradata = av_mallocz(2 + 64)?.assumingMemoryBound(to: UInt8.self)
        parameters.pointee.extradata_size = 2
        let extra = try #require(parameters.pointee.extradata)
        extra[0] = 0x11
        extra[1] = 0x90
        let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        let value = try #require(packet)
        try #require(av_new_packet(value, 8) >= 0)
        value.pointee.duration = 1_024
        value.pointee.flags = AV_PKT_FLAG_KEY
        for time: Int64 in [0, 1_024] {
            value.pointee.pts = time; value.pointee.dts = time
            try muxer.append(value)
        }
        let first = try NativeFragmentTiming(fragment: muxer.finishFragment())
        #expect(first.decodeTime == 0 && first.duration == 2_048 && first.sampleCount == 2)
        #expect(first.sequenceNumber == 1)
        #expect(first.minimumSampleDuration == 1_024)
        value.pointee.pts = 2_048; value.pointee.dts = 2_048
        try muxer.append(value)
        let last = try NativeFragmentTiming(fragment: muxer.finish())
        #expect(last.decodeTime == 2_048 && last.duration == 1_024 && last.sampleCount == 1)
        #expect(last.sequenceNumber == 2)
        #expect(muxer.outputTimeBase.num == 1 && muxer.outputTimeBase.den == 48_000)
    }

    @Test func supportsExplicitSampleDurationsAndRejectsTruncatedOrAmbiguousBoxes() throws {
        let valid = fragment(start: 900, durations: [40, 42])
        let clock = try NativeFragmentTiming(fragment: valid)
        #expect(clock.decodeTime == 900 && clock.duration == 82 && clock.sampleCount == 2)
        #expect(clock.minimumSampleDuration == 40)
        for count in 0..<valid.count {
            #expect(throws: NativeFragmentTiming.Failure.self) { try NativeFragmentTiming(fragment: Data(valid.prefix(count))) }
        }
        let moof = Data(valid.dropLast(8))
        #expect(throws: NativeFragmentTiming.Failure.self) { try NativeFragmentTiming(fragment: moof + valid) }
        #expect(throws: NativeFragmentTiming.Failure.self) { try NativeFragmentTiming(fragment: fragment(start: UInt64.max, durations: [40])) }
        #expect(throws: NativeFragmentTiming.Failure.self) { try NativeFragmentTiming(fragment: fragment(start: 0, durations: [0])) }
    }

    @Test func dataSlicesDoNotChangeRelativeBoxOffsets() throws {
        let valid = fragment(start: 100, durations: [21])
        let padded = Data([0, 1, 2]) + valid
        let slice = padded.dropFirst(3)
        #expect(try NativeFragmentTiming(fragment: slice).decodeTime == 100)
    }

    private func fragment(start: UInt64, durations: [UInt32]) -> Data {
        func integer(_ value: UInt64, width: Int = 4) -> Data {
            Data((0..<width).map { UInt8((value >> ((width - $0 - 1) * 8)) & 255) })
        }
        func box(_ type: String, _ content: Data) -> Data { integer(UInt64(content.count + 8)) + Data(type.utf8) + content }
        let header = box("tfhd", integer(0) + integer(1))
        let clock = box("tfdt", integer(0x0100_0000) + integer(start, width: 8))
        let run = box("trun", integer(0x100) + integer(UInt64(durations.count)) + durations.reduce(Data(), { $0 + integer(UInt64($1)) }))
        return box("moof", box("traf", header + clock + run)) + box("mdat", Data())
    }
}
