import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// 7.1 must never reach the renderer as 8 channels: Apple Vision Pro played
/// such a stream silent while the same mix as 5.1 played. Every check here
/// inspects what the engine hands to AVSampleBufferAudioRenderer. Fixtures
/// with lossy audio are decode-only. NativeAudioFLAC71Tones holds quiet
/// (-40 dBFS) per-channel tones and is only decoded, never played.
@Suite("Native engine 7.1 audio", .serialized)
struct NativeEngineSurroundTests {
    struct Case: CustomStringConvertible, Sendable {
        let file: String; let codec: String
        var description: String { "\(file) \(codec)" }
    }

    /// TrueHD and DTS-HD MA 7.1 can't be encoded with FFmpeg; they decode to
    /// the same 8-channel frames and take the same channel-count path.
    static let sevenOne: [Case] = [
        .init(file: "NativeMedia71Silent.mkv", codec: "flac"),
        .init(file: "NativeMediaEAC371Silent.mkv", codec: "eac3"),
        .init(file: "NativeMediaPCM71Silent.mkv", codec: "pcm_s16le"),
        .init(file: "NativeMediaOpus71Silent.mkv", codec: "opus"),
    ]

    @Test(arguments: sevenOne)
    func everySevenOneSourceReachesTheRendererAsFiveOne(_ c: Case) async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(c.file)
        defer { pipeline.stop() }
        let track = try #require(opened.audioTracks.first { $0.index == opened.selectedAudio })
        #expect(track.codec == c.codec && track.channels == 8, "the source is 7.1: \(track)")
        #expect(!pipeline.usesPassthrough, "a 7.1 bed must not reach the renderer compressed as 8 channels")
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count >= 4 || pipeline.audio.level.ended })
        var buffers = 0, samples = 0
        while let sample = pipeline.audio.pop() {
            let description = try #require(CMSampleBufferGetFormatDescription(sample))
            let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
            #expect(asbd.mFormatID == kAudioFormatLinearPCM && asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0)
            #expect(asbd.mChannelsPerFrame == 6 && asbd.mBytesPerFrame == 24 && asbd.mSampleRate == 48_000)
            var size = 0
            let layout = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)).pointee
            #expect(layout.mChannelLayoutTag == kAudioChannelLayoutTag_MPEG_5_1_A, "standard 5.1 for the spatial renderer")
            #expect(CMSampleBufferGetPresentationTimeStamp(sample).isValid && CMSampleBufferDataIsReady(sample))
            buffers += 1; samples += CMSampleBufferGetNumSamples(sample)
            if buffers >= 8 { break }
        }
        #expect(buffers >= 4 && samples >= 4_096, "\(c.file): \(buffers) buffers, \(samples) samples")
    }

    @Test func fiveOneEAC3StillPassesThroughForAtmos() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaEAC3.mkv")
        defer { pipeline.stop() }
        #expect(opened.audioTracks.first { $0.index == opened.selectedAudio }?.channels == 6)
        #expect(pipeline.usesPassthrough, "JOC objects ride a 5.1 bed and need the compressed path")
    }

    /// F44: the compressed sound is named in the stream's own order, L C R Ls Rs LFE, with and without the Atmos mark.
    @Test(arguments: ["NativeMediaEAC3.mkv", "NativeSoundOnlyEndsAtmosMark.mkv"])
    func compressedFiveOneIsNamedInTheStreamsOwnOrder(_ file: String) async throws {
        let (pipeline, _) = try await NativeEngineFixtures.pipeline(file)
        defer { pipeline.stop() }
        try #require(pipeline.usesPassthrough)
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 || pipeline.audio.level.ended })
        let sample = try #require(pipeline.audio.pop())
        let description = try #require(CMSampleBufferGetFormatDescription(sample))
        #expect(CMFormatDescriptionGetMediaSubType(description) == kAudioFormatEnhancedAC3)
        var size = 0
        let layout = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)).pointee
        #expect(layout.mChannelLayoutTag == kAudioChannelLayoutTag_MPEG_5_1_C, "tag \(layout.mChannelLayoutTag >> 16)")
    }

    /// The fixture really is E-AC-3 7.1: every access unit is an independent
    /// 5.1 frame plus a dependent frame that adds the rear pair.
    @Test func theSevenOneEAC3FixtureCarriesADependentSubstream() async throws {
        let input = try await NativeEngineFixtures.input("NativeMediaEAC371Silent.mkv")
        let units = try await Task.detached {
            try input.withContext { context -> [[NativeEngineEAC3Passthrough.AccessUnit]] in
                var allocated = av_packet_alloc()
                defer { av_packet_free(&allocated) }
                let packet = try #require(allocated)
                var result: [[NativeEngineEAC3Passthrough.AccessUnit]] = []
                while result.count < 8, av_read_frame(context, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    guard context.pointee.streams[Int(packet.pointee.stream_index)]!.pointee.codecpar.pointee.codec_type
                            == AVMEDIA_TYPE_AUDIO, let data = packet.pointee.data else { continue }
                    let bytes = UnsafeBufferPointer(start: data, count: Int(packet.pointee.size))
                    result.append(NativeEngineEAC3Passthrough.accessUnits(bytes))
                    // A dependent syncframe (strmtyp 1) follows the independent one.
                    #expect(bytes[0] == 0x0B && bytes[1] == 0x77 && bytes[2] >> 6 == 0)
                    let length = (((Int(bytes[2] & 0x07) << 8) | Int(bytes[3])) + 1) * 2
                    #expect(bytes.count > length && bytes[length] == 0x0B && bytes[length + 2] >> 6 == 1)
                }
                return result
            }
        }.value
        #expect(units.count == 8)
        #expect(units.allSatisfy { $0.count == 1 && $0[0].samples == 1_536 && $0[0].length > 1_536 })
    }

    /// The fold keeps every authored channel: front, centre and LFE stay put;
    /// each rear surround is mixed into the side surround on its own side.
    @Test func foldedSevenOneKeepsEveryAuthoredChannel() async throws {
        let input = try await NativeEngineFixtures.input("NativeAudioFLAC71Tones.mkv")
        let pcm = try await Task.detached { try Self.decodeInterleaved(input) }.value
        #expect(pcm.channels == 6 && pcm.layoutTag == kAudioChannelLayoutTag_MPEG_5_1_A)
        #expect(pcm.samples.count / 6 >= 40_000)
        func power(_ channel: Int, _ frequency: Int) -> Double {
            NativeAudioTranscoderTests.power(pcm.samples, channels: 6, channel: channel, rate: 48_000, frequency: frequency)
        }
        // Source: FL 220, FR 330, FC 440, LFE 55, BL 550, BR 660, SL 770, SR 880.
        let expected: [[Int]] = [[220], [330], [440], [55], [770, 550], [880, 660]]
        let all = [220, 330, 440, 55, 550, 660, 770, 880]
        for (channel, tones) in expected.enumerated() {
            let floor = tones.map { power(channel, $0) }.min()!
            for other in all where !tones.contains(other) {
                #expect(floor > 1_000 * max(power(channel, other), 1e-12),
                        "channel \(channel) must carry \(tones) and nothing else (\(other): \(power(channel, other)) vs \(floor))")
            }
        }
        // Rears are folded in, not dropped: comparable level to the sides.
        #expect(power(4, 550) > power(4, 770) * 0.25 && power(5, 660) > power(5, 880) * 0.25)
    }

    @MainActor @Test func trackNamesStillDescribeTheSource() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaEAC371Silent.mkv")
        pipeline.stop()
        let track = try #require(opened.audioTracks.first)
        let row = VPPlaybackSession.AudioTrack(track, selected: true)
        #expect(row.name.hasSuffix("7.1"), "\(row.name)")
        let (stereoPipeline, stereo) = try await NativeEngineFixtures.pipeline("NativeMediaEAC3.mkv")
        stereoPipeline.stop()
        #expect(VPPlaybackSession.AudioTrack(try #require(stereo.audioTracks.first), selected: true).name.hasSuffix("5.1"))
    }

    /// Muted, with digital-silence fixtures: the renderer accepts the folded
    /// layout, keeps the clock moving and never reports a failure.
    /// Only the two lossless sources decode to exact zeros. Compressed
    /// E-AC-3 and Opus are covered by the decode-only tests above.
    @MainActor @Test(arguments: sevenOne.filter { $0.codec == "flac" || $0.codec == "pcm_s16le" })
    func theRendererAcceptsTheFoldedLayout(_ c: Case) async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input(c.file))
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(c.file): \(player.diagnostics)")
        let start = player.currentTime
        try await Task.sleep(for: .seconds(0.6))
        #expect(player.currentTime > start + 0.3, "\(c.file): \(player.diagnostics)")
        #expect(player.enqueuedAudioBuffers > 0 && !player.isPassingThroughAudio, "\(c.file): \(player.diagnostics)")
        #expect(player.audioRenderer.status != .failed, "\(c.file): \(String(describing: player.audioRenderer.error))")
        #expect(player.audioRenderer.isMuted)
    }

    // MARK: Static and clicks

    struct ContinuityCase: CustomStringConvertible, Sendable {
        let file: String; let rate: Double
        var description: String { file }
    }

    /// Matroska clocks count milliseconds; none of these frame lengths is a
    /// whole number of them (AAC and this FLAC 21.333 ms, HE-AAC 42.667 ms,
    /// MP3 26.122 ms, Vorbis at 44.1 kHz). The tone file covers the 7.1 fold.
    static let continuity: [ContinuityCase] = [
        .init(file: "NativeMediaSeekableAVC.mkv", rate: 48_000),
        .init(file: "NativeHEAACMovie.mkv", rate: 48_000),
        .init(file: "NativeMediaMP3Stereo44.mkv", rate: 44_100),
        .init(file: "NativeMediaVorbisStereo44.mkv", rate: 44_100),
        .init(file: "NativeAudioFLAC71Tones.mkv", rate: 48_000),
    ]

    /// Decode-only: buffers handed to the renderer abut sample for sample,
    /// keep the source rate, never exceed full scale and carry no step at a
    /// buffer boundary larger than the waveform's own steps.
    @Test(arguments: continuity)
    func decodedBuffersAreSampleContiguousAndUnclipped(_ c: ContinuityCase) async throws {
        let input = try await NativeEngineFixtures.input(c.file)
        let pcm = try await Task.detached { try Self.decodeInterleaved(input) }.value
        #expect(pcm.buffers.count > 5, "\(c.file): \(pcm.buffers.count) buffers")
        #expect(pcm.buffers.allSatisfy { $0.rate == c.rate }, "\(c.file): rates \(Set(pcm.buffers.map(\.rate)))")
        var rounded = 0
        for (previous, next) in zip(pcm.buffers, pcm.buffers.dropFirst()) {
            #expect(next.start == previous.start + Int64(previous.count),
                    "\(c.file): buffer at \(next.start) follows one ending at \(previous.start + Int64(previous.count))")
            if Double(previous.count) * 1_000 / c.rate != (Double(previous.count) * 1_000 / c.rate).rounded() { rounded += 1 }
        }
        #expect(rounded > 0, "the fixture must exercise millisecond rounding")
        let peak = pcm.samples.map(abs).max() ?? 0
        #expect(peak > 0.001 && peak <= 1, "\(c.file): peak \(peak)")
        // Largest step inside buffers versus across their boundaries.
        let channels = pcm.channels
        var inner: Float = 0, boundary: Float = 0, offset = 0
        for buffer in pcm.buffers {
            for frame in 1..<buffer.count {
                for channel in 0..<channels {
                    let index = (offset + frame) * channels + channel
                    inner = max(inner, abs(pcm.samples[index] - pcm.samples[index - channels]))
                }
            }
            if offset > 0 {
                for channel in 0..<channels {
                    let index = offset * channels + channel
                    boundary = max(boundary, abs(pcm.samples[index] - pcm.samples[index - channels]))
                }
            }
            offset += buffer.count
        }
        #expect(boundary <= inner * 1.5 + 1e-4, "\(c.file): boundary step \(boundary), inner step \(inner)")
    }

    /// Every channel of a 7.1 bed at full scale: once sides and rears share
    /// output channels, the fold must scale down rather than clip.
    /// (Decode-only fixture with audible tones; never route it to a player.)
    @Test func aFullScaleSevenOneFoldDoesNotClip() async throws {
        let input = try await NativeEngineFixtures.input("NativeAudioFLAC71FullScale.mkv")
        let pcm = try await Task.detached { try Self.decodeInterleaved(input) }.value
        #expect(pcm.channels == 6)
        let peak = pcm.samples.map(abs).max() ?? 0
        #expect(peak > 0.3 && peak <= 1.0001, "peak \(peak)")
    }

    /// Continuity absorbs the container's millisecond rounding (under 1 ms),
    /// not real gaps: a 10 ms hole must stay a hole, or the stream would sit
    /// 10 ms early for the rest of the title.
    @Test func aRealTenMillisecondGapIsKept() async throws {
        let input = try await NativeEngineFixtures.input("NativeAudioGap10msSilent.mkv")
        let pcm = try await Task.detached { try Self.decodeInterleaved(input) }.value
        let joins = zip(pcm.buffers, pcm.buffers.dropFirst()).map { $1.start - ($0.start + Int64($0.count)) }
        let gaps = joins.filter { $0 != 0 }
        #expect(gaps.count == 1, "joins off: \(gaps)")
        // 10.7 ms at 48 kHz, give or take the 1 ms rounding.
        #expect(gaps.allSatisfy { (450...560).contains($0) }, "gap samples \(gaps)")
    }

    // MARK: Buffer length

    struct MergeCase: CustomStringConvertible, Sendable {
        let file: String
        var description: String { file }
    }

    /// DTS frames last 10.7 ms and TrueHD frames 0.83 ms; AC-3 and AAC are
    /// the ordinary 32 ms and 21 ms.
    static let merged: [MergeCase] = [
        .init(file: "NativeAudioDTS.mkv"),
        .init(file: "NativeAudioTrueHD.mkv"),
        .init(file: "NativeMediaAC3.mkv"),
        .init(file: "NativeMediaSeekableAVC.mkv"),
    ]

    /// The renderer is never handed a codec's own tiny frames one by one
    /// (static on the headset for DTS and TrueHD titles): every buffer but
    /// the last is at least `minimumBufferSeconds` long, they abut, and
    /// together they hold exactly the samples the codec decoded.
    @Test(arguments: merged)
    func codecFramesAreMergedIntoLongerBuffers(_ c: MergeCase) async throws {
        let input = try await NativeEngineFixtures.input(c.file)
        let reference = try await NativeEngineFixtures.input(c.file)
        let pcm = try await Task.detached { try Self.decodeInterleaved(input) }.value
        let codec = try await Task.detached { try Self.codecFrames(reference) }.value
        let rate = try #require(pcm.buffers.first?.rate)
        let minimum = Int(NativeEngineAudioDecoder.minimumBufferSeconds * rate)
        let whole = pcm.buffers.dropLast()
        #expect(whole.count >= 3, "\(c.file): \(pcm.buffers.count) buffers")
        #expect(whole.allSatisfy { $0.count >= minimum && $0.count < minimum + codec.longest },
                "\(c.file): lengths \(Set(whole.map(\.count)).sorted()), codec frame \(codec.longest)")
        for (previous, next) in zip(pcm.buffers, pcm.buffers.dropFirst()) {
            #expect(next.start == previous.start + Int64(previous.count), "\(c.file): buffer at \(next.start)")
        }
        #expect(pcm.buffers.reduce(0) { $0 + $1.count } == codec.total, "\(c.file)")
        #expect(pcm.samples.count == codec.total * pcm.channels, "\(c.file)")
    }

    /// A seek throws away the part-built buffer: sound from before it must
    /// not be joined to sound from after it.
    @Test func aSeekDropsThePartBuiltBuffer() async throws {
        let input = try await NativeEngineFixtures.input("NativeAudioDTS.mkv")
        let starts: [Int64] = try await Task.detached {
            try input.withContext { context in
                let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                    .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
                let decoder = try NativeEngineAudioDecoder(stream: stream)
                var allocated = av_packet_alloc()
                defer { av_packet_free(&allocated) }
                let packet = try #require(allocated)
                var fed = 0, starts: [Int64] = []
                while av_read_frame(context, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    guard packet.pointee.stream_index == stream.pointee.index else { continue }
                    let buffers = try decoder.decode(packet)
                    fed += 1
                    // Three 10.7 ms frames are waiting, well short of a buffer.
                    if fed == 3 {
                        try #require(buffers.isEmpty)
                        decoder.flush()
                        continue
                    }
                    starts += buffers.map { CMSampleBufferGetPresentationTimeStamp($0).value }
                    if !starts.isEmpty { break }
                }
                return starts
            }
        }.value
        // The first buffer after the flush starts at the fourth frame, not at 0.
        let first = try #require(starts.first)
        #expect(first >= 3 * 512, "first buffer starts at sample \(first)")
    }

    /// The codec's own frames, decoded without the engine.
    private static func codecFrames(_ input: NativeMediaInput) throws -> (total: Int, longest: Int) {
        try input.withContext { context in
            let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
            let codec = try #require(avcodec_find_decoder(stream.pointee.codecpar.pointee.codec_id))
            var codecContext = avcodec_alloc_context3(codec)
            defer { avcodec_free_context(&codecContext) }
            try #require(avcodec_parameters_to_context(codecContext, stream.pointee.codecpar) >= 0)
            codecContext?.pointee.pkt_timebase = stream.pointee.time_base
            codecContext?.pointee.request_sample_fmt = AV_SAMPLE_FMT_FLTP
            try #require(avcodec_open2(codecContext, codec, nil) >= 0)
            var frame = av_frame_alloc()
            defer { av_frame_free(&frame) }
            var allocated = av_packet_alloc()
            defer { av_packet_free(&allocated) }
            let packet = try #require(allocated)
            var total = 0, longest = 0
            func drain() {
                while avcodec_receive_frame(codecContext, frame) >= 0, let decoded = frame {
                    total += Int(decoded.pointee.nb_samples)
                    longest = max(longest, Int(decoded.pointee.nb_samples))
                    av_frame_unref(frame)
                }
            }
            while av_read_frame(context, packet) >= 0 {
                defer { av_packet_unref(packet) }
                guard packet.pointee.stream_index == stream.pointee.index else { continue }
                if avcodec_send_packet(codecContext, packet) >= 0 { drain() }
            }
            _ = avcodec_send_packet(codecContext, nil)
            drain()
            return (total, longest)
        }
    }

    private struct Buffer: Sendable { let start: Int64; let count: Int; let rate: Double }
    private struct PCM: Sendable { let channels: Int; let layoutTag: AudioChannelLayoutTag; let samples: [Float]; let buffers: [Buffer] }

    private static func decodeInterleaved(_ input: NativeMediaInput) throws -> PCM {
        try input.withContext { context in
            let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
            let decoder = try NativeEngineAudioDecoder(stream: stream)
            var allocated = av_packet_alloc()
            defer { av_packet_free(&allocated) }
            let packet = try #require(allocated)
            var samples: [Float] = [], channels = 0, layoutTag: AudioChannelLayoutTag = 0, timeline: [Buffer] = []
            func take(_ buffers: [CMSampleBuffer]) throws {
                for buffer in buffers {
                    let description = try #require(CMSampleBufferGetFormatDescription(buffer))
                    let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
                    channels = Int(asbd.mChannelsPerFrame)
                    let time = CMSampleBufferGetPresentationTimeStamp(buffer)
                    let start = CMTimeConvertScale(time, timescale: CMTimeScale(asbd.mSampleRate), method: .roundHalfAwayFromZero)
                    try #require(start.isNumeric && start == time, "presentation times must be whole samples")
                    timeline.append(Buffer(start: start.value, count: CMSampleBufferGetNumSamples(buffer), rate: asbd.mSampleRate))
                    var size = 0
                    layoutTag = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)).pointee.mChannelLayoutTag
                    let block = try #require(CMSampleBufferGetDataBuffer(buffer))
                    let length = CMBlockBufferGetDataLength(block)
                    var chunk = [Float](repeating: 0, count: length / 4)
                    let status = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                    try #require(status == noErr)
                    samples += chunk
                }
            }
            while av_read_frame(context, packet) >= 0 {
                defer { av_packet_unref(packet) }
                guard packet.pointee.stream_index == stream.pointee.index else { continue }
                try take(try decoder.decode(packet))
            }
            try take(try decoder.decode(nil))
            return PCM(channels: channels, layoutTag: layoutTag, samples: samples, buffers: timeline)
        }
    }
}
