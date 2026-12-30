import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// One explicitly owned audio rendition of a source-global VOD interval. The
/// movie owner must aggregate every required track before publishing its URL.
enum NativeAudioRendition {
    enum Failure: Error { case invalidInterval, unsupported, invalidTiming, cancelled, limitExceeded }
    struct Configuration: Equatable, Sendable {
        let index: Int32
        let clock: NativeAudioSourceClock.Anchor
        let sampleRate: Int32
        /// Delivered AAC channels (at most 5.1).
        let channels: Int32
        /// Authored channels; what the track picker reports.
        let sourceChannels: Int32
        let encoderDelay: Int32
        let codecPrivate: Data
        let language: String?
        let title: String?
        let disposition: Int32
    }
    struct Result: Sendable {
        let configuration: Configuration
        let initialization: Data
        let fragment: NativeMediaRemuxProducer.Fragment
        let firstEncodedSourceSample: Int64
        let encodedSourceEndSample: Int64
        let sourcePacketsRead: Int
    }

    static func supportsSourceCodec(_ codec: AVCodecID) -> Bool {
        NativePCMSourceFormat.format(for: codec) != nil ||
            NativeMPEGAudioSourceFormat(codec: codec) != nil ||
            [AV_CODEC_ID_DTS, AV_CODEC_ID_TRUEHD, AV_CODEC_ID_FLAC, AV_CODEC_ID_ALAC,
             AV_CODEC_ID_OPUS, AV_CODEC_ID_VORBIS].contains(codec)
    }

