import Foundation
import Libavcodec
import Libavformat
import Libavutil
#if DEBUG && targetEnvironment(simulator)
import os
#endif

/// Bounded high-quality native conversion for sources whose open GOPs cannot be
/// published as IDR-started HLS. Packet remux remains the preferred path.
/// Resolution, cadence and source-global presentation time are never reduced.
enum NativeVideoRendition {
    enum Failure: Error, Equatable { case unsupported, invalidInterval, invalidTiming, cancelled, limitExceeded, ffmpeg(Int32) }
    struct PictureTiming: Sendable, Equatable {
        let presentation: Int64
        let duration: Int64
    }
    /// A bounded, authored presentation timeline in the output's 90 kHz clock.
    /// Unlike a frame-rate label, this can preserve quantized/VFR picture times.
    struct Timeline: Sendable {
        let pictures: [PictureTiming]
        init(pictures: [PictureTiming]) throws {
            guard !pictures.isEmpty, pictures.count <= 1_807,
                  pictures.allSatisfy({ $0.presentation >= 0 && $0.duration > 0 && $0.presentation <= Int64.max - $0.duration }),
                  zip(pictures, pictures.dropFirst()).allSatisfy({ $0.presentation + $0.duration == $1.presentation }) else { throw Failure.invalidTiming }
            self.pictures = pictures
        }
    }
    struct Configuration: Equatable, Sendable {
        let index: Int32
        let width: Int32
        let height: Int32
        let frameRate: NativeRemuxTimestampBootstrap.Rational
        let codecPrivate: Data
        let codec: NativeMediaRemuxProducer.Codec
        let videoRange: String?
        let bitDepth: Int
        let hdrMetadata: NativeVideoHDRMetadata
    }
    struct Result: Sendable {
        let configuration: Configuration
        let initialization: Data
        let fragment: NativeMediaRemuxProducer.Fragment
        let convertedFrames: Int
        let peakPendingFrames: Int
        let elapsedSeconds: TimeInterval
    }

    /// VP8 has no source initialization record to stage in an MP4 writer.
    /// Retain the actual demuxed picture signal and compare it across seeks.
    struct VP8SourceSignal: Equatable, Sendable {
        let width, height: Int32
        let sampleAspect: NativeRemuxTimestampBootstrap.Rational
        let primaries, transfer, matrix: UInt64

        init(_ parameters: AVCodecParameters, sampleAspect aspect: AVRational) throws {
            guard parameters.codec_id == AV_CODEC_ID_VP8, NativeVideoRendition.supports(parameters),
                  parameters.extradata_size == 0, aspect.num >= 0,
                  aspect.num == 0 || aspect.den > 0 else { throw Failure.unsupported }
            width = parameters.width; height = parameters.height
            sampleAspect = aspect.num == 0 ? .init(numerator: 1, denominator: 1)
                : .init(numerator: aspect.num, denominator: aspect.den)
            primaries = UInt64(parameters.color_primaries.rawValue)
            transfer = UInt64(parameters.color_trc.rawValue)
            matrix = UInt64(parameters.color_space.rawValue)
        }
    }

    static func isAVCHigh10(_ parameters: AVCodecParameters) -> Bool {
        parameters.codec_id == AV_CODEC_ID_H264 && parameters.profile == FF_PROFILE_H264_HIGH_10
            && parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue
    }

