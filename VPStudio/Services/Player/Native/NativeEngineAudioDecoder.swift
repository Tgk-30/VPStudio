import Accelerate
import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswresample
import os

/// Decodes one audio track to interleaved Float32 PCM sample buffers that
/// AVSampleBufferAudioRenderer plays directly.
///
/// Every codec FFmpeg's LGPL build decodes goes through here (AAC, AC-3,
/// E-AC-3 bed, TrueHD, DTS family, FLAC, Opus, Vorbis, ALAC, MP3, PCM).
/// Calibration notes:
/// - Channel order: FFmpeg's native order follows the WAVE channel mask, and
///   CoreAudio's channel bitmap uses the same bit positions (FL, FR, FC, LFE,
///   BL, BR, FLC, FRC, BC, SL, SR, …). Interleaving in mask order with a
///   bitmap layout is therefore exact, including 5.1(side) and 7.1.
/// - Encoder delay/priming and Opus pre-skip are removed by libavcodec from
///   packet side data before frames leave the decoder.
/// - After a seek, samples before the target are dropped with sample
///   precision, so audio and the first shown picture start together.
/// - Buffers are sample-contiguous. Container clocks are coarse (Matroska
///   counts milliseconds; an AAC frame lasts 21.333 ms), so stamping each
///   buffer from its packet time would overlap or gap by up to a millisecond
///   at every boundary, which the renderer plays as clicks and static. A
///   frame that lands within `continuityTolerance` of where the previous one
///   ended starts exactly there; a real gap or jump keeps its own time.
/// - A fold to fewer channels is normalised so the mixed surround can't
///   exceed full scale and clip.
/// - Frames are merged into buffers of at least `minimumBufferSeconds`. A
///   codec frame can be tiny (DTS 10.7 ms, TrueHD 0.83 ms); the renderer was
///   handed each one as its own buffer, up to 1,200 a second, and those are
///   the titles that played with static on the headset. KSPlayer's renderer
///   merged small frames for the same reason.
final class NativeEngineAudioDecoder {
    enum Failure: Error, Equatable { case unsupported(String), ffmpeg(Int32), allocation }

    /// Highest layouts CoreAudio's bitmap path renders reliably.
    /// Decoded sound is handed to the renderer as at most 5.1. On Apple Vision
    /// Pro an 8-channel (7.1) Float32 stream played silent while 6 channels
    /// played, so 7.1 (TrueHD Atmos beds, DTS-HD MA 7.1, FLAC 7.1) is folded to
    /// 5.1(side) by the resampler, which mixes the rear pair into the sides.
    /// Visible track names still say 7.1.
    static let maximumChannels: Int32 = 6
    /// FL FR FC LFE SL SR.
    static let fiveOneSideMask: UInt64 = 0x60F
    /// Largest timestamp disagreement treated as container rounding (seconds).
    /// Wider than container rounding (Matroska's whole milliseconds put a
    /// join at most ~1 ms off), narrower than any real gap: a 12 ms window
    /// swallowed a lost 10 ms Opus frame and kept the stream offset for the
    /// rest of the title.
    static let continuityTolerance = 0.002
    /// Shortest buffer handed to the renderer, except the last before a gap,
    /// a format change, a seek or the end.
    static let minimumBufferSeconds = 0.1

    let streamIndex: Int32
    let timeBase: AVRational
    /// E-AC-3: decode the independent substream only (NativeEAC3Substreams).
    private let decodesIndependentEAC3Only: Bool
    private var context: UnsafeMutablePointer<AVCodecContext>?
    private var frame: UnsafeMutablePointer<AVFrame>?
    private var resampler: OpaquePointer?
    private var outputLayout = AVChannelLayout()
    private var resamplerInput: (format: Int32, rate: Int32, layout: AVChannelLayout)?
    private var description: CMAudioFormatDescription?
    private var descriptionKey: (rate: Int32, channels: Int32, mask: UInt64)?
    /// Drop decoded audio that ends before this time (seconds), after a seek.
    var discardBefore: Double?
    /// Where the previous buffer ended, in samples at `rate`.
    private var continuation: (sample: Int64, rate: Int32)?
    /// Contiguous decoded sound not yet long enough to hand over.
    private var pending: Pending?

    private struct Pending {
        let startSample: Int64
        let rate: Int32
        let channels: Int32
        let mask: UInt64
        var samples: [Float]
        var frames: Int { samples.count / Int(channels) }
        var endSample: Int64 { startSample + Int64(frames) }
    }

