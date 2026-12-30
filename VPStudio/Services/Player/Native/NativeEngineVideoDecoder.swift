import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswscale

/// Decodes video the system renderer can't take compressed (VP9, AV1,
/// MPEG-2, MPEG-4 ASP, VC-1, VP8, Annex-B H.264/HEVC, …) into tagged
/// CVPixelBuffers. VideoToolbox does the work where it can (FFmpeg hwaccel;
/// for AV1 `NativeAV1HardwareDecoder`, which FFmpeg 6.1 lacks); otherwise
/// libavcodec/dav1d decode in software.
///
/// Calibration: 8-bit sources become NV12 and 9–16-bit sources become P010,
/// both in the source's own range. No scaling, no tone mapping. Colour
/// primaries, transfer, matrix, chroma siting, pixel aspect and HDR10 static
/// metadata are attached to every picture, so the system presents it exactly
/// as the compressed path would.
final class NativeEngineVideoDecoder {
    enum Failure: Error, Equatable { case unsupported(String), allocation, ffmpeg(Int32) }

    let streamIndex: Int32
    let timeBase: AVRational
    private(set) var isHardware = false
    private var context: UnsafeMutablePointer<AVCodecContext>?
    private var frame: UnsafeMutablePointer<AVFrame>?
    private var scaler: OpaquePointer?
    private var pool: CVPixelBufferPool?
    private var poolKey: (width: Int32, height: Int32, format: OSType)?
    private var description: CMVideoFormatDescription?
    private let metadata: NativeEngineFrameMetadata
    private let averageFrameDuration: CMTime
    private let deinterlacing: PlayerDeinterlacingMode
    private var deinterlacer: NativeEngineDeinterlacer?
    /// Pictures come from single fields, at times made between the file's own.
    var showsFields: Bool { deinterlacer != nil }
    /// AV1 on the headset's decoder, until its first error. dav1d is already
    /// open beside it, idle.
    private var av1: (any NativeAV1Hardware)?
    private var av1HasPicture = false
    /// Pictures since the system last took the session back; nil before that.
    private var av1SinceReopen: Int?
    /// A session taken back again before this many pictures ends hardware use,
    /// so losing it over and over can't refill the film over and over.
    static let av1PicturesBetweenReopenings = 240
    /// Hardware stopped inside a group of pictures: nothing decodes until the
    /// film is read again from the key packet before the picture on screen.
    private var needsRefill = false

    func takeRefillRequest() -> Bool {
        defer { needsRefill = false }
        return needsRefill
    }
    /// Why an AV1 film is on dav1d, once it is.
    private(set) var av1SoftwareReason: String?
    /// `isHardware` says that the hardware was asked for. FFmpeg goes over to software by itself where the hardware refuses
    /// a film, and says nothing: the first picture tells.
    private var knowsWhoDecodes = false
    /// Pictures before this time (seconds) are decoded but never queued.
    var discardBefore: Double?

