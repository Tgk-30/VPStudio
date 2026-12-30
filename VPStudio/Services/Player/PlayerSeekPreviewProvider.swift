import Foundation
import AVFoundation
import CoreGraphics
import Libavcodec
import Libavformat
import Libavutil
import Libswscale

/// Generates and caches scrub-preview thumbnails for one playback source.
///
/// Reuse the system generator for ordinary local assets. Matroska and AVI
/// need a separate, bounded local demux because the system generator can't
/// open their files even when VPStudio can play them.
///
/// A native remux supplies only its already-buffered picture bytes. This path
/// never constructs an AVURLAsset or requests a missing fragment.
///
/// Frames cross back to the caller as JPEG `Data`, never as a `CGImage`, so no
/// non-`Sendable` value escapes the actor.
actor PlayerSeekPreviewProvider {
    private let asset: AVURLAsset?
    private var boundInput: (any NativeSourceInput)?
    private weak var nativeSession: NativeMediaVODSession?
    private let localContainer: NativeMediaInput.Container?
    private let localPin = NativeMediaFileReader.RepresentationPin()
    private let decodeOverride: (@Sendable (TimeInterval) async -> Data?)?
    private var pending: (id: UUID, worker: Task<Data?, Never>)?
    private var cache: [TimeInterval: Data] = [:]

    init(asset: AVURLAsset, decode: (@Sendable (TimeInterval) async -> Data?)? = nil) {
        self.asset = asset
        localContainer = PlayerSeekPreviewPolicy.localThumbnailContainer(for: asset.url)
        decodeOverride = decode
    }

    init(bound stream: StreamInfo) {
        asset = nil
        boundInput = stream.sourceInput
        localContainer = NativeEngineSource.container(for: stream)
        decodeOverride = nil
    }

    init(bufferedBy session: NativeMediaVODSession) {
        asset = nil
        nativeSession = session
        localContainer = nil
        decodeOverride = nil
    }

    /// Returns a cached frame for the bucket without generating one.
    func cachedFrame(at bucket: TimeInterval) -> Data? {
        cache[bucket]
    }

    /// Returns the frame for `bucket`, generating it if necessary.
    ///
    /// Returns `nil` when generation fails or the task is cancelled — every
    /// caller must have a fallback, which here is the time + chapter chip.
    func frame(at bucket: TimeInterval) async -> Data? {
        guard boundInput != nil || asset?.url.isFileURL == true || nativeSession != nil,
              bucket.isFinite, (0...86_400).contains(bucket), !Task.isCancelled else { return nil }
        if let cached = cache[bucket] { return cached }

        let previous = pending?.worker
        previous?.cancel()
        let id = UUID()
        let worker = Task<Data?, Never> {
            // Returning to a bucket whose decode is unwinding must queue a
            // replacement, not treat that cancelled job as a cache miss.
            // Only decode after earlier work has released its resources.
            _ = await previous?.value
            guard !Task.isCancelled else { return nil }
            return await self.decodeFrame(at: bucket)
        }
        pending = (id, worker)
        let data = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard pending?.id == id else { return nil }
        pending = nil
        guard let data, !Task.isCancelled else { return nil }
        cache[bucket] = data
        evictIfNeeded(around: bucket)
        return data
    }

    private func decodeFrame(at bucket: TimeInterval) async -> Data? {
        if let decodeOverride { return await decodeOverride(bucket) }
        if let boundInput {
            guard let container = localContainer, container != .hls, let reader = try? boundInput.makeReader() else { return nil }
            let disc = (boundInput as? NativeDiscInput)?.timeline
            let worker = Task.detached(priority: .utility) {
                try? ScrubFrame.jpeg(reader: .init(reader), container: container, time: bucket, presentationShift: nil,
                                     disc: disc)
            }
            return await withTaskCancellationHandler { await worker.value } onCancel: {
                worker.cancel()
                reader.cancel()
            }
        }
        guard let asset else {
            guard let fragment = nativeSession?.cachedScrubFragment(at: bucket) else { return nil }
            let worker = Task.detached(priority: .utility) {
                try? ScrubFrame.jpeg(fragment: fragment, time: bucket)
            }
            return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        }
        if let localContainer {
            let worker = Task.detached(priority: .utility) { [url = asset.url, localPin] in
                return try? ScrubFrame.jpeg(url: url, pin: localPin, container: localContainer, time: bucket)
            }
            return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        }

        // AVFoundation cancels every request on a generator. Make that
        // cancellation local to the retired job, never to the next bucket.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: PlayerSeekPreviewPolicy.seekToleranceSeconds, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        generator.maximumSize = CGSize(width: PlayerSeekPreviewPolicy.targetWidth, height: PlayerSeekPreviewPolicy.targetWidth)
        return await generateJPEG(generator, at: CMTime(seconds: bucket, preferredTimescale: 600))
    }

    private func evictIfNeeded(around bucket: TimeInterval) {
        let stale = PlayerSeekPreviewPolicy.bucketsToEvict(
            cached: Array(cache.keys),
            around: bucket
        )
        for key in stale {
            cache.removeValue(forKey: key)
        }
    }

    private func generateJPEG(_ generator: AVAssetImageGenerator, at time: CMTime) async -> Data? {
        let box = SeekPreviewGenerationBox(generator: generator)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let didStart = box.start(times: [NSValue(time: time)]) { _, image, _, result, _ in
                    guard result == .succeeded, let image else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: FrameCaptureService.encodeJPEG(image))
                }
                if !didStart {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Gives either surface a bucket and decoder. Only a bound input may
/// request fresh remote bytes, via its own independent bounded reader.
@MainActor
struct PlayerSeekPreviewInput {
    let provider: PlayerSeekPreviewProvider
    private let resolveBucket: (TimeInterval, TimeInterval) -> TimeInterval?

    init(bound stream: StreamInfo) {
        provider = PlayerSeekPreviewProvider(bound: stream)
        resolveBucket = { PlayerSeekPreviewPolicy.bucket(for: $0, duration: $1) }
    }

    init(local url: URL) {
        provider = PlayerSeekPreviewProvider(asset: AVURLAsset(url: url))
        resolveBucket = { PlayerSeekPreviewPolicy.bucket(for: $0, duration: $1) }
    }

    init(bufferedBy session: NativeMediaVODSession) {
        provider = PlayerSeekPreviewProvider(bufferedBy: session)
        resolveBucket = { [weak session] time, _ in session?.scrubPreviewBucket(at: time) }
    }

    func bucket(at time: TimeInterval, duration: TimeInterval,
                episodeInterval: Range<TimeInterval>? = nil) -> TimeInterval? {
        guard let bucket = resolveBucket(time, duration) else { return nil }
        if let episodeInterval {
            // A bucket rounds the requested time, and its decoder may land
            // within a tolerance of that rounded time. Near a cut, show
            // the time and chapter instead of a neighboring episode's frame.
            let margin = PlayerSeekPreviewPolicy.seekToleranceSeconds + 1.0 / 600.0
            guard episodeInterval.contains(time), episodeInterval.contains(bucket - margin),
                  episodeInterval.contains(bucket + margin) else { return nil }
        }
        return bucket
    }

    func image(at bucket: TimeInterval) async -> CGImage? {
        var data = await provider.cachedFrame(at: bucket)
        if data == nil {
            do { try await Task.sleep(for: PlayerSeekPreviewPolicy.settleInterval) }
            catch { return nil }
            guard !Task.isCancelled else { return nil }
            data = await provider.frame(at: bucket)
        }
        guard let data, !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .userInitiated) {
            autoreleasepool { SecureArtworkImagePolicy.decodedThumbnail(from: data) }
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}

private enum ScrubFrame {
    enum Failure: Error { case budget }
    static let maximumReadBytes = 12 * 1_024 * 1_024
    static let maximumPackets = 384
    static let maximumPixels: Int64 = 4_096 * 2_160

    /// Same pinned, protocol-free demux path as playback, with its own much
    /// smaller read budget. It never sees the live item's reader or URL headers.
    final class Reader: NativeMediaByteReader, @unchecked Sendable {
        let source: any NativeMediaByteReader
        let deadline = ContinuousClock.now + .milliseconds(900)
        private var remaining = ScrubFrame.maximumReadBytes

        init(_ source: any NativeMediaByteReader) { self.source = source }

        func check() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.budget }
        }

        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            try check()
            guard count <= remaining else { throw Failure.budget }
            let amount = try source.read(into: buffer, count: count)
            remaining -= amount
            return amount
        }

        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            try check()
            return try source.seek(to: offset, relativeTo: origin)
        }

        func size() throws -> Int64 { try check(); return try source.size() }
        func cancel() { source.cancel() }
    }

    /// The demuxer is the only caller of read/seek. There is no file, URL,
    /// producer, or asynchronous work to cancel in this in-memory reader.
    private final class BufferedReader: NativeMediaByteReader, @unchecked Sendable {
        private let data: Data
        private var position = 0

        init(_ fragment: NativeMediaVODSession.CachedScrubFragment) {
            data = fragment.initialization + fragment.media
        }

        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            let bytes = min(count, data.count - position)
            guard bytes > 0 else { return 0 }
            data.copyBytes(to: buffer, from: position..<(position + bytes))
            position += bytes
            return bytes
        }

        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            let base: Int
            switch origin {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = position
            case SEEK_END: base = data.count
            default: throw NativeMediaFileReader.Failure.invalidSeek
            }
            let (target, overflow) = Int64(base).addingReportingOverflow(offset)
            guard !overflow, (0...Int64(data.count)).contains(target) else {
                throw NativeMediaFileReader.Failure.invalidSeek
            }
            position = Int(target)
            return target
        }

        func size() throws -> Int64 { Int64(data.count) }
        func cancel() {}
    }

    static func jpeg(url: URL, pin: NativeMediaFileReader.RepresentationPin,
                     container: NativeMediaInput.Container, time: TimeInterval) throws -> Data? {
        try Task.checkCancellation()
        let reader = Reader(try NativeMediaFileReader(url: url, representationPin: pin))
        return try jpeg(reader: reader, container: container, time: time, presentationShift: nil)
    }

    static func jpeg(fragment: NativeMediaVODSession.CachedScrubFragment, time: TimeInterval) throws -> Data? {
        try Task.checkCancellation()
        return try jpeg(reader: Reader(BufferedReader(fragment)), container: .isoBaseMedia, time: time,
                        presentationShift: fragment.presentationShift)
    }

    static func jpeg(reader: Reader, container: NativeMediaInput.Container,
                             time: TimeInterval, presentationShift: TimeInterval?, disc: NativeDiscTimeline? = nil) throws -> Data? {
        let input = try NativeMediaInput(reader: reader, container: container)
        return try input.withContext { format in
            guard let streams = format.pointee.streams else { return nil }
            let videos = (0..<Int(format.pointee.nb_streams)).compactMap { streams[$0] }.filter {
                $0.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_VIDEO
                    && $0.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
            }
            guard videos.count == 1, let stream = videos.first, let codec = stream.pointee.codecpar,
                  [AV_CODEC_ID_H264, AV_CODEC_ID_HEVC, AV_CODEC_ID_VP8, AV_CODEC_ID_VP9, AV_CODEC_ID_MPEG4].contains(codec.pointee.codec_id),
                  (1...4_096).contains(codec.pointee.width), (1...4_096).contains(codec.pointee.height),
                  Int64(codec.pointee.width) * Int64(codec.pointee.height) <= maximumPixels,
                  let implementation = avcodec_find_decoder(codec.pointee.codec_id) else { return nil }
            let excludedSideData = [AV_PKT_DATA_DOVI_CONF, AV_PKT_DATA_MASTERING_DISPLAY_METADATA, AV_PKT_DATA_CONTENT_LIGHT_LEVEL,
                                    AV_PKT_DATA_STEREO3D, AV_PKT_DATA_SPHERICAL, AV_PKT_DATA_DISPLAYMATRIX]
            guard (0...64).contains(codec.pointee.nb_coded_side_data),
                  codec.pointee.nb_coded_side_data == 0 || codec.pointee.coded_side_data != nil,
                  !excludedSideData.contains(where: { type in
                      av_stream_get_side_data(stream, type, nil) != nil
                          || (0..<Int(codec.pointee.nb_coded_side_data)).contains {
                              codec.pointee.coded_side_data?[$0].type == type
                          }
                  }) else { return nil }
            let base = av_q2d(stream.pointee.time_base)
            // Fragment PTS already use the source-global clock plus the
            // remuxer's shift. An isolated fragment's start_time is NOT the
            // origin of the feature-length movie.
            let item = disc?.segment(at: time)
            let discShift = item.map { Double($0.item.input - $0.item.start) / 45_000 }
            let origin = discShift ?? presentationShift ?? (format.pointee.start_time == Int64.min
                ? 0 : Double(format.pointee.start_time) / Double(AV_TIME_BASE))
            let target = (time + origin) / base
            guard base.isFinite, base > 0, target.isFinite, abs(target) < Double(Int64.max / 2) else { return nil }
            let index = stream.pointee.index
            if let disc, let item {
                // Repeated clips can carry identical PTS. Stay within the
                // selected play item or fall back to the time-only preview.
                let position = max(item.bytes.lowerBound, disc.position(at: time - 2))
                guard av_seek_frame(format, -1, position, AVSEEK_FLAG_BYTE) >= 0 else { return nil }
            } else if presentationShift == nil {
                let ticks = Int64(target.rounded(.down))
                guard avformat_seek_file(format, index, Int64.min, ticks, ticks, 0) >= 0 else { return nil }
            }

            var decoder = avcodec_alloc_context3(implementation)
            var frame = av_frame_alloc()
            var packet = av_packet_alloc()
            defer { avcodec_free_context(&decoder); av_frame_free(&frame); av_packet_free(&packet) }
            guard let decoder, let frame, let packet,
                  avcodec_parameters_to_context(decoder, codec) >= 0 else { return nil }
            decoder.pointee.thread_count = 1
            decoder.pointee.max_pixels = maximumPixels
            guard avcodec_open2(decoder, implementation, nil) >= 0 else { return nil }

            for _ in 0..<maximumPackets {
                try reader.check()
                let read = av_read_frame(format, packet)
                defer { av_packet_unref(packet) }
                let end = read == -541_478_725 // AVERROR_EOF isn't imported by Swift.
                guard read >= 0 || end else { return nil }
                if !end {
                    guard packet.pointee.stream_index == index else { continue }
                    if let item, !item.bytes.contains(packet.pointee.pos) { return nil }
                    guard packet.pointee.size > 0, packet.pointee.size <= 8 * 1_024 * 1_024 else { return nil }
                }
                guard avcodec_send_packet(decoder, end ? nil : packet) >= 0 else { return nil }
                while avcodec_receive_frame(decoder, frame) >= 0 {
                    defer { av_frame_unref(frame) }
                    try reader.check()
                    let stamp = frame.pointee.best_effort_timestamp
                    guard stamp != Int64.min else { continue }
                    let clock = item == nil ? stamp : stamp & 0x1_FFFF_FFFF
                    let delta = Double(clock) * base - origin - time
                    if delta < -0.001 { continue }
                    guard delta <= PlayerSeekPreviewPolicy.seekToleranceSeconds else { return nil }
                    return image(frame, streamAspect: stream.pointee.sample_aspect_ratio,
                                 allowsTenBitSDR: codec.pointee.codec_id == AV_CODEC_ID_HEVC)
                        .flatMap { FrameCaptureService.encodeJPEG($0) }
                }
                if end { return nil }
            }
            return nil
        }
    }

    private static func image(_ frame: UnsafeMutablePointer<AVFrame>, streamAspect: AVRational,
                              allowsTenBitSDR: Bool) -> CGImage? {
        let value = frame.pointee
        // Only ordinary SDR 4:2:0 here. The preview must not show misleading
        // color or an untransformed spatial/rotated picture.
        let supportedFormat = [AV_PIX_FMT_YUV420P.rawValue, AV_PIX_FMT_YUVJ420P.rawValue].contains(value.format)
            || (allowsTenBitSDR && value.format == AV_PIX_FMT_YUV420P10LE.rawValue
                && [AVCOL_PRI_UNSPECIFIED, AVCOL_PRI_BT709, AVCOL_PRI_BT470BG, AVCOL_PRI_SMPTE170M].contains(value.color_primaries))
        guard (1...4_096).contains(value.width), (1...4_096).contains(value.height),
              Int64(value.width) * Int64(value.height) <= maximumPixels,
              value.flags & (AV_FRAME_FLAG_CORRUPT | AV_FRAME_FLAG_INTERLACED) == 0,
              value.decode_error_flags == 0,
              supportedFormat,
              [AVCOL_TRC_UNSPECIFIED, AVCOL_TRC_BT709, AVCOL_TRC_SMPTE170M, AVCOL_TRC_IEC61966_2_1].contains(value.color_trc),
              [AVCOL_SPC_UNSPECIFIED, AVCOL_SPC_BT709, AVCOL_SPC_BT470BG, AVCOL_SPC_SMPTE170M].contains(value.colorspace),
              ![AV_FRAME_DATA_DISPLAYMATRIX, AV_FRAME_DATA_STEREO3D, AV_FRAME_DATA_SPHERICAL,
                AV_FRAME_DATA_DOVI_METADATA, AV_FRAME_DATA_MASTERING_DISPLAY_METADATA,
                AV_FRAME_DATA_CONTENT_LIGHT_LEVEL].contains(where: { av_frame_get_side_data(frame, $0) != nil }) else { return nil }
        let frameAspect = av_q2d(value.sample_aspect_ratio)
        let fallbackAspect = av_q2d(streamAspect)
        let aspect = frameAspect.isFinite && frameAspect > 0 ? frameAspect : fallbackAspect
        let displayAspect = Double(value.width) / Double(value.height) * (aspect.isFinite && aspect > 0 ? aspect : 1)
        guard (0.1...10).contains(displayAspect) else { return nil }
        let dimension = Double(PlayerSeekPreviewPolicy.targetWidth)
        let width = Int32(min(dimension, dimension * displayAspect).rounded())
        let height = Int32(min(dimension, dimension / displayAspect).rounded())
        guard let scale = sws_getContext(value.width, value.height, AVPixelFormat(rawValue: value.format),
            width, height, AV_PIX_FMT_RGB24, SWS_BILINEAR, nil, nil, nil) else { return nil }
        defer { sws_freeContext(scale) }
        let useBT709 = value.colorspace == AVCOL_SPC_BT709
            || (value.colorspace == AVCOL_SPC_UNSPECIFIED && value.width >= 1_280)
        let coefficients = sws_getCoefficients(useBT709 ? SWS_CS_ITU709 : SWS_CS_ITU601)
        let fullRange = value.color_range == AVCOL_RANGE_JPEG || value.format == AV_PIX_FMT_YUVJ420P.rawValue
        guard sws_setColorspaceDetails(scale, coefficients, fullRange ? 1 : 0, coefficients, 1, 0, 1 << 16, 1 << 16) >= 0 else { return nil }
        var storage = av_frame_alloc()
        defer { av_frame_free(&storage) }
        guard let output = storage else { return nil }
        output.pointee.width = width; output.pointee.height = height; output.pointee.format = AV_PIX_FMT_RGB24.rawValue
        guard av_frame_get_buffer(output, 32) >= 0 else { return nil }
        let sources = [value.data.0, value.data.1, value.data.2, nil].map { $0.map { UnsafePointer($0) } }
        let stride = output.pointee.linesize.0
        guard sws_scale(scale, sources, [value.linesize.0, value.linesize.1, value.linesize.2, 0], 0, value.height,
                        [output.pointee.data.0, nil, nil, nil], [stride, 0, 0, 0]) == height,
              let pixels = output.pointee.data.0 else { return nil }
        let data = Data(bytes: pixels, count: Int(stride) * Int(height))
        guard let provider = CGDataProvider(data: data as CFData),
              let color = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 24,
            bytesPerRow: Int(stride), space: color, bitmapInfo: [], provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Mirrors `FrameCaptureService`'s cancellation box: `AVAssetImageGenerator`'s
/// completion handler is not structured-concurrency aware, so cancellation has
/// to be brokered through a lock to avoid resuming a continuation twice.
private final class SeekPreviewGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private let generator: AVAssetImageGenerator
    private var isCancelled = false

    init(generator: AVAssetImageGenerator) {
        self.generator = generator
    }

    func start(
        times: [NSValue],
        completion: @escaping AVAssetImageGeneratorCompletionHandler
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { return false }
        generator.generateCGImagesAsynchronously(forTimes: times, completionHandler: completion)
        return true
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        generator.cancelAllCGImageGeneration()
        lock.unlock()
    }
}
