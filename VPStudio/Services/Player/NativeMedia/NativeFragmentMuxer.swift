import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// One explicitly selected track, no network/file protocols or hidden track
/// dropping. A session owner must supply validated packets and retain every
/// required audio/subtitle rendition before offering native playback.
final class NativeFragmentMuxer {
    enum Failure: Error, Equatable {
        case unsupportedTrack
        case invalidPacket
        case invalidTiming
        case packetTooLarge
        case metadataTooLarge
        case outputTooLarge
        case cancelled
        case finished
        case ffmpeg(Int32)
    }

    private final class Output {
        var bytes = Data()
        let limit: Int
        var exceededLimit = false

        init(limit: Int) { self.limit = limit }

        func write(_ buffer: UnsafePointer<UInt8>?, count: Int32) -> Int32 {
            guard count >= 0, let buffer else { return -Int32(EINVAL) }
            guard !exceededLimit, Int(count) <= limit - bytes.count else {
                exceededLimit = true
                return -Int32(ENOSPC)
            }
            bytes.append(buffer, count: Int(count))
            return count
        }

        func take() -> Data {
            let result = bytes
            bytes = Data()
            return result
        }
    }

    private(set) var initialization: Data
    let outputTimeBase: AVRational
    private let output: Output
    private let isCancelled: () -> Bool
    private let maximumPacketBytes: Int
    private let hevcParameterSets: NativeHEVCParameterSets?
    private let requiresDolbyVisionRPU: Bool
    private let hdr10Plus: Bool?
    private let sourceTimeBase: AVRational
    private let sourceStreamIndex: Int32
    private let timestampOffset: Int64
    private let minimumPacketTime: Int64
    private let preservesAudioPriming: Bool
    private let authorsUntrimmedAAC: Bool
    private let sourceGlobalPriming: (rate: Int32, delay: Int32)?
    private var context: UnsafeMutablePointer<AVFormatContext>?
    private var io: UnsafeMutablePointer<AVIOContext>?
    private var lastDecodeTime: Int64?
    private var hasPendingPackets = false
    private var pendingStorageBytes = 0
    private var pendingPacketCount = 0
    private var isFinished = false
    private var terminalFailure: Failure?
    private let stagesUnpublishedVideo: Bool