    init(stream: UnsafeMutablePointer<AVStream>) throws {
        streamIndex = stream.pointee.index
        timeBase = stream.pointee.time_base
        // The renderer gets at most 5.1 (maximumChannels), which the independent
        // substream already is; its dependent frames only widen or replace channels.
        decodesIndependentEAC3Only = stream.pointee.codecpar?.pointee.codec_id == AV_CODEC_ID_EAC3
        guard let parameters = stream.pointee.codecpar,
              let codec = avcodec_find_decoder(parameters.pointee.codec_id) else {
            throw Failure.unsupported("no decoder")
        }
        guard let context = avcodec_alloc_context3(codec) else { throw Failure.allocation }
        self.context = context
        try Self.check(avcodec_parameters_to_context(context, parameters))
        context.pointee.pkt_timebase = stream.pointee.time_base
        context.pointee.thread_count = 0
        // Ask for the full channel set; DTS-HD MA and TrueHD otherwise decode only the core.
        context.pointee.request_sample_fmt = AV_SAMPLE_FMT_FLTP
        try Self.check(avcodec_open2(context, codec, nil))
        guard let frame = av_frame_alloc() else { throw Failure.allocation }
        self.frame = frame
    }

    deinit {
        avcodec_free_context(&context)
        av_frame_free(&frame)
        swr_free(&resampler)
        av_channel_layout_uninit(&outputLayout)
        if var input = resamplerInput?.layout { av_channel_layout_uninit(&input) }
    }

    /// Forget decoder state after a seek or track switch.
    func flush() {
        continuation = nil
        pending = nil
        if let context { avcodec_flush_buffers(context) }
        if let resampler { swr_close(resampler); swr_init(resampler) }
    }