    init(stream: UnsafeMutablePointer<AVStream>, hardwareDecodingEnabled: Bool = true,
         deinterlacing: PlayerDeinterlacingMode = .saved(), isoAmbient: Data? = nil,
         av1Hardware: (AVCodecParameters) throws -> any NativeAV1Hardware = {
             try NativeAV1HardwareDecoder.make($0)
         }) throws {
        self.deinterlacing = deinterlacing
        streamIndex = stream.pointee.index
        timeBase = stream.pointee.time_base
        guard let parameters = stream.pointee.codecpar else { throw Failure.unsupported("no parameters") }
        guard NativeEngineVideoFormat.dolbyVision(stream)?.requiresSystemRenderer != true else {
            throw NativeEngineVideoFormat.Failure.systemHDRRequired
        }
        metadata = NativeEngineFrameMetadata(stream: stream, isoAmbient: isoAmbient)
        let id = parameters.pointee.codec_id
        // Prefer dav1d for AV1 (FFmpeg's own AV1 decoder only does hardware).
        let codec = id == AV_CODEC_ID_AV1 ? (avcodec_find_decoder_by_name("libdav1d") ?? avcodec_find_decoder(id))
            : avcodec_find_decoder(id)
        guard let codec else {
            throw Failure.unsupported(avcodec_get_name(id).map { String(cString: $0) } ?? "codec")
        }
        guard let context = avcodec_alloc_context3(codec) else { throw Failure.allocation }
        self.context = context
        try Self.check(avcodec_parameters_to_context(context, parameters))
        context.pointee.pkt_timebase = stream.pointee.time_base
        if id == AV_CODEC_ID_HEVC { context.pointee.flags |= AV_CODEC_FLAG_COPY_OPAQUE }
        context.pointee.thread_count = 0
        context.pointee.thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE

        let interlaced = NativeEngineVideoFormat.isInterlaced(parameters.pointee)
        if interlaced, deinterlacing == .auto {
            deinterlacer = NativeEngineDeinterlacer(timeBase: stream.pointee.time_base,
                                                    sampleAspect: stream.pointee.sample_aspect_ratio)
        }
        // Interlaced sources decode in software so fields can be deinterlaced.
        if hardwareDecodingEnabled, Self.hardwareCapable(id), !interlaced {
            var device: UnsafeMutablePointer<AVBufferRef>?
            if av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0) >= 0, device != nil {
                context.pointee.hw_device_ctx = av_buffer_ref(device)
                av_buffer_unref(&device)
                context.pointee.get_format = { context, formats in
                    var cursor = formats
                    while let format = cursor?.pointee, format != AV_PIX_FMT_NONE {
                        if format == AV_PIX_FMT_VIDEOTOOLBOX { return format }
                        cursor = cursor?.advanced(by: 1)
                    }
                    return avcodec_default_get_format(context, formats)
                }
                isHardware = true
            }
        }
        try Self.check(avcodec_open2(context, codec, nil))
        guard let frame = av_frame_alloc() else { throw Failure.allocation }
        self.frame = frame