    static func supports(_ parameters: AVCodecParameters, classicAVI: Bool = false) -> Bool {
        // AVI's BITMAPINFO does not carry scan type or range. For the
        // admitted MPEG-4 Simple Profile, accept an absent declaration but
        // still reject interlaced or full-range decoded pictures below.
        let usesAVIClock = classicAVI && NativeLegacyVideoFormat.usesVFWClock(parameters)
            && parameters.profile == FF_PROFILE_MPEG4_SIMPLE && parameters.video_delay == 0
        guard parameters.codec_type == AVMEDIA_TYPE_VIDEO,
              parameters.color_range == AVCOL_RANGE_MPEG || (usesAVIClock && parameters.color_range == AVCOL_RANGE_UNSPECIFIED),
              parameters.width > 0, parameters.height > 0,
              parameters.width <= 4_096, parameters.height <= 2_160,
              parameters.width % 2 == 0, parameters.height % 2 == 0 else { return false }
        let eightBit = parameters.format == AV_PIX_FMT_YUV420P.rawValue
        let tenBit = parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue
        switch parameters.codec_id {
        case AV_CODEC_ID_H264:
            guard isAVCHigh10(parameters), parameters.field_order == AV_FIELD_PROGRESSIVE,
                  !isTenBitHDR(parameters) else { return false }
        case AV_CODEC_ID_HEVC:
            guard (eightBit && parameters.profile == FF_PROFILE_HEVC_MAIN)
                || (tenBit && parameters.profile == FF_PROFILE_HEVC_MAIN_10) else { return false }
        case AV_CODEC_ID_AV1:
            guard parameters.profile == FF_PROFILE_AV1_MAIN, eightBit || tenBit else { return false }
        case AV_CODEC_ID_VP9:
            guard (parameters.profile == FF_PROFILE_VP9_0 && eightBit)
                || (parameters.profile == FF_PROFILE_VP9_2 && tenBit) else { return false }
        case AV_CODEC_ID_VP8:
            guard eightBit, parameters.profile == 0,
                  [AV_FIELD_PROGRESSIVE, AV_FIELD_UNKNOWN].contains(parameters.field_order) else { return false }
        case AV_CODEC_ID_MPEG2VIDEO:
            guard eightBit, parameters.profile == FF_PROFILE_MPEG2_MAIN,
                  parameters.field_order == AV_FIELD_PROGRESSIVE else { return false }
        case AV_CODEC_ID_MPEG4:
            guard eightBit, [FF_PROFILE_MPEG4_SIMPLE, FF_PROFILE_MPEG4_ADVANCED_SIMPLE].contains(parameters.profile),
                  parameters.field_order == AV_FIELD_PROGRESSIVE
                      || (usesAVIClock && parameters.field_order == AV_FIELD_UNKNOWN) else { return false }
        default: return false
        }
        let known709 = parameters.color_trc == AVCOL_TRC_BT709 && parameters.color_primaries == AVCOL_PRI_BT709
            && parameters.color_space == AVCOL_SPC_BT709
        // Preserve a wholly unspecified colour description as unspecified.
        // Do not fill in BT.709 or accept contradictory partial HDR metadata.
        let unspecified = parameters.color_trc == AVCOL_TRC_UNSPECIFIED && parameters.color_primaries == AVCOL_PRI_UNSPECIFIED
            && parameters.color_space == AVCOL_SPC_UNSPECIFIED
        // Some AVC sequences specify only the conversion matrix. The native
        // sample entry must retain that partial signal, not invent a transfer
        // function or primaries to make it look like fully tagged BT.709.
        if parameters.codec_id == AV_CODEC_ID_H264 {
            return known709 || unspecified || (parameters.color_trc == AVCOL_TRC_UNSPECIFIED
                && parameters.color_primaries == AVCOL_PRI_UNSPECIFIED
                && [AVCOL_SPC_BT709, AVCOL_SPC_SMPTE170M, AVCOL_SPC_BT470BG].contains(parameters.color_space))
        }
        if parameters.codec_id == AV_CODEC_ID_VP8 {
            return known709 || unspecified || (parameters.color_trc == AVCOL_TRC_UNSPECIFIED
                && parameters.color_primaries == AVCOL_PRI_UNSPECIFIED
                && [AVCOL_SPC_BT709, AVCOL_SPC_BT470BG, AVCOL_SPC_SMPTE170M].contains(parameters.color_space))
        }
        if NativeLegacyVideoFormat(codecID: parameters.codec_id) != nil {
            let standardDefinition = [AVCOL_TRC_BT709, AVCOL_TRC_SMPTE170M].contains(parameters.color_trc)
                && ((parameters.color_primaries == AVCOL_PRI_SMPTE170M && parameters.color_space == AVCOL_SPC_SMPTE170M)
                    || (parameters.color_primaries == AVCOL_PRI_BT470BG && parameters.color_space == AVCOL_SPC_BT470BG))
            // MPEG-4 Visual often authors a matrix without specifying primaries
            // or transfer. Retain that signal instead of guessing either field.
            let matrixOnly = parameters.codec_id == AV_CODEC_ID_MPEG4
                && parameters.color_trc == AVCOL_TRC_UNSPECIFIED && parameters.color_primaries == AVCOL_PRI_UNSPECIFIED
                && [AVCOL_SPC_BT709, AVCOL_SPC_SMPTE170M, AVCOL_SPC_BT470BG].contains(parameters.color_space)
            return known709 || unspecified || standardDefinition || matrixOnly
        }
        return known709 || unspecified || isTenBitHDR(parameters)
    }

    static func maximumPendingHDRPictures(width: Int, height: Int) throws -> Int {
        guard width > 0, width <= 4_096, height > 0, height <= 2_160,
              width % 2 == 0, height % 2 == 0 else { throw Failure.unsupported }
        // P010 has a two-byte Y plane and a half-height interleaved UV plane:
        // three bytes/pixel, not four. Reserve one current decoded picture as
        // well as the queued pictures inside the existing 256 MiB raw budget.
        let stride = ((width * 2 + 31) / 32) * 32
        let bytes = stride * height * 3 / 2
        // Nine is the 4K capacity, not every encoder's latency. Smaller
        // ten-bit pictures can use more slots within the same byte budget.
        return min(120, max(1, 256 * 1_024 * 1_024 / bytes - 1))
    }