    /// Feeds one packet (or nil to drain) and returns every buffer it produced.
    func decode(_ packet: UnsafeMutablePointer<AVPacket>?) throws -> [CMSampleBuffer] {
        guard let context, let frame else { return [] }
        var independent: UnsafeMutablePointer<AVPacket>?
        defer { av_packet_free(&independent) }
        if decodesIndependentEAC3Only, let packet, let data = packet.pointee.data, packet.pointee.size > 0,
           let kept = NativeEAC3Substreams.independentOnly(UnsafeRawBufferPointer(start: data, count: Int(packet.pointee.size))) {
            // Only dependent frames: nothing of the programme's own mix to decode.
            guard !kept.isEmpty else { return [] }
            independent = av_packet_alloc()
            guard let copy = independent, av_new_packet(copy, Int32(kept.count)) == 0,
                  av_packet_copy_props(copy, packet) == 0, let target = copy.pointee.data else { return [] }
            kept.withUnsafeBytes { target.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: kept.count) }
        }
        let sent = avcodec_send_packet(context, independent ?? packet)
        // A damaged packet is skipped, not fatal: keep the stream going.
        if sent < 0, sent != Self.AVERROR_EOF_VALUE, sent != -Int32(EAGAIN) { return [] }
        var output: [CMSampleBuffer] = []
        while true {
            let received = avcodec_receive_frame(context, frame)
            if received == -Int32(EAGAIN) || received == Self.AVERROR_EOF_VALUE { break }
            if received < 0 { break }
            defer { av_frame_unref(frame) }
            try append(frame, to: &output)
        }
        // Draining: nothing more will arrive to complete the last buffer.
        if packet == nil { try emitPending(to: &output) }
        return output
    }

    // MARK: Conversion

    /// Converts one decoded frame and adds it to the pending buffer, handing
    /// over whatever became long enough or can't be continued.
    private func append(_ frame: UnsafeMutablePointer<AVFrame>, to output: inout [CMSampleBuffer]) throws {
        let rate = frame.pointee.sample_rate
        guard rate >= 8_000, rate <= 384_000, frame.pointee.nb_samples > 0 else { return }
        var layout = AVChannelLayout()
        defer { av_channel_layout_uninit(&layout) }
        try Self.check(av_channel_layout_copy(&layout, &frame.pointee.ch_layout))
        if layout.nb_channels > Self.maximumChannels {
            // 7.1 and wider: fold to 5.1(side), the layout 5.1 sources use.
            av_channel_layout_uninit(&layout)
            try Self.check(av_channel_layout_from_mask(&layout, Self.fiveOneSideMask))
        } else if layout.order != AV_CHANNEL_ORDER_NATIVE {
            // Unordered or exotic layouts: fold to the standard layout for the count.
            let count = layout.nb_channels
            av_channel_layout_uninit(&layout)
            av_channel_layout_default(&layout, max(1, count))
        }
        try configureResampler(frame: frame, output: layout)
        guard let resampler else { return }

        let channels = Int(outputLayout.nb_channels)
        let capacity = Int(swr_get_out_samples(resampler, frame.pointee.nb_samples)) + 32
        guard capacity > 0, capacity < 1 << 22 else { return }
        var pcm = [Float](repeating: 0, count: capacity * channels)
        let produced: Int32 = pcm.withUnsafeMutableBytes { raw in
            var out: UnsafeMutablePointer<UInt8>? = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return withUnsafeMutablePointer(to: &out) { outPointer in
                let inputs = UnsafeMutableRawPointer(frame.pointee.extended_data)
                    .map { $0.assumingMemoryBound(to: Optional<UnsafePointer<UInt8>>.self) }
                return swr_convert(resampler, outPointer, Int32(capacity), inputs, frame.pointee.nb_samples)
            }
        }
        guard produced > 0 else { return }
        Self.limitToFullScale(&pcm, count: Int(produced) * channels)

        // Presentation time of the first produced sample.
        let pts = frame.pointee.best_effort_timestamp != Int64.min ? frame.pointee.best_effort_timestamp : frame.pointee.pts
        guard pts != Int64.min else { return }
        var start = Double(pts) * Double(timeBase.num) / Double(timeBase.den)
        var firstSample = 0
        var count = Int(produced)
        if let discard = discardBefore {
            let end = start + Double(count) / Double(rate)
            if end <= discard { return }
            if start < discard {
                firstSample = min(count, Int(((discard - start) * Double(rate)).rounded()))
                count -= firstSample
                start += Double(firstSample) / Double(rate)
            }
            discardBefore = nil
        }
        guard count > 0 else { return }
        var startSample = Int64((start * Double(rate)).rounded())
        if let continuation, continuation.rate == rate,
           abs(startSample - continuation.sample) <= Int64(Self.continuityTolerance * Double(rate)) {
            startSample = continuation.sample
        }
        continuation = (startSample + Int64(count), rate)

        let mask = outputLayout.u.mask
        let slice = pcm[(firstSample * channels)..<((firstSample + count) * channels)]
        let target = Int((Self.minimumBufferSeconds * Double(rate)).rounded(.up))
        // Decide without holding a second reference to the samples, or the
        // append below would copy the whole buffer for every codec frame.
        let continues = pending.map {
            $0.rate == rate && $0.channels == Int32(channels) && $0.mask == mask && $0.endSample == startSample
        } ?? false
        if continues {
            pending?.samples.append(contentsOf: slice)
        } else {
            // A gap, a jump or another format: what came before is complete.
            try emitPending(to: &output)
            var samples: [Float] = []
            samples.reserveCapacity((target + count) * channels)
            samples.append(contentsOf: slice)
            pending = Pending(startSample: startSample, rate: rate, channels: Int32(channels), mask: mask,
                              samples: samples)
        }
        if (pending?.frames ?? 0) >= target { try emitPending(to: &output) }
    }

    /// Lossy codecs overshoot full scale on loud peaks, and floating-point
    /// decoders pass the overshoot on. An integer output would saturate
    /// there; the headset's renderer is not known to, so samples are held to
    /// full scale here. Only samples beyond it change.
    static func limitToFullScale(_ samples: inout [Float], count: Int) {
        guard count > 0, count <= samples.count else { return }
        var peak: Float = 0
        samples.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            vDSP_maxmgv(base, 1, &peak, vDSP_Length(count))
            guard peak > 1 else { return }
            var low: Float = -1, high: Float = 1
            vDSP_vclip(base, 1, &low, &high, base, 1, vDSP_Length(count))
        }
        guard peak > 1 else { return }
        limiting.withLock { $0.buffers += 1; $0.peak = max($0.peak, peak) }
    }

    /// Frames limited since the last call, and the loudest sample seen
    /// before limiting (for the playback trace).
    static func takeLimiting() -> (buffers: Int, peak: Float) {
        limiting.withLock { state in
            defer { state = (0, 0) }
            return state
        }
    }

    private static let limiting = OSAllocatedUnfairLock<(buffers: Int, peak: Float)>(initialState: (0, 0))

    private func emitPending(to output: inout [CMSampleBuffer]) throws {
        guard let current = pending else { return }
        pending = nil
        let count = current.frames
        guard count > 0 else { return }
        let description = try formatDescription(rate: current.rate, channels: current.channels, mask: current.mask)
        let byteCount = current.samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        try Self.status(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block))
        guard let block else { throw Failure.allocation }
        try current.samples.withUnsafeBytes { raw in
            try Self.status(CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                                          offsetIntoDestination: 0, dataLength: byteCount))
        }
        var sample: CMSampleBuffer?
        let time = CMTime(value: CMTimeValue(current.startSample), timescale: CMTimeScale(current.rate))
        try Self.status(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
            dataBuffer: block, formatDescription: description, sampleCount: count, presentationTimeStamp: time,
            packetDescriptions: nil, sampleBufferOut: &sample))
        if let sample { output.append(sample) }
    }

    private func configureResampler(frame: UnsafeMutablePointer<AVFrame>, output: AVChannelLayout) throws {
        var desired = output
        let sameInput = resamplerInput.map { current -> Bool in
            var layout = current.layout
            return current.format == frame.pointee.format && current.rate == frame.pointee.sample_rate
                && av_channel_layout_compare(&layout, &frame.pointee.ch_layout) == 0
        } ?? false
        if sameInput, resampler != nil, av_channel_layout_compare(&outputLayout, &desired) == 0 { return }
        swr_free(&resampler)
        av_channel_layout_uninit(&outputLayout)
        try Self.check(av_channel_layout_copy(&outputLayout, &desired))
        var inputLayout = AVChannelLayout()
        try Self.check(av_channel_layout_copy(&inputLayout, &frame.pointee.ch_layout))
        if inputLayout.order == AV_CHANNEL_ORDER_UNSPEC {
            let count = inputLayout.nb_channels
            av_channel_layout_uninit(&inputLayout)
            av_channel_layout_default(&inputLayout, count)
        }
        try Self.check(swr_alloc_set_opts2(&resampler, &outputLayout, AV_SAMPLE_FMT_FLT, frame.pointee.sample_rate,
            &inputLayout, AVSampleFormat(rawValue: frame.pointee.format), frame.pointee.sample_rate, 0, nil))
        if outputLayout.nb_channels < inputLayout.nb_channels {
            // Float output is not normalised by default: a full-scale side
            // plus its rear would reach 1.7 and clip. Scale the fold instead.
            try Self.check(av_opt_set_double(UnsafeMutableRawPointer(resampler), "rematrix_maxval", 1, 0))
        }
        try Self.check(swr_init(resampler))
        if var previous = resamplerInput?.layout { av_channel_layout_uninit(&previous) }
        resamplerInput = (frame.pointee.format, frame.pointee.sample_rate, inputLayout)
    }

    private func formatDescription(rate: Int32, channels: Int32, mask: UInt64) throws -> CMAudioFormatDescription {
        if let description, let key = descriptionKey, key.rate == rate, key.channels == channels, key.mask == mask {
            return description
        }
        var asbd = AudioStreamBasicDescription(mSampleRate: Float64(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(channels) * 4,
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels) * 4, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0)
        var layout = Self.pcmChannelLayout(channels: channels, mask: mask)
        var created: CMAudioFormatDescription?
        try Self.status(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &created))
        guard let created else { throw Failure.allocation }
        description = created
        descriptionKey = (rate, channels, mask)
        return created
    }

    /// The layout for decoded PCM. Both 5.1 masks become the standard 5.1
    /// layout (L R C LFE Ls Rs), in FFmpeg's own channel order. As a bitmap,
    /// 5.1(side) (what the DTS and AC-3 decoders output) names its surrounds
    /// "surround direct": an unusual six-channel layout for the headset's
    /// spatial renderer to be handed, and static was reported on exactly
    /// these titles.
    static func pcmChannelLayout(channels: Int32, mask: UInt64) -> AudioChannelLayout {
        guard channels == 6, mask == 0x3F || mask == 0x60F else { return channelLayout(channels: channels, mask: mask) }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
        return layout
    }

    /// A CoreAudio layout whose channel order equals FFmpeg's native order.
    static func channelLayout(channels: Int32, mask: UInt64) -> AudioChannelLayout {
        var layout = AudioChannelLayout()
        switch channels {
        case 1 where mask == 0x4 || mask == 0: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        case 2 where mask == 0x3 || mask == 0: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        default:
            if mask != 0, mask.nonzeroBitCount == Int(channels), mask < (1 << 18) {
                layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
                layout.mChannelBitmap = AudioChannelBitmap(rawValue: UInt32(mask))
            } else {
                layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
            }
        }
        return layout
    }

    // MARK: Errors

    static let AVERROR_EOF_VALUE: Int32 = -541_478_725

    private static func check(_ code: Int32) throws { if code < 0 { throw Failure.ffmpeg(code) } }
    private static func status(_ code: OSStatus) throws { if code != noErr { throw Failure.ffmpeg(code) } }
}