        let rate = stream.pointee.avg_frame_rate.num > 0 && stream.pointee.avg_frame_rate.den > 0
            ? stream.pointee.avg_frame_rate : stream.pointee.r_frame_rate
        averageFrameDuration = rate.num > 0 && rate.den > 0
            ? CMTime(value: CMTimeValue(rate.den), timescale: rate.num) : CMTime(value: 1, timescale: 24)
        if id == AV_CODEC_ID_AV1 {
            do {
                guard hardwareDecodingEnabled || NativeAV1HardwareDecoder.ignoresSetting else { throw NativeAV1Refusal.film("hardware decoding is off") }
                av1 = try av1Hardware(parameters.pointee)
                isHardware = true
            } catch { useSoftwareAV1(error) }
        }
    }

    deinit {
        avcodec_free_context(&context)
        av_frame_free(&frame)
        sws_freeContext(scaler)
    }

    static func hardwareCapable(_ id: AVCodecID) -> Bool {
        [AV_CODEC_ID_H264, AV_CODEC_ID_HEVC, AV_CODEC_ID_MPEG1VIDEO, AV_CODEC_ID_MPEG2VIDEO, AV_CODEC_ID_MPEG4,
         AV_CODEC_ID_H263, AV_CODEC_ID_PRORES, AV_CODEC_ID_VP9].contains(id)
    }

    func flush() {
        if let context { avcodec_flush_buffers(context) }
        deinterlacer?.reset()
        av1?.flush()
    }

    private func useSoftwareAV1(_ reason: Error) {
        av1 = nil
        isHardware = false
        av1SoftwareReason = "\(reason)"
        PlaybackTrace.emit("av1 decoder software reason=\(reason) after=\(av1HasPicture ? "pictures" : "nothing")")
    }

    /// The hardware's picture for one AV1 packet, or nil when dav1d has to take
    /// the packet: hardware was never used, or this packet ended its use.
    private func hardwareAV1(_ packet: UnsafeMutablePointer<AVPacket>,
                             _ frame: UnsafeMutablePointer<AVFrame>) throws -> [CMSampleBuffer]? {
        guard let av1 else { return nil }
        do {
            guard try av1.decode(packet, into: frame) else { return [] }
        } catch {
            if (error as? NativeAV1Refusal)?.isSessionLost == true, av1SinceReopen ?? .max >= Self.av1PicturesBetweenReopenings {
                PlaybackTrace.emit("av1 decoder hardware reopens reason=\(error)")
                av1.reopen()
                av1SinceReopen = 0
                needsRefill = true
                return []
            }
            useSoftwareAV1(error)
            // On a key packet dav1d takes over where it stands. Inside a group
            // it has none of the pictures this one builds on.
            guard packet.pointee.flags & AV_PKT_FLAG_KEY == 0, av1HasPicture else { return nil }
            needsRefill = true
            return []
        }
        defer { av_frame_unref(frame) }
        if let count = av1SinceReopen { av1SinceReopen = count + 1 }
        if !av1HasPicture {
            av1HasPicture = true
            PlaybackTrace.emit("av1 decoder hardware first picture \(frame.pointee.width)x\(frame.pointee.height)")
        }
        return try picture(frame).map { [$0] } ?? []
    }

    /// Feeds one packet (nil drains) and returns every picture produced.
    func decode(_ packet: UnsafeMutablePointer<AVPacket>?) throws -> [CMSampleBuffer] {
        guard let context, let frame else { return [] }
        if let packet, let pictures = try hardwareAV1(packet, frame) { return pictures }
        let sent = metadata.send(packet, to: context)
        if sent < 0, sent != NativeEngineAudioDecoder.AVERROR_EOF_VALUE, sent != -Int32(EAGAIN) { return [] }
        var output: [CMSampleBuffer] = []
        while true {
            let received = avcodec_receive_frame(context, frame)
            if received < 0 { break }
            defer { av_frame_unref(frame) }
            let interlacedPicture = frame.pointee.flags & AV_FRAME_FLAG_INTERLACED != 0
            if interlacedPicture, deinterlacing == .auto, deinterlacer == nil {
                deinterlacer = NativeEngineDeinterlacer(timeBase: timeBase, sampleAspect: frame.pointee.sample_aspect_ratio)
            }
            if let deinterlacer {
                if frame.pointee.best_effort_timestamp != Int64.min { frame.pointee.pts = frame.pointee.best_effort_timestamp }
                if frame.pointee.duration <= 0, timeBase.num > 0, timeBase.den > 0 {
                    let scale = AVRational(num: 1, den: averageFrameDuration.timescale)
                    frame.pointee.duration = av_rescale_q(averageFrameDuration.value, scale, timeBase)
                }
                do {
                    try deinterlacer.process(frame) { field in
                        if let sample = try picture(field, timeBase: deinterlacer.outputTimeBase) { output.append(sample) }
                    }
                } catch {
                    // A filter failure must not blank the picture: show the frame as decoded.
                    deinterlacer.reset()
                    if let sample = try picture(frame) { output.append(sample) }
                }
            } else if let sample = try picture(frame) { output.append(sample) }
        }
        if packet == nil, let deinterlacer {
            try deinterlacer.finish { field in
                if let sample = try picture(field, timeBase: deinterlacer.outputTimeBase) { output.append(sample) }
            }
        }
        return output
    }

    // MARK: Pictures

    private func picture(_ frame: UnsafeMutablePointer<AVFrame>, timeBase override: AVRational? = nil) throws -> CMSampleBuffer? {
        let timeBase = override ?? self.timeBase
        // Filter output carries pts only; decoder output prefers the best-effort estimate.
        let pts = override == nil && frame.pointee.best_effort_timestamp != Int64.min
            ? frame.pointee.best_effort_timestamp : frame.pointee.pts
        guard pts != Int64.min, timeBase.den > 0 else { return nil }
        let time = NativeEngineSamples.time(pts, timeBase)
        guard time.isValid else { return nil }
        if let discard = discardBefore {
            if time.seconds < discard - 0.001 { return nil }
            discardBefore = nil
        }

        if !knowsWhoDecodes, av1 == nil, av1SoftwareReason == nil {
            knowsWhoDecodes = true
            let made = frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue
            PlaybackTrace.emit("video decoder first picture \(frame.pointee.width)x\(frame.pointee.height) "
                + "asked=\(isHardware ? "hardware" : "software") made=\(made ? "hardware" : "software")")
        }
        let buffer: CVPixelBuffer
        if frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue, let raw = frame.pointee.data.3 {
            buffer = Unmanaged<CVPixelBuffer>.fromOpaque(UnsafeRawPointer(raw)).takeUnretainedValue()
        } else {
            guard let converted = try softwarePicture(frame) else { return nil }
            buffer = converted
        }
        metadata.attach(frame, to: buffer)
        // Off and filter failures keep both fields, not a false progressive tag.
        if frame.pointee.flags & AV_FRAME_FLAG_INTERLACED != 0 {
            let topFirst = frame.pointee.flags & AV_FRAME_FLAG_TOP_FIELD_FIRST != 0
            CVBufferSetAttachment(buffer, kCVImageBufferFieldCountKey, 2 as CFNumber, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferFieldDetailKey, topFirst ? kCVImageBufferFieldDetailTemporalTopFirst
                                  : kCVImageBufferFieldDetailTemporalBottomFirst, .shouldPropagate)
        } else {
            CVBufferSetAttachment(buffer, kCVImageBufferFieldCountKey, 1 as CFNumber, .shouldPropagate)
            CVBufferRemoveAttachment(buffer, kCVImageBufferFieldDetailKey)
        }

        if description == nil || !NativeEngineFrameMetadata.matches(description!, imageBuffer: buffer) {
            var created: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                               formatDescriptionOut: &created) == noErr else { return nil }
            description = created
        }
        guard let description else { return nil }
        var duration = NativeEngineSamples.time(frame.pointee.duration, timeBase, allowZero: false)
        if !duration.isValid { duration = averageFrameDuration }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
            formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        NativeEngineFrameMetadata.attachDynamicData(from: buffer, to: sample)
        return sample
    }

    /// Packs a software picture into NV12 (8-bit) or P010 (high bit depth).
    private func softwarePicture(_ frame: UnsafeMutablePointer<AVFrame>) throws -> CVPixelBuffer? {
        let width = frame.pointee.width, height = frame.pointee.height
        guard width > 0, height > 0, let descriptor = av_pix_fmt_desc_get(AVPixelFormat(rawValue: frame.pointee.format)) else {
            return nil
        }
        let highDepth = descriptor.pointee.comp.0.depth > 8
        let full = metadata.fullRange(frame.pointee)
        let cvFormat: OSType = highDepth
            ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            : (full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let target = highDepth ? AV_PIX_FMT_P010LE : AV_PIX_FMT_NV12

        if poolKey.map({ $0.width != width || $0.height != height || $0.format != cvFormat }) ?? true {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: cvFormat, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary,
                                    attributes as CFDictionary, &created)
            pool = created
            poolKey = (width, height, cvFormat)
        }
        guard let pool else { throw Failure.allocation }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess, let output else {
            throw Failure.allocation
        }
        // Full-range flags keep swscale from expanding or compressing levels.
        scaler = sws_getCachedContext(scaler, width, height, AVPixelFormat(rawValue: frame.pointee.format),
                                      width, height, target, SWS_POINT | SWS_ACCURATE_RND | SWS_BITEXACT, nil, nil, nil)
        guard let scaler else { throw Failure.unsupported("conversion") }
        let table = sws_getCoefficients(SWS_CS_DEFAULT)
        _ = sws_setColorspaceDetails(scaler, table, full ? 1 : 0, table, full ? 1 : 0, 0, 1 << 16, 1 << 16)

        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        var destinations: [UnsafeMutablePointer<UInt8>?] = [
            CVPixelBufferGetBaseAddressOfPlane(output, 0)?.assumingMemoryBound(to: UInt8.self),
            CVPixelBufferGetBaseAddressOfPlane(output, 1)?.assumingMemoryBound(to: UInt8.self), nil, nil,
        ]
        var strides: [Int32] = [Int32(CVPixelBufferGetBytesPerRowOfPlane(output, 0)),
                                Int32(CVPixelBufferGetBytesPerRowOfPlane(output, 1)), 0, 0]
        let sources: [UnsafePointer<UInt8>?] = [frame.pointee.data.0, frame.pointee.data.1, frame.pointee.data.2,
                                                frame.pointee.data.3].map { $0.map { UnsafePointer($0) } }
        let sourceStrides = [frame.pointee.linesize.0, frame.pointee.linesize.1, frame.pointee.linesize.2, frame.pointee.linesize.3]
        let rows = sws_scale(scaler, sources, sourceStrides, 0, height, &destinations, &strides)
        guard rows == height else { throw Failure.unsupported("conversion rows \(rows)") }
        return output
    }

    private static func check(_ code: Int32) throws { if code < 0 { throw Failure.ffmpeg(code) } }
}