    static func produce(input: NativeMediaInput, trackIndex: Int32, interval: Range<TimeInterval>,
                        fragmentIndex: Int32, timestampShiftMicroseconds: Int64 = 0,
                        anchor: NativeAudioSourceClock.Anchor? = nil,
                        isCancelled: @escaping () -> Bool = { false }) throws -> Result {
        guard !Thread.isMainThread, interval.lowerBound.isFinite, interval.upperBound.isFinite,
              interval.lowerBound >= 0, interval.upperBound > interval.lowerBound,
              interval.upperBound - interval.lowerBound <= 30.1, fragmentIndex > 0,
              interval.lowerBound == 0 || anchor != nil, timestampShiftMicroseconds >= 0 else { throw Failure.invalidInterval }
        defer { input.cancel() }
        if isCancelled() { throw Failure.cancelled }
        return try input.withSourceContext { context, reader in
            guard trackIndex >= 0, trackIndex < context.pointee.nb_streams,
                  let source = context.pointee.streams[Int(trackIndex)],
                  let parameters = source.pointee.codecpar, parameters.pointee.codec_type == AVMEDIA_TYPE_AUDIO else { throw Failure.unsupported }
            let codec = parameters.pointee.codec_id
            let sourceRate = parameters.pointee.sample_rate
            // ALAC always uses film-rate AAC. Keep the original coded sample
            // grid for independent seeks, even for 88.2/96 kHz sources.
            let needsFilmClock = codec == AV_CODEC_ID_ALAC || (sourceRate == 44_100 &&
                (codec == AV_CODEC_ID_VORBIS || NativeMPEGAudioSourceFormat(codec: codec) != nil ||
                 NativePCMSourceFormat.format(for: codec) != nil))
            let outputRate: Int32 = needsFilmClock ? 48_000 : min(96_000, sourceRate)
            let converter = try NativeAudioTranscoder(stream: UnsafePointer(source),
                outputSampleRate: outputRate, alignsToSourceSampleGrid: true,
                sourceClockAnchor: anchor, classicAVI: input.container == .avi, isCancelled: isCancelled)
            let warmStart = max(0, interval.lowerBound - 2)
            if warmStart > 0 {
                let video = (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                    .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_VIDEO }
                let seekTrack = video ?? source
                let ticks = warmStart * Double(seekTrack.pointee.time_base.den) / Double(seekTrack.pointee.time_base.num)
                guard ticks < Double(Int64.max) else { throw Failure.invalidTiming }
                let target = Int64(ticks.rounded(.down))
                guard avformat_seek_file(context, seekTrack.pointee.index, Int64.min, target, target, 0) >= 0 else { throw Failure.unsupported }
            }
            // After the bounded probe and seek, an MKV audio pass scans
            // sequentially through interleaved video as well as audio. Keep
            // the probe small, but avoid an HTTP round trip per AVIO refill
            // through the requested interval.
            if input.container == .matroska, let adjustable = reader as? any NativeMediaReadAheadControlling {
                try adjustable.setReadAhead(bytes: min(256 * 1_024, adjustable.maximumReadAheadBytes))
            }
            let shift = av_rescale_q_rnd(timestampShiftMicroseconds, AVRational(num: 1, den: 1_000_000),
                                       converter.outputStream.pointee.time_base, AV_ROUND_UP)
            guard shift >= 0, shift < Int64.max - Int64(converter.encoderDelay) else { throw Failure.invalidTiming }
            let offset = shift + Int64(converter.encoderDelay)
            let muxer = try NativeFragmentMuxer(stream: UnsafePointer(converter.outputStream), timestampOffset: offset,
                maximumFragmentBytes: 16 * 1_024 * 1_024, initialFragmentIndex: fragmentIndex,
                preservesAudioPriming: true, sourceGlobalAudioClock: true, isCancelled: isCancelled)
            var first: Int64?, end: Int64?, complete = false, reads = 0
            func accept(_ packet: UnsafeMutablePointer<AVPacket>) throws {
                if isCancelled() { throw Failure.cancelled }
                guard !complete else { return }
                let time = Double(packet.pointee.dts) / Double(converter.sampleRate)
                if time >= interval.upperBound { complete = true; return }
                if interval.lowerBound == 0 {
                    guard packet.pointee.dts >= -Int64(converter.encoderDelay) else { return }
                } else if time < interval.lowerBound { return }
                try muxer.append(packet)
                first = first ?? packet.pointee.dts
                let next = packet.pointee.dts.addingReportingOverflow(packet.pointee.duration)
                guard !next.overflow else { throw Failure.invalidTiming }
                end = next.partialValue
            }
            var allocated = av_packet_alloc()
            defer { av_packet_free(&allocated) }
            guard let packet = allocated else { throw Failure.limitExceeded }
            // A short coded tail is admitted only at the track end. Reaching
            // the requested AAC boundary is not proof of that end.
            while !complete || converter.requiresTrackEnd {
                if isCancelled() { throw Failure.cancelled }
                let status = av_read_frame(context, packet)
                if status == -541_478_725 { try converter.finish(sink: accept); break }
                guard status >= 0 else { throw Failure.unsupported }
                defer { av_packet_unref(packet) }
                reads += 1
                guard reads <= 200_000 else { throw Failure.limitExceeded }
                guard packet.pointee.stream_index == trackIndex else { continue }
                guard packet.pointee.pts != Int64.min else { throw Failure.invalidTiming }
                let time = Double(packet.pointee.pts) * Double(source.pointee.time_base.num) / Double(source.pointee.time_base.den)
                if interval.lowerBound > 0, time < warmStart { continue }
                guard time <= interval.upperBound + 2 else { throw Failure.invalidTiming }
                try converter.append(UnsafePointer(packet), sink: accept)
            }
            if isCancelled() { throw Failure.cancelled }
            guard let first, let end, end > first, let clock = converter.sourceClockAnchor,
                  let bytes = converter.outputStream.pointee.codecpar.pointee.extradata else { throw Failure.invalidTiming }
            let fragment = try muxer.finish()
            let timing = try NativeFragmentTiming(fragment: fragment)
            guard timing.decodeTime == first + offset else { throw Failure.invalidTiming }
            let configuration = Configuration(index: trackIndex, clock: clock, sampleRate: converter.sampleRate,
                channels: converter.channels, sourceChannels: converter.sourceChannels, encoderDelay: converter.encoderDelay,
                codecPrivate: Data(bytes: bytes, count: Int(converter.outputStream.pointee.codecpar.pointee.extradata_size)),
                language: try metadata("language", stream: source, limit: 64), title: try metadata("title", stream: source, limit: 512),
                disposition: source.pointee.disposition)
            PlaybackTrace.emit("native audio converted track=\(trackIndex) codec=\(clock.kind) sourceStart=\(interval.lowerBound) sourceEnd=\(interval.upperBound) rate=\(configuration.sampleRate) channels=\(configuration.channels) sourceChannels=\(configuration.sourceChannels) packetsRead=\(reads)")
            return Result(configuration: configuration, initialization: muxer.initialization,
                fragment: .init(trackIndex: trackIndex, sequence: 0,
                    timeBase: .init(numerator: muxer.outputTimeBase.num, denominator: muxer.outputTimeBase.den),
                    timing: timing, bytes: fragment, sourcePacketsRead: reads, videoAccessPoint: nil),
                firstEncodedSourceSample: first, encodedSourceEndSample: end, sourcePacketsRead: reads)
        }
    }

    private static func metadata(_ key: String, stream: UnsafeMutablePointer<AVStream>, limit: Int) throws -> String? {
        guard let entry = av_dict_get(stream.pointee.metadata, key, nil, 0), let value = entry.pointee.value else { return nil }
        let length = strnlen(value, limit + 1)
        guard length <= limit, let text = String(bytes: UnsafeBufferPointer(start: UnsafeRawPointer(value).assumingMemoryBound(to: UInt8.self), count: length), encoding: .utf8) else { throw Failure.limitExceeded }
        return text.isEmpty ? nil : text
    }
}
