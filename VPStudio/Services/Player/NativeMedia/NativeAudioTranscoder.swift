import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswresample

/// One worker-owned audio rendition. Packets retain a source-global sample
/// clock; no video, network access or growing movie buffer.
///
/// Up to 5.1 every authored channel is kept. Wider beds (6.1, 7.1: TrueHD,
/// DTS-HD MA, FLAC, PCM, Opus, ALAC) are folded to standard AAC 5.1. Apple
/// Vision Pro played 8-channel sound silent while the same mix as 6 channels
/// played, and AAC's 8-channel configuration also names different speakers.
final class NativeAudioTranscoder {
    enum Failure: Error, Equatable {
        case unsupported, invalidTiming, bufferLimit, invalidExecutor, cancelled, finished, downstream
        case ffmpeg(Int32)
    }

    /// Most channels an output rendition carries.
    static let maximumChannels: Int32 = 6
    let sampleRate: Int32
    /// Delivered (AAC) channels, at most `maximumChannels`.
    let channels: Int32
    /// Authored channels, before any fold to 5.1.
    let sourceChannels: Int32
    let frameSize: Int32
    let encoderDelay: Int32
    let outputStream: UnsafeMutablePointer<AVStream>
    private(set) var maximumObservedBufferedSamples: Int32 = 0
    private(set) var decodedSamples: Int64 = 0
    private(set) var encodedPackets = 0

    private var decoder: UnsafeMutablePointer<AVCodecContext>?
    private var encoder: UnsafeMutablePointer<AVCodecContext>?
    private var format: UnsafeMutablePointer<AVFormatContext>?
    private var decoded: UnsafeMutablePointer<AVFrame>?
    private var converted: UnsafeMutablePointer<AVFrame>?
    private var encoding: UnsafeMutablePointer<AVFrame>?
    private var packet: UnsafeMutablePointer<AVPacket>?
    private var resampler: OpaquePointer?
    private var fifo: OpaquePointer?
    private let inputTimeBase: AVRational
    private let decodedTimeBase: AVRational
    private var sourceClock: NativeAudioSourceClock?
    private var leadingSilenceSamples: Int32 = 0
    private var hasTrueHDRestart = false
    private var vorbisClock: NativeVorbisPacketClock?
    private var pendingVorbisPackets: [UnsafeMutablePointer<AVPacket>] = []
    private var pendingVorbisBytes = 0
    private var needsVorbisPreroll = true
    var sourceClockAnchor: NativeAudioSourceClock.Anchor? { sourceClock?.anchor ?? vorbisClock?.anchor }
    var requiresTrackEnd: Bool { sourceClock?.layerIITailSeen == true || sourceClock?.alacTailSeen == true }
    private let streamIndex: Int32
    private let maximumBufferedSamples: Int32
    private let isCancelled: () -> Bool
    private var inputRate: Int32?
    private var inputFormat: Int32?
    private var nextSampleTime: Int64?
    private var expectedInputTime: Double?
    private var terminal: Failure?
    private var isFinished = false

