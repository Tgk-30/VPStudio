import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Bounded native fragmented MP4 writer")
struct NativeFragmentMuxerTests {
    @Test func emitsAnInitializationAndIncrementalFragmentsWithoutChangingCallerPackets() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            #expect(try boxes(muxer.initialization) == ["ftyp", "moov"])
            try withPacket(time: 0) { packet in
                try muxer.append(packet)
                #expect(packet.pointee.pts == 0 && packet.pointee.dts == 0 && packet.pointee.stream_index == 7)
            }
            #expect(try boxes(muxer.finishFragment()) == ["moof", "mdat"])
            #expect(try muxer.finishFragment().isEmpty)
            try withPacket(time: 1_024) { try muxer.append($0) }
            #expect(try boxes(muxer.finish()) == ["moof", "mdat"])
            #expect(throws: NativeFragmentMuxer.Failure.finished) { try muxer.finish() }
        }
    }

    @Test func missingOrNonIncreasingDTSFailsAndCannotResumeTheWriter() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            try withPacket(time: 0) { try muxer.append($0) }
            try withPacket(time: 0) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try muxer.append(packet) }
            }
            #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try muxer.finishFragment() }
            let other = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            try withPacket(time: 0) { packet in
                packet.pointee.dts = Int64.min
                #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try other.append(packet) }
            }
        }
    }

    @Test func explicitCommonOriginSupportsNegativeSourceDecodeTimesButNotOverflow() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 1_024)
            try withPacket(time: -1_024) { try muxer.append($0) }
            #expect(!(try muxer.finish()).isEmpty)
            let overflowing = try NativeFragmentMuxer(stream: stream, timestampOffset: Int64.max)
            try withPacket(time: 1) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try overflowing.append(packet) }
            }
        }
    }

    @Test func unsupportedAudioAndSubtitlesAreNotSilentlyDroppedOrTranscoded() throws {
        try withAudioTrack { stream in
            for codec in [AV_CODEC_ID_DTS, AV_CODEC_ID_SUBRIP, AV_CODEC_ID_OPUS] {
                stream.pointee.codecpar.pointee.codec_id = codec
                #expect(throws: NativeFragmentMuxer.Failure.unsupportedTrack) { try NativeFragmentMuxer(stream: stream, timestampOffset: 0) }
            }
        }
    }

    @Test func packetAndFragmentBudgetsFailClosed() throws {
        try withAudioTrack { stream in
            let smallPacket = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, maximumPacketBytes: 4)
            try withPacket(time: 0, bytes: 8) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.packetTooLarge) { try smallPacket.append(packet) }
            }
            #expect(throws: NativeFragmentMuxer.Failure.packetTooLarge) { try smallPacket.finishFragment() }
            #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try NativeFragmentMuxer(stream: stream, timestampOffset: 0, maximumFragmentBytes: 16) }
            let smallFragment = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, maximumFragmentBytes: 2_048)
            try withPacket(time: 0, bytes: 4_096) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try smallFragment.append(packet) }
            }
            #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try smallFragment.finishFragment() }
            #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try smallFragment.finish() }
        }
    }

    @Test func unflushedSamplesAreBoundedEvenBeforeAVIOReceivesTheirPayload() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, maximumFragmentBytes: 2_048)
            for index in 0..<15 { try withPacket(time: Int64(index * 1_024)) { try muxer.append($0) } }
            try withPacket(time: 15 * 1_024) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try muxer.append(packet) }
            }
            #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try muxer.finishFragment() }
        }
    }

    @Test func flushingReleasesThePerFragmentBudget() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, maximumFragmentBytes: 2_048)
            for group in 0..<4 {
                for index in 0..<10 { try withPacket(time: Int64((group * 10 + index) * 1_024)) { try muxer.append($0) } }
                #expect(!(try muxer.finishFragment()).isEmpty)
            }
            #expect(try muxer.finish().isEmpty)
        }
    }

    @Test func metadataBudgetsFailBeforeCopyingCodecOrTrackMetadata() throws {
        try withAudioTrack { stream in
            stream.pointee.codecpar.pointee.extradata_size = 1_024 * 1_024 + 1
            #expect(throws: NativeFragmentMuxer.Failure.metadataTooLarge) { try NativeFragmentMuxer(stream: stream, timestampOffset: 0) }
            stream.pointee.codecpar.pointee.extradata_size = 2
            let oversizedTitle = String(repeating: "x", count: 1_024 * 1_024)
            #expect(av_dict_set(&stream.pointee.metadata, "title", oversizedTitle, 0) == 0)
            #expect(throws: NativeFragmentMuxer.Failure.metadataTooLarge) { try NativeFragmentMuxer(stream: stream, timestampOffset: 0) }
        }
    }

    @Test func cancellationIsTerminalBeforeAdditionalOutput() throws {
        try withAudioTrack { stream in
            #expect(throws: NativeFragmentMuxer.Failure.cancelled) { try NativeFragmentMuxer(stream: stream, timestampOffset: 0, isCancelled: { true }) }
            var cancelled = false
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, isCancelled: { cancelled })
            try withPacket(time: 0) { try muxer.append($0) }
            cancelled = true
            #expect(throws: NativeFragmentMuxer.Failure.cancelled) { try muxer.finishFragment() }
            cancelled = false
            #expect(throws: NativeFragmentMuxer.Failure.cancelled) { try muxer.finish() }
        }
    }

    @Test func rejectsPacketsFromAnotherTrackAndMissingPayloadBeforeCloning() throws {
        try withAudioTrack { stream in
            let wrongTrack = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            try withPacket(time: 0) { packet in
                packet.pointee.stream_index = 8
                #expect(throws: NativeFragmentMuxer.Failure.invalidPacket) { try wrongTrack.append(packet) }
            }
            let missingData = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            try withPacket(time: 0) { packet in
                let data = packet.pointee.data
                packet.pointee.data = nil
                defer { packet.pointee.data = data }
                #expect(throws: NativeFragmentMuxer.Failure.invalidPacket) { try missingData.append(packet) }
            }
        }
    }

    @Test func rejectsOversizedPacketSideDataBeforeCloning() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            try withPacket(time: 0) { packet in
                _ = try #require(av_packet_new_side_data(packet, AV_PKT_DATA_STRINGS_METADATA, 4))
                packet.pointee.side_data[0].size = 1_024 * 1_024 + 1
                defer { packet.pointee.side_data[0].size = 4 }
                #expect(throws: NativeFragmentMuxer.Failure.metadataTooLarge) { try muxer.append(packet) }
            }
        }
    }

    @Test func pendingBudgetIncludesRetainedPacketSideData() throws {
        try withAudioTrack { stream in
            let muxer = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, maximumFragmentBytes: 2_048)
            try withPacket(time: 0) { packet in
                let sideData = try #require(av_packet_new_side_data(packet, AV_PKT_DATA_STRINGS_METADATA, 1_024))
                sideData.initialize(repeating: 0, count: 1_024)
                try muxer.append(packet)
                packet.pointee.pts = 1_024
                packet.pointee.dts = 1_024
                #expect(throws: NativeFragmentMuxer.Failure.outputTooLarge) { try muxer.append(packet) }
            }
        }
    }

    @Test func explicitAACPrimingDoesNotRelaxTheOrdinaryNegativeTimestampPolicy() throws {
        try withAudioTrack { stream in
            stream.pointee.codecpar.pointee.initial_padding = 1_024
            let ordinary = try NativeFragmentMuxer(stream: stream, timestampOffset: 0)
            try withPacket(time: -1_024) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try ordinary.append(packet) }
            }
            let primed = try NativeFragmentMuxer(stream: stream, timestampOffset: 0, preservesAudioPriming: true)
            try withPacket(time: -1_025) { packet in
                #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try primed.append(packet) }
            }
            #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) { try primed.finish() }
        }
    }

    @Test func primingMustBeExplicitAACMetadataWithAnUnshiftedClock() throws {
        try withAudioTrack { stream in
            #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) {
                try NativeFragmentMuxer(stream: stream, timestampOffset: 0, preservesAudioPriming: true)
            }
            stream.pointee.codecpar.pointee.initial_padding = 1_024
            #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) {
                try NativeFragmentMuxer(stream: stream, timestampOffset: 1, preservesAudioPriming: true)
            }
            stream.pointee.codecpar.pointee.codec_id = AV_CODEC_ID_AC3
            #expect(throws: NativeFragmentMuxer.Failure.invalidTiming) {
                try NativeFragmentMuxer(stream: stream, timestampOffset: 0, preservesAudioPriming: true)
            }
        }
    }

    private func withAudioTrack(_ body: (UnsafeMutablePointer<AVStream>) throws -> Void) throws {
        let context = try #require(avformat_alloc_context())
        defer { avformat_free_context(context) }
        let stream = try #require(avformat_new_stream(context, nil))
        stream.pointee.index = 7
        let parameters = stream.pointee.codecpar!
        parameters.pointee.codec_type = AVMEDIA_TYPE_AUDIO
        parameters.pointee.codec_id = AV_CODEC_ID_AAC
        parameters.pointee.sample_rate = 48_000
        parameters.pointee.frame_size = 1_024
        av_channel_layout_default(&parameters.pointee.ch_layout, 2)
        parameters.pointee.extradata = av_mallocz(2 + Int(AV_INPUT_BUFFER_PADDING_SIZE))?.assumingMemoryBound(to: UInt8.self)
        parameters.pointee.extradata_size = 2
        let extraData = try #require(parameters.pointee.extradata)
        extraData[0] = 0x11
        extraData[1] = 0x90
        stream.pointee.time_base = AVRational(num: 1, den: 48_000)
        try body(stream)
    }

    private func withPacket(time: Int64, bytes: Int32 = 8, _ body: (UnsafeMutablePointer<AVPacket>) throws -> Void) throws {
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        let value = try #require(packet)
        #expect(av_new_packet(value, bytes) == 0)
        value.pointee.pts = time
        value.pointee.dts = time
        value.pointee.duration = 1_024
        value.pointee.stream_index = 7
        value.pointee.flags = AV_PKT_FLAG_KEY
        value.pointee.data.initialize(repeating: 0, count: Int(bytes))
        try body(value)
    }

    private func boxes(_ data: Data) throws -> [String] {
        let bytes = Array(data)
        var offset = 0
        var result: [String] = []
        while offset < bytes.count {
            try #require(bytes.count - offset >= 8)
            let size = bytes[offset..<offset + 4].reduce(0) { $0 * 256 + Int($1) }
            try #require(size >= 8 && size <= bytes.count - offset)
            result.append(String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self))
            offset += size
        }
        return result
    }
}