/// Compressed packets waiting for the decode thread. Bounded by bytes so a
/// slow software decode can't make the demuxer stop feeding audio.
final class NativeEnginePacketQueue: @unchecked Sendable {
    private let lock = NSCondition()
    private var packets: [(generation: UInt64, packet: UnsafeMutablePointer<AVPacket>)] = []
    private var bytes = 0
    private var generation: UInt64 = 0
    private var ended = false
    private var stopped = false

    deinit { clear() }

    var byteCount: Int { lock.withLock { bytes } }

    func append(_ packet: UnsafeMutablePointer<AVPacket>, generation: UInt64) {
        guard let copy = av_packet_clone(packet) else { return }
        lock.withLock {
            guard generation == self.generation else { var p: UnsafeMutablePointer<AVPacket>? = copy; av_packet_free(&p); return }
            packets.append((generation, copy))
            bytes += Int(copy.pointee.size)
            lock.broadcast()
        }
    }

    func markEnded(generation: UInt64) { lock.withLock { if generation == self.generation { ended = true; lock.broadcast() } } }

    /// Blocks until a packet, the end of the stream, a reset or stop.
    /// Returns (nil, true) at the end of the stream.
    func next(generation: UInt64) -> (packet: UnsafeMutablePointer<AVPacket>?, ended: Bool, stale: Bool) {
        lock.lock(); defer { lock.unlock() }
        while true {
            if stopped || generation != self.generation { return (nil, false, true) }
            if !packets.isEmpty {
                let item = packets.removeFirst()
                bytes -= Int(item.packet.pointee.size)
                return (item.packet, false, false)
            }
            if ended { return (nil, true, false) }
            lock.wait(until: Date().addingTimeInterval(0.25))
        }
    }

    @discardableResult
    func reset() -> UInt64 {
        lock.withLock {
            freeAll()
            ended = false
            generation &+= 1
            lock.broadcast()
            return generation
        }
    }

    var currentGeneration: UInt64 { lock.withLock { generation } }

    func stop() { lock.withLock { stopped = true; freeAll(); lock.broadcast() } }

    private func clear() { lock.withLock { freeAll() } }

    private func freeAll() {
        for item in packets { var p: UnsafeMutablePointer<AVPacket>? = item.packet; av_packet_free(&p) }
        packets.removeAll()
        bytes = 0
    }
}