    /// Offset is in the source time base. The owner chooses a common A/V
    /// origin; this writer never invents a fixed two-second shift.
    init(stream: UnsafePointer<AVStream>, timestampOffset: Int64,
         maximumPacketBytes: Int = 16 * 1_024 * 1_024,
         maximumFragmentBytes: Int = 64 * 1_024 * 1_024,
         initialFragmentIndex: Int32 = 1,
         preservesAudioPriming: Bool = false, sourceGlobalAudioClock: Bool = false, authorsUntrimmedAAC: Bool = false,
         legacySource: NativeLegacyVideoFormat? = nil, avcHigh10Source: Bool = false, writesColourDescription: Bool = false,
         dolbyVision: NativeDolbyVisionProfile8? = nil, dolbyAmbientEnvironment: Data? = nil,
         hdr10Plus: Bool? = nil,
         isCancelled: @escaping () -> Bool = { false }) throws {
        let source = stream.pointee
        guard let parameters = source.codecpar,
              legacySource == nil || legacySource == NativeLegacyVideoFormat(codecID: parameters.pointee.codec_id),
              (parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO
               && ([AV_CODEC_ID_H264, AV_CODEC_ID_HEVC, AV_CODEC_ID_AV1, AV_CODEC_ID_VP9].contains(parameters.pointee.codec_id)
                   || legacySource != nil))
                || (parameters.pointee.codec_type == AVMEDIA_TYPE_AUDIO && [AV_CODEC_ID_AAC, AV_CODEC_ID_AC3, AV_CODEC_ID_EAC3].contains(parameters.pointee.codec_id)) else {
            throw Failure.unsupportedTrack
        }
        if avcHigh10Source {
            guard legacySource == nil, NativeVideoRendition.isAVCHigh10(parameters.pointee),
                  NativeVideoRendition.supports(parameters.pointee), let bytes = parameters.pointee.extradata,
                  (15...65_536).contains(parameters.pointee.extradata_size) else { throw Failure.unsupportedTrack }
            do { _ = try NativeAVCHigh10Configuration(Data(bytes: bytes, count: Int(parameters.pointee.extradata_size))) }
            catch { throw Failure.unsupportedTrack }
        } else if parameters.pointee.codec_id == AV_CODEC_ID_H264,
                  parameters.pointee.profile & 0xff == FF_PROFILE_H264_HIGH_10
                    || parameters.pointee.format == AV_PIX_FMT_YUV420P10LE.rawValue {
            throw Failure.unsupportedTrack
        }
        guard source.time_base.num > 0, source.time_base.den > 0, timestampOffset != Int64.min else { throw Failure.invalidTiming }
        guard maximumPacketBytes > 0, maximumFragmentBytes > 0 else { throw Failure.outputTooLarge }
        guard initialFragmentIndex > 0 else { throw Failure.invalidTiming }
        guard !sourceGlobalAudioClock || preservesAudioPriming else { throw Failure.invalidTiming }
        if authorsUntrimmedAAC {
            guard !preservesAudioPriming, parameters.pointee.codec_id == AV_CODEC_ID_AAC,
                  parameters.pointee.initial_padding == 0, parameters.pointee.trailing_padding == 0,
                  timestampOffset == 0 else { throw Failure.invalidTiming }
        }
        if preservesAudioPriming {
            guard parameters.pointee.codec_id == AV_CODEC_ID_AAC, parameters.pointee.initial_padding > 0, parameters.pointee.initial_padding <= 65_536,
                  parameters.pointee.sample_rate > 0,
                  sourceGlobalAudioClock
                    ? source.time_base.num == 1 && source.time_base.den == parameters.pointee.sample_rate && timestampOffset >= parameters.pointee.initial_padding
                    : timestampOffset == 0 else { throw Failure.invalidTiming }
        }
        try Self.validateMetadata(source)
        if parameters.pointee.codec_id == AV_CODEC_ID_AV1 {
            guard let bytes = parameters.pointee.extradata,
                  (4...65_536).contains(parameters.pointee.extradata_size) else { throw Failure.unsupportedTrack }
            do { _ = try NativeAV1Configuration(Data(bytes: bytes, count: Int(parameters.pointee.extradata_size))) }
            catch { throw Failure.unsupportedTrack }
        }
        if parameters.pointee.codec_id == AV_CODEC_ID_HEVC {
            guard let bytes = parameters.pointee.extradata,
                  (23...1_048_576).contains(parameters.pointee.extradata_size) else { throw Failure.unsupportedTrack }
            do {
                hevcParameterSets = try NativeHEVCParameterSets(
                    configuration: Data(bytes: bytes, count: Int(parameters.pointee.extradata_size)),
                    checksAmbientEnvironment: dolbyVision?.compatibility == .hlg, expectedAmbientEnvironment: dolbyAmbientEnvironment)
            } catch { throw Failure.unsupportedTrack }
        } else { hevcParameterSets = nil }
        guard dolbyVision?.compatibility != .hlg || hevcParameterSets?.ambientEnvironment != nil else {
            throw Failure.unsupportedTrack
        }
        if isCancelled() { throw Failure.cancelled }
        self.output = Output(limit: maximumFragmentBytes)
        self.isCancelled = isCancelled
        self.maximumPacketBytes = maximumPacketBytes
        self.sourceTimeBase = source.time_base
        self.sourceStreamIndex = source.index
        self.stagesUnpublishedVideo = legacySource != nil || avcHigh10Source
        self.timestampOffset = timestampOffset
        self.preservesAudioPriming = preservesAudioPriming
        self.authorsUntrimmedAAC = authorsUntrimmedAAC
        sourceGlobalPriming = sourceGlobalAudioClock ? (parameters.pointee.sample_rate, parameters.pointee.initial_padding) : nil
        requiresDolbyVisionRPU = dolbyVision != nil
        self.hdr10Plus = hdr10Plus
        guard hdr10Plus != true || (dolbyVision == nil && NativeHDR10PlusHEVC.supports(parameters.pointee))
        else { throw Failure.unsupportedTrack }
        minimumPacketTime = preservesAudioPriming && !sourceGlobalAudioClock
            ? av_rescale_q(-Int64(parameters.pointee.initial_padding), AVRational(num: 1, den: parameters.pointee.sample_rate), source.time_base) : 0
        var format: UnsafeMutablePointer<AVFormatContext>?
        try Self.check(avformat_alloc_output_context2(&format, nil, "mp4", nil))
        guard let format else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        var customIO: UnsafeMutablePointer<AVIOContext>?
        var options: OpaquePointer?
        var succeeded = false
        defer {
            av_dict_free(&options)
            if !succeeded {
                avformat_free_context(format)
                Self.freeIO(&customIO)
            }
        }
        guard let target = avformat_new_stream(format, nil) else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        try Self.check(avcodec_parameters_copy(target.pointee.codecpar, parameters))
        // hvc1 declares the out-of-band parameter sets required by native HEVC.
        target.pointee.codecpar.pointee.codec_tag = parameters.pointee.codec_id == AV_CODEC_ID_HEVC ? 0x31637668 : 0
        target.pointee.time_base = source.time_base
        target.pointee.avg_frame_rate = source.avg_frame_rate
        target.pointee.r_frame_rate = source.r_frame_rate
        target.pointee.sample_aspect_ratio = source.sample_aspect_ratio
        // movenc writes pasp from codec parameters, not AVStream. Matroska
        // can carry the authored sample aspect only on the latter.
        if parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO,
           source.sample_aspect_ratio.num > 0, source.sample_aspect_ratio.den > 0 {
            target.pointee.codecpar.pointee.sample_aspect_ratio = source.sample_aspect_ratio
        }
        target.pointee.disposition = source.disposition
        try Self.check(av_dict_copy(&target.pointee.metadata, source.metadata, 0))
        if let sideData = source.side_data {
            for index in 0..<Int(source.nb_side_data) {
                let value = sideData[index]
                guard let copy = av_packet_side_data_new(&target.pointee.codecpar.pointee.coded_side_data,
                                                        &target.pointee.codecpar.pointee.nb_coded_side_data,
                                                        value.type, value.size, 0) else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
                if value.size > 0 { copy.pointee.data.update(from: value.data, count: value.size) }
            }
        }
        guard let buffer = av_malloc(32 * 1_024)?.assumingMemoryBound(to: UInt8.self) else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        customIO = avio_alloc_context(buffer, 32 * 1_024, 1, Unmanaged.passUnretained(output).toOpaque(), nil, { opaque, buffer, count in
            guard let opaque else { return -Int32(EINVAL) }
            return Unmanaged<Output>.fromOpaque(opaque).takeUnretainedValue().write(buffer, count: count)
        }, nil)
        guard let customIO else { av_free(buffer); throw Failure.ffmpeg(-Int32(ENOMEM)) }
        format.pointee.pb = customIO
        format.pointee.flags |= AVFMT_FLAG_CUSTOM_IO
        format.pointee.avoid_negative_ts = AVFMT_AVOID_NEG_TS_DISABLED
        if dolbyVision != nil {
            // This version of movenc writes dvvC only at unofficial strictness.
            // Limit that setting to an already validated Profile 8 track.
            format.pointee.strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL
        }
        // Dolby's dac3/dec3 configuration comes from actual packets. An empty
        // header before parsing them cannot describe a decodable audio track.
        let delayedHeader = preservesAudioPriming || [AV_CODEC_ID_AC3, AV_CODEC_ID_EAC3].contains(parameters.pointee.codec_id)
        let flags = "+empty_moov+default_base_moof+frag_custom"
            + (preservesAudioPriming && !sourceGlobalAudioClock ? "" : "+frag_discont") + (delayedHeader ? "+delay_moov" : "")
            + (legacySource != nil || avcHigh10Source || writesColourDescription
                || [AV_CODEC_ID_AV1, AV_CODEC_ID_VP9].contains(parameters.pointee.codec_id) ? "+write_colr" : "")
        try Self.check(av_dict_set(&options, "movflags", flags, 0))
        try Self.check(av_dict_set(&options, "use_editlist", preservesAudioPriming ? "1" : "0", 0))
        if preservesAudioPriming {
            try Self.check(av_dict_set(&options, "movie_timescale", String(parameters.pointee.sample_rate), 0))
        }
        try Self.check(av_dict_set(&options, "video_track_timescale", "90000", 0))
        try Self.check(av_dict_set(&options, "fragment_index", String(initialFragmentIndex), 0))
        let headerResult = avformat_write_header(format, &options)
        avio_flush(customIO)
        if output.exceededLimit { throw Failure.outputTooLarge }
        try Self.check(headerResult)
        try Self.check(customIO.pointee.error)
        guard av_dict_count(options) == 0 else { throw Failure.ffmpeg(-Int32(EINVAL)) }
        initialization = output.take()
        if let ambient = hevcParameterSets?.ambientEnvironment {
            initialization = try NativeMediaInitializationReader(data: initialization).addingAmbientEnvironment(ambient)
            guard initialization.count <= maximumFragmentBytes else { throw Failure.outputTooLarge }
        }
        if authorsUntrimmedAAC {
            initialization = try NativeAACPriming.untrimmedInitialization(initialization)
        }
        outputTimeBase = target.pointee.time_base
        self.context = format
        self.io = customIO
        succeeded = true
    }