    private static func isTenBitHDR(_ parameters: AVCodecParameters) -> Bool {
        parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue
            && parameters.color_primaries == AVCOL_PRI_BT2020 && parameters.color_space == AVCOL_SPC_BT2020_NCL
            && [AVCOL_TRC_SMPTE2084, AVCOL_TRC_ARIB_STD_B67].contains(parameters.color_trc)
    }

    static func produce(input: NativeMediaInput, trackIndex: Int32, interval: Range<TimeInterval>,
                        fragmentIndex: Int32, timestampShiftMicroseconds: Int64,
                        timeline: Timeline? = nil,
                        sequentialReadAheadBytes: Int? = nil,
                        rawPictureBudget: NativeVideoFrameBudget? = nil,
                        bitmapSource: NativeBitmapVideoCompositor.Source? = nil,
                        isCancelled: @escaping () -> Bool = { false }) throws -> Result {
        let began = ProcessInfo.processInfo.systemUptime
        guard !Thread.isMainThread, interval.lowerBound.isFinite, interval.upperBound.isFinite,
              interval.lowerBound >= 0, interval.upperBound > interval.lowerBound,
              interval.upperBound - interval.lowerBound <= 30.1, fragmentIndex > 0,
              timestampShiftMicroseconds >= 0 else { throw Failure.invalidInterval }
        guard sequentialReadAheadBytes.map({ (1...1_024 * 1_024).contains($0) }) ?? true else { throw Failure.invalidInterval }
        defer { input.cancel() }
        #if DEBUG && targetEnvironment(simulator)
        let profile = ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_GENERATION_PROFILE"] == "1"
            ? NativeVideoRenditionProfile() : nil
        #else
        let profile: NativeVideoRenditionProfile? = nil
        #endif
        var completed = false
        defer { profile?.finish(track: trackIndex, interval: interval, completed: completed) }
        @inline(__always) func measured<T>(_ phase: String, _ operation: () throws -> T) rethrows -> T {
            guard let profile else { return try operation() }
            return try profile.measure(phase, operation)
        }
        func checkCancellation() throws { if isCancelled() { throw Failure.cancelled } }
        func check(_ status: Int32) throws { if status < 0 { throw Failure.ffmpeg(status) } }
        try checkCancellation()
        do {
            return try input.withSourceContext { context, reader in
                guard trackIndex >= 0, trackIndex < context.pointee.nb_streams,
                      let source = context.pointee.streams[Int(trackIndex)], let parameters = source.pointee.codecpar,
                      let inputCodec = avcodec_find_decoder(parameters.pointee.codec_id) else { throw Failure.unsupported }
                let bitmap: NativeBitmapVideoCompositor?
                if let bitmapSource {
                    guard input.container == .matroska, let local = reader as? NativeMediaFileReader,
                          NativeBitmapVideoCompositor.supports(parameters.pointee, aspect: source.pointee.sample_aspect_ratio)
                    else { throw Failure.unsupported }
                    bitmap = NativeBitmapVideoCompositor(source: bitmapSource, reader: local)
                } else {
                    guard supports(parameters.pointee, classicAVI: input.container == .avi) else { throw Failure.unsupported }
                    bitmap = nil
                }
                let requiresVFWClock = NativeLegacyVideoFormat.usesVFWClock(parameters.pointee)
                guard !requiresVFWClock || (parameters.pointee.profile == FF_PROFILE_MPEG4_SIMPLE
                    && parameters.pointee.video_delay == 0) else { throw Failure.unsupported }
                let hdr = Self.isTenBitHDR(parameters.pointee)
                let tenBit = parameters.pointee.format == AV_PIX_FMT_YUV420P10LE.rawValue
                let encoderName = tenBit ? "hevc_videotoolbox" : "h264_videotoolbox"
                guard let outputCodec = avcodec_find_encoder_by_name(encoderName) else { throw Failure.unsupported }
                var hdrMetadata = try NativeVideoHDRMetadata(stream: source)
                if !hdr, hdrMetadata.mastering != nil || hdrMetadata.light != nil { throw Failure.unsupported }
                let forbidden = [AV_PKT_DATA_DOVI_CONF, AV_PKT_DATA_DYNAMIC_HDR10_PLUS,
                                 AV_PKT_DATA_STEREO3D, AV_PKT_DATA_SPHERICAL, AV_PKT_DATA_DISPLAYMATRIX, AV_PKT_DATA_A53_CC]
                guard source.pointee.nb_side_data >= 0, source.pointee.nb_side_data <= 64,
                      source.pointee.nb_side_data == 0 || source.pointee.side_data != nil,
                      parameters.pointee.nb_coded_side_data >= 0, parameters.pointee.nb_coded_side_data <= 64,
                      parameters.pointee.nb_coded_side_data == 0 || parameters.pointee.coded_side_data != nil,
                      !forbidden.contains(where: { type in
                          av_stream_get_side_data(source, type, nil) != nil || (0..<Int(parameters.pointee.nb_coded_side_data))
                              .contains { parameters.pointee.coded_side_data![$0].type == type }
                      }) else { throw Failure.unsupported }
                let rate = source.pointee.avg_frame_rate, base = source.pointee.time_base
                guard rate.num > 0, rate.den > 0, base.num > 0, base.den > 0,
                      Double(rate.num) / Double(rate.den) <= 60 else { throw Failure.unsupported }
                let frameBase = AVRational(num: rate.den, den: rate.num)
                let outputBase = AVRational(num: 1, den: 90_000)
                // The AVI contract validates an exact, frame-indexed clock.
                // Its source tick can be a whole picture; treating a full
                // tick as timestamp noise drops each segment's last frame.
                let classicAVI = input.container == .avi
                let tolerance = classicAVI ? 1e-7 : Double(base.num) / Double(base.den) + 1e-8
                let start = interval.lowerBound * Double(rate.num) / Double(rate.den)
                let finish = interval.upperBound * Double(rate.num) / Double(rate.den)
                guard start < Double(Int64.max), finish < Double(Int64.max) else { throw Failure.invalidInterval }
                let firstFrame = Int64(start.rounded()), lastFrame = Int64(finish.rounded(classicAVI ? .toNearestOrAwayFromZero : .up))
                if let timeline {
                    guard abs(Double(timeline.pictures[0].presentation) / 90_000 - interval.lowerBound) <= tolerance + 1.0 / 90_000,
                          Double(timeline.pictures.last!.presentation) / 90_000 < interval.upperBound else { throw Failure.invalidInterval }
                } else {
                    guard abs(Double(firstFrame) * Double(frameBase.num) / Double(frameBase.den) - interval.lowerBound) <= tolerance,
                          lastFrame > firstFrame, lastFrame - firstFrame <= 1_807 else { throw Failure.invalidInterval }
                }
                let stride = ((Int(parameters.pointee.width) * (tenBit ? 2 : 1) + 31) / 32) * 32
                let pictureBytes = tenBit ? stride * Int(parameters.pointee.height) * 3 / 2
                    : stride * Int(parameters.pointee.height) * 2
                let budget = rawPictureBudget ?? NativeVideoFrameBudget()
                let pictureLease = try budget.lease(frameBytes: pictureBytes, isCancelled: isCancelled)
                // Registered before codec cleanup: do not release its raw
                // reservations until the encoder has relinquished its buffers.
                defer { pictureLease.finish() }
                var decoder = avcodec_alloc_context3(inputCodec), encoder = avcodec_alloc_context3(outputCodec)
                var decoded = av_frame_alloc(), packet = av_packet_alloc(), coded = av_packet_alloc()
                var container = avformat_alloc_context(), options: OpaquePointer?
                defer {
                    avcodec_free_context(&decoder); avcodec_free_context(&encoder)
                    av_frame_free(&decoded); av_packet_free(&packet); av_packet_free(&coded)
                    avformat_free_context(container); av_dict_free(&options)
                }
                guard let decoder, let encoder, let decoded, let packet, let coded, let container else { throw Failure.limitExceeded }
                try check(avcodec_parameters_to_context(decoder, parameters))
                decoder.pointee.pkt_timebase = base; decoder.pointee.thread_count = 2
                // Decode AV1 grain into its pictures, never drop an exported
                // grain model while re-encoding those pictures to AVC/HEVC.
                decoder.pointee.export_side_data &= ~Int32(AV_CODEC_EXPORT_DATA_FILM_GRAIN)
                try check(measured("decoderOpen") { avcodec_open2(decoder, inputCodec, nil) })
                encoder.pointee.width = parameters.pointee.width; encoder.pointee.height = parameters.pointee.height
                encoder.pointee.pix_fmt = tenBit ? AV_PIX_FMT_P010LE : AV_PIX_FMT_YUV420P
                encoder.pointee.time_base = outputBase; encoder.pointee.framerate = rate
                encoder.pointee.max_b_frames = 0; encoder.pointee.gop_size = 1_808
                encoder.pointee.profile = tenBit ? FF_PROFILE_HEVC_MAIN_10 : FF_PROFILE_H264_HIGH
                encoder.pointee.flags |= Int32(truncatingIfNeeded: AV_CODEC_FLAG_CLOSED_GOP)
                // HEVC's global header is probed with a separate dummy
                // compression session. Take the native configuration and
                // pictures from the same actual IDR-started session instead.
                if !tenBit { encoder.pointee.flags |= AV_CODEC_FLAG_GLOBAL_HEADER }
                encoder.pointee.color_range = AVCOL_RANGE_MPEG
                encoder.pointee.color_primaries = parameters.pointee.color_primaries
                encoder.pointee.color_trc = parameters.pointee.color_trc
                encoder.pointee.colorspace = parameters.pointee.color_space
                encoder.pointee.chroma_sample_location = parameters.pointee.chroma_location
                encoder.pointee.sample_aspect_ratio = source.pointee.sample_aspect_ratio
                // Deliberately not a low-bandwidth ladder or a lossless claim.
                let pixels = Double(encoder.pointee.width) * Double(encoder.pointee.height)
                encoder.pointee.bit_rate = Int64(min(60_000_000, max(12_000_000, pixels * Double(rate.num) / Double(rate.den) * 0.6)))
                #if targetEnvironment(simulator)
                av_dict_set(&options, "allow_sw", "1", 0)
                #else
                av_dict_set(&options, "allow_sw", "0", 0)
                #endif
                if tenBit { av_dict_set(&options, "profile", "main10", 0) }
                else { av_dict_set(&options, "forced_idr", "1", 0) }
                av_dict_set(&options, "realtime", "0", 0)
                try check(measured("encoderOpen") { avcodec_open2(encoder, outputCodec, &options) })
                let packing = tenBit ? try NativeVideoPixelPacking(width: encoder.pointee.width, height: encoder.pointee.height) : nil
                if interval.lowerBound > 0 {
                    let target = Int64((interval.lowerBound * Double(base.den) / Double(base.num))
                        .rounded(classicAVI ? .toNearestOrAwayFromZero : .down))
                    try check(avformat_seek_file(context, trackIndex, Int64.min, target, target, 0))
                }
                if let sequentialReadAheadBytes, let adjustable = reader as? any NativeMediaReadAheadControlling {
                    try adjustable.setReadAhead(bytes: min(sequentialReadAheadBytes, adjustable.maximumReadAheadBytes))
                }
                let shift = av_rescale_q_rnd(timestampShiftMicroseconds, AVRational(num: 1, den: 1_000_000), outputBase, AV_ROUND_UP)
                var muxer: NativeFragmentMuxer?, outputStream: UnsafeMutablePointer<AVStream>?
                var inputComplete = false, inputFrames = 0, outputFrames = 0, reads = 0
                var nextFrame = firstFrame, firstPacketTime: Int64?, lastPacketTime: Int64?
                var encodedFormat: NativeVideoAccessPoint.Format?
                // Count retained raw pictures, not only packets emitted by
                // the encoder. AVC's normal look-ahead exceeds eight frames.
                let maximumPendingFrames = tenBit ? try maximumPendingHDRPictures(width: Int(encoder.pointee.width), height: Int(encoder.pointee.height)) : min(120,
                    max(1, 256 * 1_024 * 1_024 / pictureBytes - 1))
                var peakPendingFrames = 0
                func receivePackets() throws {
                    while true {
                        try checkCancellation()
                        let status = measured("encodeReceive") { avcodec_receive_packet(encoder, coded) }
                        if status == -Int32(EAGAIN) || status == -541_478_725 { return }
                        try check(status)
                        defer { av_packet_unref(coded) }
                        guard outputFrames < inputFrames else { throw Failure.invalidTiming }
                        let expected = timeline?.pictures[outputFrames].presentation
                            ?? av_rescale_q(firstFrame + Int64(outputFrames), frameBase, outputBase)
                        let next = timeline.map { expected + $0.pictures[outputFrames].duration }
                            ?? av_rescale_q(firstFrame + Int64(outputFrames) + 1, frameBase, outputBase)
                        guard outputFrames < inputFrames, coded.pointee.pts == expected,
                              coded.pointee.dts == coded.pointee.pts else { throw Failure.invalidTiming }
                        if outputStream == nil {
                            guard coded.pointee.flags & AV_PKT_FLAG_KEY != 0,
                                  tenBit || (encoder.pointee.extradata_size > 0 && encoder.pointee.extradata_size <= 65_536
                                    && encoder.pointee.extradata != nil),
                                  let stream = avformat_new_stream(container, nil) else { throw Failure.unsupported }
                            stream.pointee.index = trackIndex; stream.pointee.time_base = outputBase
                            stream.pointee.avg_frame_rate = rate
                            stream.pointee.sample_aspect_ratio = source.pointee.sample_aspect_ratio
                            try check(avcodec_parameters_from_context(stream.pointee.codecpar, encoder))
                            if tenBit {
                                guard coded.pointee.size > 0, coded.pointee.size <= 16 * 1_024 * 1_024,
                                      let bytes = coded.pointee.data else { throw Failure.limitExceeded }
                                let extra = try NativeHEVCEncoderBitstream.configurationFromSample(Data(bytes: bytes,
                                    count: Int(coded.pointee.size)))
                                guard let allocation = av_mallocz(extra.count + Int(AV_INPUT_BUFFER_PADDING_SIZE))?
                                    .assumingMemoryBound(to: UInt8.self) else { throw Failure.limitExceeded }
                                extra.withUnsafeBytes { allocation.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: extra.count) }
                                av_free(stream.pointee.codecpar.pointee.extradata)
                                stream.pointee.codecpar.pointee.extradata = allocation
                                stream.pointee.codecpar.pointee.extradata_size = Int32(extra.count)
                                try hdrMetadata.apply(to: stream.pointee.codecpar)
                                encodedFormat = extra.withUnsafeBytes { NativeVideoAccessPoint.Format(codec: .hevc, configuration: $0) }
                                guard encodedFormat != nil else { throw Failure.unsupported }
                            }
                            outputStream = stream
                            muxer = try NativeFragmentMuxer(stream: UnsafePointer(stream), timestampOffset: shift,
                                maximumFragmentBytes: 16 * 1_024 * 1_024, initialFragmentIndex: fragmentIndex,
                                writesColourDescription: parameters.pointee.codec_id == AV_CODEC_ID_MPEG4
                                    || parameters.pointee.codec_id == AV_CODEC_ID_VP8
                                    || isAVCHigh10(parameters.pointee) || bitmap != nil, isCancelled: isCancelled)
                        }
                        coded.pointee.stream_index = trackIndex; coded.pointee.duration = next - expected
                        if tenBit {
                            guard coded.pointee.size > 0, coded.pointee.size <= 16 * 1_024 * 1_024,
                                  let bytes = coded.pointee.data else { throw Failure.limitExceeded }
                            let encoded = Data(bytes: bytes, count: Int(coded.pointee.size))
                            let sample = try NativeHEVCEncoderBitstream.sample(encoded)
                            if outputFrames == 0 {
                                guard let encodedFormat,
                                      try NativeHEVCEncoderBitstream.accessPoint(encoded, format: encodedFormat) == .idr else { throw Failure.unsupported }
                            }
                            let difference = sample.count - Int(coded.pointee.size)
                            if difference > 0 { try check(av_grow_packet(coded, Int32(difference))) }
                            try check(av_packet_make_writable(coded))
                            sample.withUnsafeBytes { coded.pointee.data.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: sample.count) }
                            av_shrink_packet(coded, Int32(sample.count))
                        }
                        try measured("mux") { try muxer!.append(coded) }
                        firstPacketTime = firstPacketTime ?? coded.pointee.dts; lastPacketTime = next
                        outputFrames += 1
                        try pictureLease.completePicture()
                    }
                }
                func receiveFrames() throws {
                    while true {
                        try checkCancellation()
                        let status = measured("decodeReceive") { avcodec_receive_frame(decoder, decoded) }
                        if status == -Int32(EAGAIN) || status == -541_478_725 { return }
                        try check(status)
                        defer { av_frame_unref(decoded) }
                        guard !inputComplete else { continue }
                        let pts = decoded.pointee.best_effort_timestamp
                        guard pts != Int64.min, decoded.pointee.format == parameters.pointee.format,
                              decoded.pointee.width == encoder.pointee.width, decoded.pointee.height == encoder.pointee.height,
                              !requiresVFWClock || decoded.pointee.pict_type != AV_PICTURE_TYPE_B
                        else { throw Failure.unsupported }
                        let time = Double(pts) * Double(base.num) / Double(base.den)
                        if time + tolerance < interval.lowerBound { continue }
                        if time + tolerance >= interval.upperBound { inputComplete = true; continue }
                        // FFmpeg assigns its BT.470 BG fallback to ordinary
                        // VP8 YUV frames even if WebM supplied a matrix. Keep
                        // the validated container signal without changing pixels.
                        let vp8DefaultMatrix = parameters.pointee.codec_id == AV_CODEC_ID_VP8
                            && decoded.pointee.colorspace == AVCOL_SPC_BT470BG
                        let usesDefaultAVIRange = input.container == .avi && requiresVFWClock
                            && parameters.pointee.color_range == AVCOL_RANGE_UNSPECIFIED
                            && decoded.pointee.color_range == AVCOL_RANGE_UNSPECIFIED
                        guard decoded.pointee.flags & (AV_FRAME_FLAG_CORRUPT | AV_FRAME_FLAG_INTERLACED) == 0,
                              decoded.pointee.decode_error_flags == 0,
                              decoded.pointee.color_range == AVCOL_RANGE_MPEG || usesDefaultAVIRange,
                              decoded.pointee.color_primaries == encoder.pointee.color_primaries,
                              decoded.pointee.color_trc == encoder.pointee.color_trc,
                              decoded.pointee.colorspace == encoder.pointee.colorspace || vp8DefaultMatrix else { throw Failure.unsupported }
                        if vp8DefaultMatrix { decoded.pointee.colorspace = encoder.pointee.colorspace }
                        if usesDefaultAVIRange { decoded.pointee.color_range = AVCOL_RANGE_MPEG }
                        let forbidden = [AV_FRAME_DATA_DYNAMIC_HDR_PLUS, AV_FRAME_DATA_DOVI_RPU_BUFFER, AV_FRAME_DATA_DOVI_METADATA,
                                         AV_FRAME_DATA_DYNAMIC_HDR_VIVID, AV_FRAME_DATA_STEREO3D, AV_FRAME_DATA_SPHERICAL,
                                         AV_FRAME_DATA_DISPLAYMATRIX, AV_FRAME_DATA_A53_CC, AV_FRAME_DATA_FILM_GRAIN_PARAMS]
                        guard !forbidden.contains(where: { av_frame_get_side_data(decoded, $0) != nil }) else { throw Failure.unsupported }
                        if hdr {
                            if inputFrames == 0 { hdrMetadata = try hdrMetadata.adoptingInitialFrameMetadata(decoded) }
                            else { try hdrMetadata.validate(frame: decoded) }
                        }
                        else if av_frame_get_side_data(decoded, AV_FRAME_DATA_MASTERING_DISPLAY_METADATA) != nil
                            || av_frame_get_side_data(decoded, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL) != nil { throw Failure.unsupported }
                        let aspect = decoded.pointee.sample_aspect_ratio, declaredAspect = source.pointee.sample_aspect_ratio
                        if input.usesCodedAVIAspect || (aspect.num > 0 && aspect.den > 0) {
                            guard aspect.num > 0, aspect.den > 0,
                                  declaredAspect.num > 0, declaredAspect.den > 0,
                                  av_cmp_q(aspect, declaredAspect) == 0 else { throw Failure.unsupported }
                        }
                        if let timeline {
                            guard inputFrames < timeline.pictures.count else { throw Failure.invalidTiming }
                            let picture = timeline.pictures[inputFrames]
                            guard abs(time - Double(picture.presentation) / 90_000) <= tolerance + 1.0 / 90_000 else { throw Failure.invalidTiming }
                            decoded.pointee.pts = picture.presentation; decoded.pointee.duration = picture.duration
                        } else {
                            let frame = av_rescale_q_rnd(pts, base, frameBase, AV_ROUND_NEAR_INF)
                            guard frame == nextFrame,
                                  abs(time - Double(frame) * Double(frameBase.num) / Double(frameBase.den)) <= tolerance else { throw Failure.invalidTiming }
                            decoded.pointee.pts = av_rescale_q(frame, frameBase, outputBase)
                            decoded.pointee.duration = av_rescale_q(frame + 1, frameBase, outputBase) - decoded.pointee.pts
                        }
                        decoded.pointee.pict_type = inputFrames == 0 ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE
                        // Hardware callbacks can lag the decode worker without
                        // needing another raw picture. Apply bounded, cancellable
                        // backpressure instead of treating that lag as a corrupt
                        // movie or retaining more raw 4K buffers.
                        let spaceDeadline = ContinuousClock.now + .seconds(3)
                        while inputFrames - outputFrames >= maximumPendingFrames {
                            try checkCancellation()
                            try receivePackets()
                            if inputFrames - outputFrames < maximumPendingFrames { break }
                            guard ContinuousClock.now < spaceDeadline else {
                                PlaybackTrace.emit("native video encoder pending limit input=\(inputFrames) output=\(outputFrames) maximum=\(maximumPendingFrames)")
                                throw Failure.limitExceeded
                            }
                            Thread.sleep(forTimeInterval: 0.002)
                        }
                        inputFrames += 1; nextFrame += 1
                        peakPendingFrames = max(peakPendingFrames, inputFrames - outputFrames)
                        try pictureLease.submitPicture(isCancelled: isCancelled, whileWaiting: receivePackets)
                        if let bitmap {
                            try measured("bitmapComposite") { try bitmap.apply(to: decoded, at: time, isCancelled: isCancelled) }
                        }
                        let frameToEncode = try measured("packing") { try packing?.convert(decoded) ?? decoded }
                        try check(measured("encodeSend") { avcodec_send_frame(encoder, frameToEncode) }); try receivePackets()
                    }
                }
                while !inputComplete {
                    try checkCancellation()
                    let status = measured("read") { av_read_frame(context, packet) }
                    if status == -541_478_725 { try check(measured("decodeSend") { avcodec_send_packet(decoder, nil) }); try receiveFrames(); break }
                    try check(status)
                    defer { av_packet_unref(packet) }
                    reads += 1
                    guard reads <= 200_000 else { throw Failure.limitExceeded }
                    guard packet.pointee.stream_index == trackIndex else { continue }
                    if parameters.pointee.codec_id == AV_CODEC_ID_VP8,
                       av_packet_get_side_data(packet, AV_PKT_DATA_MATROSKA_BLOCKADDITIONAL, nil) != nil {
                        throw Failure.unsupported
                    }
                    guard packet.pointee.pts != Int64.min,
                          !requiresVFWClock || packet.pointee.pts == packet.pointee.dts,
                          Double(packet.pointee.pts) * Double(base.num) / Double(base.den) <= interval.upperBound + 2 else { throw Failure.invalidTiming }
                    try check(measured("decodeSend") { avcodec_send_packet(decoder, packet) }); try receiveFrames()
                }
                try check(measured("encodeFlush") { avcodec_send_frame(encoder, nil) }); try receivePackets(); try checkCancellation()
                guard inputFrames > 0, outputFrames == inputFrames, let muxer, let outputStream,
                      let firstPacketTime, let lastPacketTime,
                      abs(Double(lastPacketTime) * Double(outputBase.num) / Double(outputBase.den) - interval.upperBound) <= 1 / (Double(rate.num) / Double(rate.den)) + tolerance,
                      let extra = outputStream.pointee.codecpar.pointee.extradata else { throw Failure.invalidTiming }
                if let timeline, timeline.pictures.count != inputFrames { throw Failure.invalidTiming }
                if classicAVI, timeline == nil, Int64(inputFrames) != lastFrame - firstFrame { throw Failure.invalidTiming }
                let bytes = try muxer.finish(), timing = try NativeFragmentTiming(fragment: bytes)
                guard timing.sampleCount == inputFrames else { throw Failure.invalidTiming }
                let configuration = Configuration(index: trackIndex, width: encoder.pointee.width, height: encoder.pointee.height,
                    frameRate: .init(numerator: rate.num, denominator: rate.den),
                    codecPrivate: Data(bytes: extra, count: Int(outputStream.pointee.codecpar.pointee.extradata_size)),
                    codec: tenBit ? .hevc : .h264,
                    videoRange: hdr ? (parameters.pointee.color_trc == AVCOL_TRC_SMPTE2084 ? "PQ" : "HLG") : nil,
                    bitDepth: tenBit ? 10 : 8, hdrMetadata: hdrMetadata)
                PlaybackTrace.emit("native video converted track=\(trackIndex) sourceStart=\(interval.lowerBound) sourceEnd=\(interval.upperBound) frames=\(inputFrames) encoder=\(encoderName) depth=\(tenBit ? 10 : 8) pendingPeak=\(peakPendingFrames) first=\(firstPacketTime) last=\(lastPacketTime) packetsRead=\(reads)")
                completed = true
                return Result(configuration: configuration, initialization: muxer.initialization,
                    fragment: .init(trackIndex: trackIndex, sequence: 0,
                        timeBase: .init(numerator: muxer.outputTimeBase.num, denominator: muxer.outputTimeBase.den),
                        timing: timing, bytes: bytes, sourcePacketsRead: reads, videoAccessPoint: .idr), convertedFrames: inputFrames,
                    peakPendingFrames: peakPendingFrames, elapsedSeconds: ProcessInfo.processInfo.systemUptime - began)
            }
        } catch {
            if isCancelled() { throw Failure.cancelled }
            throw error
        }
    }
}

/// Opt-in simulator measurements of actual codec calls, not timer heartbeats.
private final class NativeVideoRenditionProfile {
    private let began = ProcessInfo.processInfo.systemUptime
    private var phases: [String: TimeInterval] = [:]

    func measure<T>(_ phase: String, _ operation: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        defer { phases[phase, default: 0] += ProcessInfo.processInfo.systemUptime - start }
        return try operation()
    }

    func finish(track: Int32, interval: Range<TimeInterval>, completed: Bool) {
        #if DEBUG && targetEnvironment(simulator)
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        let values = phases.keys.sorted().map { "\($0)=\(phases[$0]!)" }.joined(separator: " ")
        PlaybackTrace.log.log("PBTRACE QA native generation profile track=\(track, privacy: .public) start=\(interval.lowerBound, privacy: .public) end=\(interval.upperBound, privacy: .public) completed=\(completed, privacy: .public) elapsed=\(elapsed, privacy: .public) phases=\(values, privacy: .public)")
        #endif
    }
}