    init(stream: UnsafePointer<AVStream>, outputSampleRate: Int32? = nil,
         maximumBufferedSamples: Int32 = 4_096, alignsToSourceSampleGrid: Bool = false,
         sourceClockAnchor: NativeAudioSourceClock.Anchor? = nil, classicAVI: Bool = false,
         isCancelled: @escaping () -> Bool = { false }) throws {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        let source = stream.pointee
        guard let parameters = source.codecpar, parameters.pointee.codec_type == AVMEDIA_TYPE_AUDIO,
              source.time_base.num > 0, source.time_base.den > 0, source.index >= 0,
              parameters.pointee.extradata_size >= 0, parameters.pointee.extradata_size <= 4 * 1_024 * 1_024,
              (1...8).contains(parameters.pointee.ch_layout.nb_channels),
              (8_000...192_000).contains(parameters.pointee.sample_rate),
              let inputCodec = avcodec_find_decoder(parameters.pointee.codec_id),
              let outputCodec = avcodec_find_encoder(AV_CODEC_ID_AAC) else { throw Failure.unsupported }
        try Self.validateMetadata(source)
        let rate = outputSampleRate ?? parameters.pointee.sample_rate
        guard [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 64_000, 88_200, 96_000].contains(rate),
              maximumBufferedSamples >= 1_024, maximumBufferedSamples <= 65_536 else { throw Failure.bufferLimit }
        guard !isCancelled() else { throw Failure.cancelled }
        let pcm = NativePCMSourceFormat.format(for: parameters.pointee.codec_id)
        let clock: NativeAudioSourceClock?
        var vorbis: NativeVorbisPacketClock?
        if alignsToSourceSampleGrid {
            let kind: NativeAudioSourceClock.Kind
            switch parameters.pointee.codec_id {
            case AV_CODEC_ID_DTS: kind = .dts
            case AV_CODEC_ID_TRUEHD: kind = .trueHD
            case AV_CODEC_ID_FLAC: kind = .flac
            case AV_CODEC_ID_ALAC:
                guard parameters.pointee.initial_padding == 0, parameters.pointee.trailing_padding == 0,
                      parameters.pointee.seek_preroll == 0,
                      Int(parameters.pointee.extradata_size) == NativeALACConfiguration.demuxCookieLength else { throw Failure.unsupported }
                kind = .alac
            case AV_CODEC_ID_OPUS: kind = .opus
            case AV_CODEC_ID_VORBIS: kind = .vorbis
            case AV_CODEC_ID_MP1, AV_CODEC_ID_MP2, AV_CODEC_ID_MP3:
                guard parameters.pointee.trailing_padding == 0,
                      parameters.pointee.seek_preroll == 0 else { throw Failure.unsupported }
                kind = switch parameters.pointee.codec_id {
                case AV_CODEC_ID_MP1: .mp1
                case AV_CODEC_ID_MP2: .mp2
                default: .mp3
                }
                guard kind == .mp2 || parameters.pointee.initial_padding == 0 else { throw Failure.unsupported }
            default:
                guard let pcm else { throw Failure.unsupported }
                kind = pcm.kind
            }
            var bytes = parameters.pointee.extradata.map { Data(bytes: $0, count: Int(parameters.pointee.extradata_size)) } ?? Data()
            let tolerance: Int64
            if classicAVI, kind == .mp3 {
                // The verified AVI tick is exactly one coded MP3 frame, not
                // coarse timestamp noise. Its WAVE extension is not codec
                // private data for the MPEG sample clock.
                guard parameters.pointee.codec_tag == 0x55, bytes.count == 12,
                      NativeMPEGAudioSourceFormat.layerIII.samplesPerFrame(at: parameters.pointee.sample_rate)
                        == NativeMPEGAudioSourceFormat.fullFrameSamples,
                      Int64(source.time_base.num) * Int64(parameters.pointee.sample_rate)
                        == Int64(source.time_base.den) * Int64(NativeMPEGAudioSourceFormat.fullFrameSamples)
                else { throw Failure.unsupported }
                bytes = Data()
                tolerance = 1
            } else {
                tolerance = av_rescale_q_rnd(1, source.time_base, AVRational(num: 1, den: parameters.pointee.sample_rate), AV_ROUND_UP) + 1
            }
            var correction: Int64 = 0
            let mpegDelay = kind == .mp2 ? parameters.pointee.initial_padding : 0
            if kind == .alac {
                let header = try NativeALACConfiguration(bytes)
                guard header.channels == parameters.pointee.ch_layout.nb_channels,
                      parameters.pointee.bits_per_raw_sample == 0
                        || parameters.pointee.bits_per_raw_sample == header.bitDepth else { throw Failure.unsupported }
            }
            if kind == .opus {
                let header = try NativeOpusConfiguration(bytes)
                guard parameters.pointee.sample_rate == 48_000, header.channels == parameters.pointee.ch_layout.nb_channels,
                      header.preSkip == parameters.pointee.initial_padding,
                      (0...96_000).contains(parameters.pointee.seek_preroll) else { throw Failure.unsupported }
                let base = AVRational(num: 1, den: 48_000)
                let coarse = av_rescale_q(Int64(header.preSkip), base, source.time_base)
                correction = av_rescale_q(coarse, source.time_base, base) - Int64(header.preSkip)
            } else if mpegDelay != 0 {
                guard (1..<NativeMPEGAudioSourceFormat.fullFrameSamples).contains(mpegDelay) else { throw Failure.unsupported }
                let base = AVRational(num: 1, den: parameters.pointee.sample_rate)
                let coarse = av_rescale_q(Int64(mpegDelay), base, source.time_base)
                correction = av_rescale_q(coarse, source.time_base, base) - Int64(mpegDelay)
            }
            do {
                if kind == .vorbis {
                    vorbis = try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: parameters.pointee.sample_rate,
                        channels: parameters.pointee.ch_layout.nb_channels, timestampTolerance: tolerance, anchor: sourceClockAnchor)
                    guard parameters.pointee.initial_padding == vorbis?.initialPadding,
                          parameters.pointee.seek_preroll == 0 else { throw Failure.unsupported }
                    clock = nil
                } else {
                    clock = try NativeAudioSourceClock(kind: kind, sampleRate: parameters.pointee.sample_rate,
                        timestampTolerance: tolerance, codecPrivate: bytes, anchor: sourceClockAnchor,
                        initialPacketCorrection: correction, pcmBytesPerFrame: try pcm?.frameBytes(for: parameters.pointee),
                        mpegAudioChannels: kind.mpegAudio != nil ? parameters.pointee.ch_layout.nb_channels : nil,
                        mpegDelaySamples: mpegDelay)
                }
            }
            catch { throw Failure.unsupported }
        } else {
            guard sourceClockAnchor == nil else { throw Failure.unsupported }
            clock = nil
        }
        let decodedBase = clock == nil && vorbis == nil ? source.time_base : AVRational(num: 1, den: parameters.pointee.sample_rate)
        var input = avcodec_alloc_context3(inputCodec), output = avcodec_alloc_context3(outputCodec)
        var container = avformat_alloc_context()
        var inputFrame = av_frame_alloc(), convertedFrame = av_frame_alloc(), outputFrame = av_frame_alloc()
        var codedPacket = av_packet_alloc()
        var succeeded = false
        defer {
            if !succeeded {
                avcodec_free_context(&input); avcodec_free_context(&output)
                avformat_free_context(container)
                av_frame_free(&inputFrame); av_frame_free(&convertedFrame); av_frame_free(&outputFrame)
                av_packet_free(&codedPacket)
            }
        }
        guard let input, let output, let container, let inputFrame, let convertedFrame, let outputFrame, let codedPacket else {
            throw Failure.ffmpeg(-Int32(ENOMEM))
        }
        try Self.check(avcodec_parameters_to_context(input, parameters))
        if alignsToSourceSampleGrid, pcm != nil, input.pointee.ch_layout.order == AV_CHANNEL_ORDER_UNSPEC {
            // Matroska PCM can declare a channel count without speaker labels.
            // Canonical mono/stereo keep the interleave order. Do not assign
            // invented speaker positions to an unlabeled surround track.
            let count = input.pointee.ch_layout.nb_channels
            guard (1...2).contains(count) else { throw Failure.unsupported }
            av_channel_layout_uninit(&input.pointee.ch_layout)
            av_channel_layout_default(&input.pointee.ch_layout, count)
        }
        input.pointee.pkt_timebase = decodedBase
        try Self.check(avcodec_open2(input, inputCodec, nil))
        guard av_channel_layout_check(&input.pointee.ch_layout) == 1 else { throw Failure.unsupported }
        output.pointee.sample_fmt = AV_SAMPLE_FMT_FLTP
        output.pointee.sample_rate = rate
        output.pointee.time_base = AVRational(num: 1, den: rate)
        output.pointee.profile = FF_PROFILE_AAC_LOW
        output.pointee.bit_rate = input.pointee.ch_layout.nb_channels == 1 ? 192_000
            : input.pointee.ch_layout.nb_channels == 2 ? 320_000 : 768_000
        output.pointee.flags |= AV_CODEC_FLAG_GLOBAL_HEADER
        try Self.check(av_channel_layout_copy(&output.pointee.ch_layout, &input.pointee.ch_layout))
        if input.pointee.ch_layout.nb_channels > Self.maximumChannels {
            // Fold 6.1/7.1 into AAC's standard 5.1. The resampler's downmix
            // matrix mixes side and rear surrounds into the surround pair.
            av_channel_layout_uninit(&output.pointee.ch_layout)
            try Self.check(av_channel_layout_from_string(&output.pointee.ch_layout, "5.1"))
        } else if input.pointee.ch_layout.nb_channels == 6 {
            var side = AVChannelLayout(), standard = AVChannelLayout()
            defer { av_channel_layout_uninit(&side); av_channel_layout_uninit(&standard) }
            try Self.check(av_channel_layout_from_string(&side, "5.1(side)"))
            try Self.check(av_channel_layout_from_string(&standard, "5.1"))
            if av_channel_layout_compare(&input.pointee.ch_layout, &side) == 0 {
                // AAC's standard six-channel configuration names the surround
                // pair differently. Preserve every sample with an identity
                // matrix, rather than emit a PCE rejected by native playback.
                av_channel_layout_uninit(&output.pointee.ch_layout)
                try Self.check(av_channel_layout_copy(&output.pointee.ch_layout, &standard))
            }
        }
        try Self.check(avcodec_open2(output, outputCodec, nil))
        guard output.pointee.frame_size > 0, output.pointee.frame_size <= maximumBufferedSamples,
              let stream = avformat_new_stream(container, nil) else { throw Failure.bufferLimit }
        stream.pointee.index = source.index
        stream.pointee.time_base = output.pointee.time_base
        stream.pointee.disposition = source.disposition
        try Self.check(av_dict_copy(&stream.pointee.metadata, source.metadata, 0))
        try Self.check(avcodec_parameters_from_context(stream.pointee.codecpar, output))
        guard let configuration = stream.pointee.codecpar.pointee.extradata,
              stream.pointee.codecpar.pointee.extradata_size >= 2,
              configuration[0] >> 3 == 2, (configuration[1] >> 3) & 15 != 0 else { throw Failure.unsupported }
        guard let queue = av_audio_fifo_alloc(AV_SAMPLE_FMT_FLTP, output.pointee.ch_layout.nb_channels, maximumBufferedSamples) else {
            throw Failure.ffmpeg(-Int32(ENOMEM))
        }
        decoder = input; encoder = output; format = container
        decoded = inputFrame; converted = convertedFrame; encoding = outputFrame; packet = codedPacket; fifo = queue
        sampleRate = rate; channels = output.pointee.ch_layout.nb_channels; sourceChannels = input.pointee.ch_layout.nb_channels
        frameSize = output.pointee.frame_size; encoderDelay = output.pointee.initial_padding
        outputStream = stream; inputTimeBase = source.time_base; decodedTimeBase = decodedBase; sourceClock = clock; streamIndex = source.index
        vorbisClock = vorbis
        self.maximumBufferedSamples = maximumBufferedSamples; self.isCancelled = isCancelled
        succeeded = true
    }

    deinit {
        clearPendingVorbisPackets()
        avcodec_free_context(&decoder); avcodec_free_context(&encoder)
        av_frame_free(&decoded); av_frame_free(&converted); av_frame_free(&encoding); av_packet_free(&packet)
        swr_free(&resampler); av_audio_fifo_free(fifo); avformat_free_context(format)
    }

    /// The sink borrows each encoded packet only for the synchronous call.
    func append(_ input: UnsafePointer<AVPacket>, sink: (UnsafeMutablePointer<AVPacket>) throws -> Void) throws {
        try transact {
            guard input.pointee.stream_index == streamIndex, input.pointee.size > 0,
                  input.pointee.size <= 16 * 1_024 * 1_024, input.pointee.data != nil else { throw Failure.bufferLimit }
            if let vorbisClock {
                guard input.pointee.pts != Int64.min, pendingVorbisPackets.count < 32,
                      Int(input.pointee.size) <= 1_024 * 1_024 - pendingVorbisBytes,
                      let cloned = av_packet_clone(input) else { throw Failure.bufferLimit }
                pendingVorbisPackets.append(cloned); pendingVorbisBytes += Int(input.pointee.size)
                let approximate = av_rescale_q(input.pointee.pts, inputTimeBase, decodedTimeBase)
                guard let timings = try vorbisClock.accept(input.pointee.data!, count: input.pointee.size, approximateSample: approximate) else { return }
                guard timings.count == pendingVorbisPackets.count else { throw Failure.invalidTiming }
                defer { clearPendingVorbisPackets() }
                for (packet, timing) in zip(pendingVorbisPackets, timings) {
                    try checkCancellation()
                    packet.pointee.pts = timing.sample; packet.pointee.dts = timing.sample
                    packet.pointee.duration = timing.duration; packet.pointee.time_base = decodedTimeBase
                    let before = decodedSamples
                    try decode(UnsafePointer(packet), sink: sink)
                    if needsVorbisPreroll {
                        guard decodedSamples == before else { throw Failure.invalidTiming }
                        needsVorbisPreroll = false
                    }
                }
                return
            }
            var copy: UnsafeMutablePointer<AVPacket>?
            defer { av_packet_free(&copy) }
            let source: UnsafePointer<AVPacket>
            if sourceClock != nil {
                guard input.pointee.pts != Int64.min, let cloned = av_packet_clone(input) else { throw Failure.invalidTiming }
                copy = cloned
                let approximate = av_rescale_q(input.pointee.pts, inputTimeBase, decodedTimeBase)
                let prefix = Data(bytes: input.pointee.data!, count: min(16, Int(input.pointee.size)))
                if decoder?.pointee.codec_id == AV_CODEC_ID_TRUEHD, !hasTrueHDRestart {
                    guard prefix.count >= 8, Array(prefix[4..<8]) == [248, 114, 111, 186] else { return }
                    hasTrueHDRestart = true
                }
                do { cloned.pointee.pts = try sourceClock!.sampleTime(prefix: prefix, packetBytes: Int(input.pointee.size), approximateSample: approximate) }
                catch { throw Failure.invalidTiming }
                cloned.pointee.dts = cloned.pointee.pts
                cloned.pointee.duration = av_rescale_q(input.pointee.duration, inputTimeBase, decodedTimeBase)
                if decoder?.pointee.codec_id == AV_CODEC_ID_OPUS {
                    cloned.pointee.duration = try NativeOpusConfiguration.packetSamples(prefix: prefix, packetBytes: Int(input.pointee.size))
                } else if let codec = decoder?.pointee.codec_id, NativeMPEGAudioSourceFormat(codec: codec) != nil {
                    guard let frameSamples = sourceClock?.anchor?.frameSamples else { throw Failure.invalidTiming }
                    cloned.pointee.duration = Int64(frameSamples)
                    if codec == AV_CODEC_ID_MP1 {
                        var size = 0
                        guard av_packet_get_side_data(input, AV_PKT_DATA_SKIP_SAMPLES, &size) == nil else {
                            throw Failure.invalidTiming
                        }
                    }
                    if codec == AV_CODEC_ID_MP2 {
                        var size = 0, leading: UInt32 = 0, trailing: UInt32 = 0
                        if let trim = av_packet_get_side_data(input, AV_PKT_DATA_SKIP_SAMPLES, &size) {
                            guard size == 10, trim[8] == 0, trim[9] == 0 else { throw Failure.invalidTiming }
                            let bytes = UnsafeRawPointer(trim)
                            leading = UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self))
                            trailing = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                        } else if let count = sourceClock?.layerIILeadingSamples(at: cloned.pointee.pts), count > 0 {
                            // Some Matroska demuxers set initial_padding but
                            // omit packet trim. Supply the validated track delay
                            // only at the original sample anchor, not a cold seek.
                            guard let trim = av_packet_new_side_data(cloned, AV_PKT_DATA_SKIP_SAMPLES, 10) else {
                                throw Failure.ffmpeg(-Int32(ENOMEM))
                            }
                            trim.initialize(repeating: 0, count: 10)
                            UnsafeMutableRawPointer(trim).storeBytes(of: count.littleEndian, as: UInt32.self)
                            leading = count
                        }
                        do { try sourceClock?.registerLayerIIFrame(at: cloned.pointee.pts, leading: leading, trailing: trailing) }
                        catch { throw Failure.invalidTiming }
                    }
                } else if let pcmSamples = sourceClock?.pcmPacketSamples {
                    if let decoder, let pcm = NativePCMSourceFormat.format(for: decoder.pointee.codec_id) {
                        let samples = UnsafeRawBufferPointer(start: input.pointee.data, count: Int(input.pointee.size))
                        do { try pcm.validateFloatSamples(samples) }
                        catch { throw Failure.unsupported }
                    }
                    cloned.pointee.duration = Int64(pcmSamples)
                } else if let alacSamples = sourceClock?.alacPacketSamples {
                    guard input.pointee.side_data_elems == 0 else { throw Failure.invalidTiming }
                    cloned.pointee.duration = Int64(alacSamples)
                }
                cloned.pointee.time_base = decodedTimeBase
                source = UnsafePointer(cloned)
            } else { source = input }
            try decode(source, sink: sink)
        }
    }

    func finish(sink: (UnsafeMutablePointer<AVPacket>) throws -> Void) throws {
        try transact {
            guard pendingVorbisPackets.isEmpty else { throw Failure.invalidTiming }
            try Self.check(avcodec_send_packet(decoder, nil))
            try receiveFrames(sink: sink, draining: true)
            guard decodedSamples > 0, sourceClock?.hasPendingVerifiedFrame != true else { throw Failure.invalidTiming }
            if resampler != nil {
                for _ in 0..<128 {
                    let count = try resample(nil)
                    if count == 0 { break }
                    try enqueue(count, sink: sink)
                }
                guard swr_get_delay(resampler, Int64(sampleRate)) <= 32 else { throw Failure.bufferLimit }
            }
            if av_audio_fifo_size(fifo) > 0 { try encodeFrame(av_audio_fifo_size(fifo), sink: sink) }
            try Self.check(avcodec_send_frame(encoder, nil))
            try receivePackets(sink: sink, draining: true)
            isFinished = true
        }
    }

    private func decode(_ source: UnsafePointer<AVPacket>, sink: (UnsafeMutablePointer<AVPacket>) throws -> Void) throws {
        var result = avcodec_send_packet(decoder, source)
        if result == -Int32(EAGAIN) {
            try receiveFrames(sink: sink)
            result = avcodec_send_packet(decoder, source)
        }
        try Self.check(result)
        try receiveFrames(sink: sink)
    }

    private func clearPendingVorbisPackets() {
        for packet in pendingVorbisPackets { var value: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&value) }
        pendingVorbisPackets.removeAll(); pendingVorbisBytes = 0
    }

    private func transact(_ operation: () throws -> Void) throws {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        if let terminal { throw terminal }
        guard !isFinished else { throw Failure.finished }
        do { try checkCancellation(); try operation(); try checkCancellation() }
        catch {
            let failure = isCancelled() ? Failure.cancelled : (error as? Failure ?? .downstream)
            terminal = failure
            clearPendingVorbisPackets()
            throw failure
        }
    }

    private func receiveFrames(sink: (UnsafeMutablePointer<AVPacket>) throws -> Void, draining: Bool = false) throws {
        while true {
            try checkCancellation()
            let result = avcodec_receive_frame(decoder, decoded)
            if result == -541_478_725 { return }
            if result == -Int32(EAGAIN), !draining { return }
            try Self.check(result)
            defer { av_frame_unref(decoded) }
            guard let decoded, decoded.pointee.nb_samples > 0, decoded.pointee.nb_samples <= 65_536,
                  (8_000...192_000).contains(decoded.pointee.sample_rate),
                  av_channel_layout_compare(&decoded.pointee.ch_layout, &decoder!.pointee.ch_layout) == 0 else { throw Failure.unsupported }
            let timestamp = decoded.pointee.best_effort_timestamp
            guard timestamp != Int64.min else { throw Failure.invalidTiming }
            if sourceClock != nil || vorbisClock != nil {
                guard decoded.pointee.sample_rate == decodedTimeBase.den else { throw Failure.unsupported }
                do { try sourceClock?.observe(frameSamples: decoded.pointee.nb_samples, sampleTime: timestamp) }
                catch { throw Failure.invalidTiming }
            }
            let seconds = Double(timestamp) * Double(decodedTimeBase.num) / Double(decodedTimeBase.den)
            if let expectedInputTime, abs(seconds - expectedInputTime) > (sourceClock == nil && vorbisClock == nil ? 0.005 : 0.5 / Double(decoded.pointee.sample_rate)) { throw Failure.invalidTiming }
            expectedInputTime = (expectedInputTime ?? seconds) + Double(decoded.pointee.nb_samples) / Double(decoded.pointee.sample_rate)
            if nextSampleTime == nil {
                let time = av_rescale_q(timestamp, decodedTimeBase, AVRational(num: 1, den: sampleRate))
                guard time != Int64.min, time > Int64.min / 4, time < Int64.max / 4 else { throw Failure.invalidTiming }
                if sourceClock != nil || vorbisClock != nil {
                    let size = Int64(frameSize), remainder = (time % size + size) % size
                    nextSampleTime = time - remainder
                    leadingSilenceSamples = Int32(remainder)
                } else { nextSampleTime = time }
            }
            decodedSamples += Int64(decoded.pointee.nb_samples)
            let count = try resample(decoded)
            if leadingSilenceSamples > 0 {
                let prefix = leadingSilenceSamples
                var zeros = [Float](repeating: 0, count: Int(channels * prefix))
                let written = zeros.withUnsafeMutableBufferPointer { buffer -> Int32 in
                    var planes = (0..<Int(channels)).map { UnsafeMutableRawPointer(buffer.baseAddress!.advanced(by: $0 * Int(prefix))) as UnsafeMutableRawPointer? }
                    return planes.withUnsafeMutableBufferPointer { av_audio_fifo_write(fifo, $0.baseAddress, prefix) }
                }
                guard written == prefix else { throw Failure.bufferLimit }
                maximumObservedBufferedSamples = max(maximumObservedBufferedSamples, av_audio_fifo_size(fifo))
                leadingSilenceSamples = 0
            }
            try enqueue(count, sink: sink)
        }
    }

    private func resample(_ input: UnsafeMutablePointer<AVFrame>?) throws -> Int32 {
        guard let converted, let encoder else { throw Failure.unsupported }
        if let input {
            if inputRate == nil {
                inputRate = input.pointee.sample_rate; inputFormat = input.pointee.format
                try Self.check(swr_alloc_set_opts2(&resampler, &encoder.pointee.ch_layout, AV_SAMPLE_FMT_FLTP, sampleRate,
                    &input.pointee.ch_layout, AVSampleFormat(rawValue: input.pointee.format), input.pointee.sample_rate, 0, nil))
                // Same count, different names (5.1(side) as AAC 5.1): keep
                // every sample in place. A wider source uses the downmix matrix.
                if input.pointee.ch_layout.nb_channels == channels,
                   av_channel_layout_compare(&input.pointee.ch_layout, &encoder.pointee.ch_layout) != 0 {
                    var identity = [Double](repeating: 0, count: Int(channels * channels))
                    for channel in 0..<Int(channels) { identity[channel * Int(channels) + channel] = 1 }
                    try Self.check(swr_set_matrix(resampler, &identity, channels))
                } else if input.pointee.ch_layout.nb_channels > channels {
                    // Normalise the fold so a loud side plus its rear can't clip.
                    try Self.check(av_opt_set_double(UnsafeMutableRawPointer(resampler), "rematrix_maxval", 1, 0))
                }
                try Self.check(swr_init(resampler))
            }
            guard inputRate == input.pointee.sample_rate, inputFormat == input.pointee.format else { throw Failure.unsupported }
        }
        let capacity: Int32 = input.map { swr_get_out_samples(resampler, $0.pointee.nb_samples) } ?? 4_096
        guard capacity > 0, capacity <= 65_536 else { throw Failure.bufferLimit }
        av_frame_unref(converted)
        converted.pointee.format = AV_SAMPLE_FMT_FLTP.rawValue
        converted.pointee.sample_rate = sampleRate
        converted.pointee.nb_samples = capacity
        try Self.check(av_channel_layout_copy(&converted.pointee.ch_layout, &encoder.pointee.ch_layout))
        try Self.check(av_frame_get_buffer(converted, 0))
        var planes: [UnsafePointer<UInt8>?] = input.map { frame in
            let planar = av_sample_fmt_is_planar(AVSampleFormat(rawValue: frame.pointee.format)) != 0
            return (0..<(planar ? Int(frame.pointee.ch_layout.nb_channels) : 1)).map { frame.pointee.extended_data[$0].map { UnsafePointer($0) } }
        } ?? []
        let count = planes.withUnsafeMutableBufferPointer { bytes in
            swr_convert(resampler, converted.pointee.extended_data, capacity, bytes.isEmpty ? nil : bytes.baseAddress, input?.pointee.nb_samples ?? 0)
        }
        try Self.check(count)
        return count
    }

    private func enqueue(_ samples: Int32, sink: (UnsafeMutablePointer<AVPacket>) throws -> Void) throws {
        var offset: Int32 = 0
        while offset < samples {
            try checkCancellation()
            let count = min(samples - offset, maximumBufferedSamples - av_audio_fifo_size(fifo))
            guard count > 0, let converted else { throw Failure.bufferLimit }
            var planes = (0..<Int(channels)).map { converted.pointee.extended_data[$0].map { UnsafeMutableRawPointer($0.advanced(by: Int(offset) * 4)) } }
            let written = planes.withUnsafeMutableBufferPointer { av_audio_fifo_write(fifo, $0.baseAddress, count) }
            try Self.check(written)
            guard written == count else { throw Failure.bufferLimit }
            offset += count
            maximumObservedBufferedSamples = max(maximumObservedBufferedSamples, av_audio_fifo_size(fifo))
            while av_audio_fifo_size(fifo) >= frameSize { try encodeFrame(frameSize, sink: sink) }
        }
    }

    private func encodeFrame(_ count: Int32, sink: (UnsafeMutablePointer<AVPacket>) throws -> Void) throws {
        try checkCancellation()
        guard let encoding, let encoder, let next = nextSampleTime else { throw Failure.invalidTiming }
        av_frame_unref(encoding)
        encoding.pointee.format = AV_SAMPLE_FMT_FLTP.rawValue
        encoding.pointee.sample_rate = sampleRate
        encoding.pointee.nb_samples = count
        encoding.pointee.pts = next
        try Self.check(av_channel_layout_copy(&encoding.pointee.ch_layout, &encoder.pointee.ch_layout))
        try Self.check(av_frame_get_buffer(encoding, 0))
        var planes = (0..<Int(channels)).map { encoding.pointee.extended_data[$0].map { UnsafeMutableRawPointer($0) } }
        let read = planes.withUnsafeMutableBufferPointer { av_audio_fifo_read(fifo, $0.baseAddress, count) }
        guard read == count else { throw Failure.bufferLimit }
        let advanced = next.addingReportingOverflow(Int64(count))
        guard !advanced.overflow else { throw Failure.invalidTiming }
        nextSampleTime = advanced.partialValue
        try Self.check(avcodec_send_frame(encoder, encoding))
        try receivePackets(sink: sink)
    }

    private func receivePackets(sink: (UnsafeMutablePointer<AVPacket>) throws -> Void, draining: Bool = false) throws {
        while true {
            try checkCancellation()
            let result = avcodec_receive_packet(encoder, packet)
            if result == -541_478_725 { return }
            if result == -Int32(EAGAIN), !draining { return }
            try Self.check(result)
            defer { av_packet_unref(packet) }
            guard let packet, packet.pointee.pts != Int64.min, packet.pointee.dts != Int64.min,
                  packet.pointee.duration > 0, packet.pointee.size > 0, packet.pointee.size <= 1_024 * 1_024 else { throw Failure.invalidTiming }
            packet.pointee.stream_index = streamIndex
            try sink(packet)
            encodedPackets += 1
        }
    }

    private static func validateMetadata(_ stream: AVStream) throws {
        let limit = 4 * 1_024 * 1_024, parameters = stream.codecpar.pointee
        guard parameters.extradata_size == 0 || parameters.extradata != nil,
              parameters.nb_coded_side_data >= 0, parameters.nb_coded_side_data <= 64,
              parameters.nb_coded_side_data == 0 || parameters.coded_side_data != nil,
              av_dict_count(stream.metadata) <= 128 else { throw Failure.bufferLimit }
        var bytes = Int(parameters.extradata_size)
        if let sideData = parameters.coded_side_data {
            for index in 0..<Int(parameters.nb_coded_side_data) {
                let value = sideData[index]
                guard value.size >= 0, value.size <= limit - bytes, value.size == 0 || value.data != nil else { throw Failure.bufferLimit }
                bytes += value.size
            }
        }
        var entry: UnsafeMutablePointer<AVDictionaryEntry>?
        while let next = av_dict_get(stream.metadata, "", entry, AV_DICT_IGNORE_SUFFIX) {
            entry = next
            for value in [next.pointee.key, next.pointee.value] {
                guard let value else { throw Failure.bufferLimit }
                let length = strnlen(value, 1_024 * 1_024 + 1)
                guard length <= 1_024 * 1_024, length < limit - bytes else { throw Failure.bufferLimit }
                bytes += length + 1
            }
        }
    }

    private func checkCancellation() throws { if isCancelled() { throw Failure.cancelled } }
    private static func check(_ value: Int32) throws { if value < 0 { throw Failure.ffmpeg(value) } }
}