    deinit {
        if let context { avformat_free_context(context) }
        Self.freeIO(&io)
    }

    func append(_ source: UnsafePointer<AVPacket>) throws {
        try checkActive()
        guard !stagesUnpublishedVideo else { throw fail(.unsupportedTrack) }
        guard source.pointee.stream_index == sourceStreamIndex,
              source.pointee.size > 0, source.pointee.data != nil else { throw fail(.invalidPacket) }
        guard Int(source.pointee.size) <= maximumPacketBytes else { throw fail(.packetTooLarge) }
        let sideDataBytes: Int
        do { sideDataBytes = try Self.validatePacketMetadata(source.pointee) }
        catch { throw fail(.metadataTooLarge) }
        // frag_custom retains samples inside libavformat until the next flush.
        // Bound that queue too, not just bytes reaching the AVIO callback.
        let storage = Int(source.pointee.size).addingReportingOverflow(sideDataBytes + 128)
        guard !storage.overflow, storage.partialValue <= output.limit - pendingStorageBytes,
              pendingPacketCount < 65_536 else { throw fail(.outputTooLarge) }
        guard source.pointee.pts != Int64.min, source.pointee.dts != Int64.min,
              source.pointee.pts >= source.pointee.dts, source.pointee.duration >= 0,
              lastDecodeTime.map({ source.pointee.dts > $0 }) ?? true else { throw fail(.invalidTiming) }
        guard let context, let target = context.pointee.streams[0], let packet = av_packet_clone(source) else { throw fail(.ffmpeg(-Int32(ENOMEM))) }
        var ownedPacket: UnsafeMutablePointer<AVPacket>? = packet
        defer { av_packet_free(&ownedPacket) }
        if let hevcParameterSets {
            do {
                let bytes = UnsafeRawBufferPointer(start: packet.pointee.data, count: Int(packet.pointee.size))
                if let normalized = try hevcParameterSets.normalized(bytes, requiresDolbyVisionRPU: requiresDolbyVisionRPU,
                    hdr10Plus: hdr10Plus, startsFragment: pendingPacketCount == 0) {
                    try Self.check(av_packet_make_writable(packet))
                    normalized.withUnsafeBytes { bytes in
                        packet.pointee.data.update(from: bytes.bindMemory(to: UInt8.self).baseAddress!, count: bytes.count)
                    }
                    av_shrink_packet(packet, Int32(normalized.count))
                }
            } catch { throw fail(.invalidPacket) }
        }
        let decodeTime = source.pointee.dts
        for presentation in [true, false] {
            let value = presentation ? packet.pointee.pts : packet.pointee.dts
            let (shifted, overflow) = value.addingReportingOverflow(timestampOffset)
            guard !overflow, shifted >= minimumPacketTime else { throw fail(.invalidTiming) }
            if presentation { packet.pointee.pts = shifted } else { packet.pointee.dts = shifted }
        }
        av_packet_rescale_ts(packet, sourceTimeBase, target.pointee.time_base)
        guard packet.pointee.pts != Int64.min, packet.pointee.dts != Int64.min else { throw fail(.invalidTiming) }
        packet.pointee.stream_index = 0
        packet.pointee.pos = -1
        do {
            if !preservesAudioPriming || sourceGlobalPriming != nil || lastDecodeTime != nil {
                try Self.check(av_opt_set(context.pointee.priv_data, "movflags", "+frag_discont", 0))
            }
            try Self.check(av_write_frame(context, packet))
            try checkOutput()
        } catch {
            throw fail(output.exceededLimit ? .outputTooLarge : (error as? Failure) ?? .ffmpeg(-Int32(EIO)))
        }
        lastDecodeTime = decodeTime
        pendingStorageBytes += storage.partialValue
        pendingPacketCount += 1
        hasPendingPackets = true
    }

    /// The owner chooses safe video-keyframe/audio boundaries. Each result is
    /// committed before more packets arrive, rather than buffering a movie.
    func finishFragment() throws -> Data {
        try checkActive()
        guard hasPendingPackets, let context else { return Data() }
        do {
            if initialization.isEmpty {
                // With delay_moov the first flush publishes only the header;
                // its samples remain queued for the following fragment flush.
                try Self.check(av_write_frame(context, nil))
                avio_flush(io)
                try checkOutput()
                let header = output.take()
                guard !header.isEmpty, header.count <= 4 * 1_024 * 1_024 else { throw Failure.metadataTooLarge }
                if let priming = sourceGlobalPriming {
                    do { initialization = try NativeAACPriming.sourceGlobalInitialization(header, sampleRate: priming.rate, encoderDelay: priming.delay) }
                    catch { throw Failure.invalidTiming }
                } else { initialization = header }
            }
            try Self.check(av_write_frame(context, nil))
            avio_flush(io)
            try checkOutput()
        } catch {
            throw fail(output.exceededLimit ? .outputTooLarge : (error as? Failure) ?? .ffmpeg(-Int32(EIO)))
        }
        hasPendingPackets = false
        pendingStorageBytes = 0
        pendingPacketCount = 0
        let fragment = output.take()
        if preservesAudioPriming || authorsUntrimmedAAC {
            do { return try NativeAACPriming.addingDecoderPreroll(to: fragment, maximumBytes: output.limit) }
            catch NativeAACPriming.Failure.tooLarge { throw fail(.outputTooLarge) }
            catch { throw fail(.invalidTiming) }
        }
        return fragment
    }

    /// Returns the final media fragment; the optional random-access trailer
    /// isn't part of an HLS media segment.
    func finish() throws -> Data {
        let fragment = try finishFragment()
        guard let context else { throw fail(.finished) }
        do {
            try Self.check(av_write_trailer(context))
            avio_flush(io)
            try checkOutput()
        } catch {
            throw fail(output.exceededLimit ? .outputTooLarge : (error as? Failure) ?? .ffmpeg(-Int32(EIO)))
        }
        _ = output.take()
        isFinished = true
        return fragment
    }

    private func checkActive() throws {
        if let terminalFailure { throw terminalFailure }
        guard !isFinished else { throw Failure.finished }
        guard !isCancelled() else { throw fail(.cancelled) }
    }

    private func checkOutput() throws {
        if output.exceededLimit { throw Failure.outputTooLarge }
        if let io { try Self.check(io.pointee.error) }
    }

    @discardableResult private func fail(_ error: Failure) -> Failure {
        terminalFailure = error
        return error
    }

    private static func check(_ result: Int32) throws {
        if result < 0 { throw Failure.ffmpeg(result) }
    }

    private static func validateMetadata(_ stream: AVStream) throws {
        let limit = 1_024 * 1_024
        let parameters = stream.codecpar.pointee
        guard parameters.extradata_size >= 0, parameters.extradata_size <= limit,
              parameters.nb_coded_side_data >= 0, parameters.nb_coded_side_data <= 64,
              stream.nb_side_data >= 0, stream.nb_side_data <= 64,
              (parameters.extradata_size == 0 || parameters.extradata != nil),
              (parameters.nb_coded_side_data == 0 || parameters.coded_side_data != nil),
              (stream.nb_side_data == 0 || stream.side_data != nil),
              av_dict_count(stream.metadata) <= 128 else { throw Failure.metadataTooLarge }
        var bytes = Int(parameters.extradata_size)
        if let sideData = parameters.coded_side_data {
            for index in 0..<Int(parameters.nb_coded_side_data) {
                guard sideData[index].size >= 0, sideData[index].size <= limit - bytes,
                      sideData[index].size == 0 || sideData[index].data != nil else { throw Failure.metadataTooLarge }
                bytes += sideData[index].size
            }
        }
        if let sideData = stream.side_data {
            for index in 0..<Int(stream.nb_side_data) {
                guard sideData[index].size >= 0, sideData[index].size <= limit - bytes,
                      sideData[index].size == 0 || sideData[index].data != nil else { throw Failure.metadataTooLarge }
                bytes += sideData[index].size
            }
        }
        var entry: UnsafeMutablePointer<AVDictionaryEntry>?
        while let next = av_dict_get(stream.metadata, "", entry, AV_DICT_IGNORE_SUFFIX) {
            entry = next
            for value in [next.pointee.key, next.pointee.value] {
                guard let value else { throw Failure.metadataTooLarge }
                let length = strnlen(value, limit + 1)
                guard length < limit - bytes else { throw Failure.metadataTooLarge }
                bytes += length + 1
            }
        }
    }

    private static func validatePacketMetadata(_ packet: AVPacket) throws -> Int {
        let limit = 1_024 * 1_024
        guard packet.side_data_elems >= 0, packet.side_data_elems <= 64,
              packet.side_data_elems == 0 || packet.side_data != nil else { throw Failure.metadataTooLarge }
        var bytes = 0
        if let sideData = packet.side_data {
            for index in 0..<Int(packet.side_data_elems) {
                let value = sideData[index]
                guard value.size >= 0, value.size <= limit - bytes,
                      value.size == 0 || value.data != nil else { throw Failure.metadataTooLarge }
                bytes += value.size
            }
        }
        return bytes
    }

    private static func freeIO(_ io: inout UnsafeMutablePointer<AVIOContext>?) {
        if let io { av_free(io.pointee.buffer); io.pointee.buffer = nil }
        avio_context_free(&io)
    }
}
