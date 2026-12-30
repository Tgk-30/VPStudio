import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// The worker side of the native engine. One dedicated thread demuxes,
/// wraps compressed video and decodes audio into two bounded queues. The
/// renderers pull from those queues on their own serial queues.
final class NativeEnginePipeline: @unchecked Sendable {
    struct Track: Equatable, Sendable {
        let index: Int32
        /// FFmpeg codec name ("aac", "truehd", "dts", …).
        let codec: String
        /// Profile when the codec has one ("HE-AAC", "DTS-HD MA", …).
        let profile: String?
        let language: String?
        let title: String?
        let channels: Int32
        let isDefault: Bool
        /// The container marks it audio description (visually impaired) or
        /// commentary; menus and saved preferences tell those from the main mix.
        var isAudioDescription = false
        var isCommentary = false
    }

    typealias AudioSelection = @Sendable ([Track]) -> Int32?

    struct Opened: Sendable {
        var duration: Double?
        let videoTrack: Int32
        /// True when pictures are decoded here rather than by the system renderer.
        let decodesVideo: Bool
        let hardwareDecode: Bool
        let audioTracks: [Track]
        var selectedAudio: Int32?
        /// Embedded subtitle tracks; cues fill in as the file is read.
        let subtitles: [NativeEngineSubtitleTrack]
        /// Horizontal ÷ vertical pixel spacing when not square.
        var pixelAspect: Double?
        /// Authored chapters, in source time.
        var chapters: [NativeMediaChapter] = []
        /// The duration was read from the streams, not estimated from the bitrate.
        var durationFromStreams = false
        /// Clockwise degrees to turn the picture for display (0, 90, 180, 270).
        var rotation = 0
        /// The container's frame-packed 3D layout, if it declares one.
        var stereo: NativeStereoLayout?
        var projection: PictureProjection?
        let width: Int32
        let height: Int32
        let frameRate: Double?
        let dolbyVisionProfile: UInt8?
        let transfer: String?
        // The display description may infer 709 when the stream says nothing.
        var declaresSDR = false
    }

    enum Failure: Error, Equatable {
        case noVideo, unsupportedVideo(String), open(String), read(String)
        case source(NativeSourceFailure), protectedDisc
    }

    /// Read-ahead limits. Video is bounded by bytes (4K remux bitrates vary
    /// 10×), audio by decoded duration. A badly interleaved file may overfill
    /// one side up to the hard cap so the other side can never starve.
    struct Limits: Sendable {
        var videoBytes = 96 * 1_024 * 1_024
        var audioSeconds = 12.0
        var hardBytes = 384 * 1_024 * 1_024
        /// Video read at most this far past the picture. Set for network
        /// sources: 96 MB of a 10 Mbps film is 77 s, fetched in one burst at
        /// startup, and a CDN (seen on the headset) throttled the link
        /// after a few seconds of that. Normal streaming players keep ~30 s.
        var videoSecondsAhead: Double?

        /// The limits for a network source.
        static let network = Limits(videoSecondsAhead: 30)
    }

    let video = NativeEngineSampleQueue()
    let audio = NativeEngineSampleQueue()
    let limits: Limits

    private let input: NativeMediaInput
    private let hardwareDecodingEnabled: Bool
    private let av1Hardware: AV1Hardware
    /// The decoder can't go on from where it is (see `takeRefillRequest`).
    private var decoderNeedsRefill = false
    private let condition = NSCondition()
    private var thread: Thread?
    private var stopped = false
    private var readerRests = false
    private var pendingSeek: (target: Double, audio: Int32?)?
    private var rebuildAudio = false
    private var videoDescription: CMVideoFormatDescription?
    private var avcLengthSize: Int?
    private let baseViewLock = NSLock()
    private var baseView: NativeMVCFallback?
    private var mvc: NativeMVCPlayback?
    /// Both views of an MP4/MOV MV-HEVC track, through VideoToolbox.
    private(set) var mvhevc: NativeMVHEVCDecoder?
    /// The packets it lost its session in; a seek starts new ones and opens a new session.
    private var lostGeneration: UInt64?
    private var lossStatus = noErr
    /// The track's stereo view information, read at open (MP4/MOV HEVC only).
    private(set) var multiviewViews: NativeMVHEVCViews?
    var baseViewReason: NativeMVCFallback? { baseViewLock.withLock { baseView } }
    var isPlayingBaseView: Bool { baseViewReason != nil }
    private var openingHLG: NativeHEVCParameterSets?
    private var videoIndex: Int32 = -1
    private var videoTimeBase = AVRational(num: 1, den: 1)
    private var audioDecoder: NativeEngineAudioSource?
    /// E-AC-3 goes to the renderer compressed (keeps Atmos) unless the renderer
    /// refused it once; then every track decodes.
    private var passthroughAllowed = true
    var usesPassthrough: Bool { condition.lock(); defer { condition.unlock() }; return audioDecoder is NativeEngineEAC3Passthrough }

    private func makeAudioSource(_ stream: UnsafeMutablePointer<AVStream>) -> NativeEngineAudioSource? {
        if passthroughAllowed, stream.pointee.codecpar?.pointee.codec_id == AV_CODEC_ID_EAC3,
           let passthrough = try? NativeEngineEAC3Passthrough(stream: stream) {
            PlaybackTrace.emit("sound sent undecoded, channels \(stream.pointee.codecpar?.pointee.ch_layout.nb_channels ?? 0)")
            return passthrough
        }
        PlaybackTrace.emit("sound decoded, channels \(stream.pointee.codecpar?.pointee.ch_layout.nb_channels ?? 0)")
        return try? NativeEngineAudioDecoder(stream: stream)
    }

    /// Called when the renderer rejects compressed E-AC-3: decode it instead
    /// from `time` on.
    func disablePassthrough(resumingAt time: Double) {
        condition.lock()
        passthroughAllowed = false
        let index = audioDecoder?.streamIndex
        condition.unlock()
        seek(to: time, audioTrack: index, forceAudioRebuild: true)
    }
    private var subtitleDecoders: [Int32: NativeEngineSubtitleDecoder] = [:]
    /// Finds lines from before a skip without keeping its picture waiting. Network sources only; set by `open`.
    private(set) var lookback: NativeSubtitleLookback?
    /// Set when the picture needs decoding (no compressed system path).
    private var videoDecoder: NativeEngineVideoDecoder?
    private let packets = NativeEnginePacketQueue()
    private var decodeThread: Thread?
    private var decodeTarget: Double = 0
    private var maximumPictures = 24
    private var hiddenBefore: Double?
    /// Evens the rounded picture times of a Matroska film. Used only by the
    /// thread that queues the pictures: the reader's, or the decoder's.
    private var grid: NativeEnginePictureGrid?
    let gridReport = NativeEnginePictureGridReport()
    private var failure: Failure?
    private(set) var opened: Opened?

    typealias AV1Hardware = @Sendable (AVCodecParameters) throws -> any NativeAV1Hardware

    init(input: NativeMediaInput, limits: Limits = Limits(), hardwareDecodingEnabled: Bool = true,
         av1Hardware: @escaping AV1Hardware = { try NativeAV1HardwareDecoder.make($0) }) {
        self.hardwareDecodingEnabled = hardwareDecodingEnabled
        self.av1Hardware = av1Hardware
        self.input = input
        self.limits = limits
    }

    deinit {
        stop()
        freeStash()
    }

    /// Reads stream information. Must run off the main thread.
    func open(preferredAudio: Int32? = nil, selectAudio: AudioSelection? = nil) throws -> Opened {
        var result = try openStreams(preferredAudio: preferredAudio, selectAudio: selectAudio)
        result.pixelAspect = try? input.withContext { context -> Double? in
            guard let stream = context.pointee.streams?[Int(result.videoTrack)],
                  let aspect = NativeEngineVideoFormat.pixelAspect(stream) else { return nil }
            return Double(aspect.horizontal) / Double(aspect.vertical)
        }
        if let duration = result.duration {
            result.chapters = (try? input.authoredChapters(duration: duration)) ?? []
        }
        result.rotation = (try? input.withContext { context -> Int in
            guard result.videoTrack >= 0, let stream = context.pointee.streams?[Int(result.videoTrack)] else { return 0 }
            return NativeEngineVideoFormat.rotation(stream)
        }) ?? 0
        result.stereo = (try? input.withContext { context -> NativeStereoLayout? in
            guard result.videoTrack >= 0, let stream = context.pointee.streams?[Int(result.videoTrack)] else { return nil }
            return NativeEngineVideoFormat.stereo(stream)
        }) ?? nil
        if let mvc {
            result.stereo = NativeStereoLayout(packing: .sideBySide, rightEyeFirst: mvc.disc?.baseIsRight ?? false,
                                               fullResolutionPerEye: true)
        } else if let mvhevc {
            // The decoder packs the base layer on the left half.
            result.stereo = NativeStereoLayout(packing: .sideBySide, rightEyeFirst: mvhevc.baseIsRight,
                                               fullResolutionPerEye: true)
        } else if isPlayingBaseView { result.stereo = nil }
        result.projection = try? input.withContext { context -> PictureProjection? in
            guard result.videoTrack >= 0, let stream = context.pointee.streams?[Int(result.videoTrack)] else { return nil }
            return PictureProjection.container(stream)
        }
        result.durationFromStreams = (try? input.withContext {
            av_fmt_ctx_get_duration_estimation_method($0) == AVFMT_DURATION_FROM_STREAM
        }) ?? false
        if let disc = input.discTimeline {
            // Authored cuts and chapter marks supersede the raw TS duration.
            result.duration = disc.duration
            result.durationFromStreams = false
            result.chapters = disc.playlist.chapters
            timeline = NativeEngineTimeline(start: 0, mapsBytes: true)
        } else if input.container.hasLooseTimeline {
            timeline = try? input.withContext { buildTimeline(in: $0) }
            // FFmpeg's estimate for a joined recording spans its raw jumps.
            if let mapped = timeline?.mappedDuration { result.duration = mapped; result.durationFromStreams = false }
        }
        if let first = timeline?.segments.first, let ticks = Int64(exactly: (-first.offset * 90_000).rounded()) {
            mvc?.disc?.origin = ticks
        }
        opened = result
        if input.readsNetwork {
            input.setFilmInHand { [weak self] in self?.secondsInHand }
        }
        lookback = makeLookback()
        return result
    }

    private func makeLookback() -> NativeSubtitleLookback? {
        guard let source = input.subtitleSide, !subtitleDecoders.isEmpty else { return nil }
        // Decoders of its own: they work on another thread. The lines go into the same tracks.
        let decoders = try? input.withContext { context in
            subtitleDecoders.reduce(into: [Int32: NativeEngineSubtitleDecoder]()) { all, own in
                guard let stream = context.pointee.streams?[Int(own.key)] else { return }
                all[own.key] = NativeEngineSubtitleDecoder(stream: stream, track: own.value.track)
            }
        }
        guard let decoders, !decoders.isEmpty else { return nil }
        return NativeSubtitleLookback(source: source, video: videoIndex, decoders: decoders) { [weak self] in
            guard let self else { return nil }
            return .init(inHand: secondsInHand ?? 0, playhead: self.edgeLock.withLock { self.playhead }, isResting: isReaderResting)
        }
    }

    private func openStreams(preferredAudio: Int32?, selectAudio: AudioSelection?) throws -> Opened {
        try input.withSourceContext { context, reader in
            guard let streams = context.pointee.streams else { throw Failure.noVideo }
            let all = (0..<Int(context.pointee.nb_streams)).compactMap { streams[$0] }
            if let disc = input.discTimeline {
                for stream in all {
                    if let language = disc.playlist.languages[stream.pointee.id] {
                        av_dict_set(&stream.pointee.metadata, "language", language, AV_DICT_DONT_OVERWRITE)
                    }
                }
            }
            // A transport's stream type 0x20 is the additional AVC view.
            // It is not a candidate even when it has the default flag.
            let dependent = input.container == .mpegts ? all.filter {
                $0.pointee.codecpar?.pointee.codec_id == AV_CODEC_ID_H264
                    && $0.pointee.codecpar?.pointee.codec_tag == 0x20
            }.map { $0.pointee.index } : []
            let videos = all.filter {
                $0.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_VIDEO
                    && $0.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
                    && !dependent.contains($0.pointee.index)
            }
            // Prefer the default-flagged picture, then the largest.
            let discBase = (input.discTimeline != nil || input.hasDiscDependentView)
                ? videos.first(where: { $0.pointee.id == 0x1011 }) : nil
            guard var stream = discBase ?? videos.first(where: { $0.pointee.disposition & AV_DISPOSITION_DEFAULT != 0 })
                    ?? videos.max(by: { $0.pointee.codecpar.pointee.width < $1.pointee.codecpar.pointee.width }) else {
                throw Failure.noVideo
            }
            var probe: NativeMVCProbe?
            if input.container == .matroska, stream.pointee.codecpar.pointee.codec_id == AV_CODEC_ID_H264 {
                let result = NativeMVCProbe(context: context, selected: stream.pointee.index, videos: videos, stash: &stash)
                if let primary = videos.first(where: { $0.pointee.index == result.primary }) { stream = primary }
                probe = result
            }
            let videoCodec = stream.pointee.codecpar.pointee
            if videoCodec.codec_id == AV_CODEC_ID_H264 {
                let record = videoCodec.extradata
                if input.container == .mpegts || input.container == .matroska {
                    if let record, videoCodec.extradata_size >= 5, record[0] == 1 {
                        avcLengthSize = Int(record[4] & 3) + 1
                    } else { avcLengthSize = 0 }
                }
                if input.hasDiscDependentView || !dependent.isEmpty || probe?.identified == true
                    || NativeBaseView.multiviewProfile(videoCodec.profile) {
                    let index = probe?.secondary ?? dependent.first
                    let other = all.first { $0.pointee.index == index }
                    do {
                        let disc = input.hasDiscDependentView ? try input.discSource.map(NativeMVCDiscView.init) : nil
                        mvc = try NativeMVCPlayback(stream: stream, other: disc == nil ? other : nil, disc: disc)
                    } catch let reason as NativeMVCFallback {
                        baseViewLock.withLock { baseView = reason }
                    }
                }
            }
            // One read of an MP4/MOV HEVC track's sample entry serves both the
            // HLG ambient check and MV-HEVC recognition.
            let entry: NativeEngineISOAmbient.EntryRead?
            if input.container == .isoBaseMedia, stream.pointee.codecpar.pointee.codec_id == AV_CODEC_ID_HEVC {
                let started = ContinuousClock.now
                let read = try NativeEngineISOAmbient.sampleEntry(trackID: stream.pointee.id,
                    names: NativeMVHEVCViews.boxNames.union(["amve"]), from: reader)
                let elapsed = ContinuousClock.now - started
                let milliseconds = Int((Double(elapsed.components.seconds) * 1_000
                    + Double(elapsed.components.attoseconds) / 1e15).rounded())
                PlaybackTrace.emit("sample entry read took \(read.pages) extra reads in \(milliseconds) milliseconds")
                entry = read
            } else { entry = nil }
            let isoAmbient: Data? = stream.pointee.codecpar.pointee.color_trc == AVCOL_TRC_ARIB_STD_B67
                ? entry.flatMap { NativeEngineISOAmbient.ambient(in: $0.boxes) } : nil
            // Never send a system-only HDR presentation to a plain decoder.
            let needsDolbyVision = NativeEngineVideoFormat.dolbyVision(stream)?.requiresSystemRenderer == true
            if mvc == nil, !needsDolbyVision, let entry {
                let views = NativeMVHEVCViews(boxes: entry.boxes)
                multiviewViews = views
                // Two eyes declared but no decodable second layer: never
                // show one eye as if it were the film; let Apple's player try.
                if views.claimsStereoWithoutSecondLayer { throw Failure.unsupportedVideo("mv-hevc second view") }
                if views.isMultiview {
                    let codec = stream.pointee.codecpar.pointee
                    let rate = stream.pointee.avg_frame_rate.num > 0 && stream.pointee.avg_frame_rate.den > 0
                        ? stream.pointee.avg_frame_rate : stream.pointee.r_frame_rate
                    do {
                        mvhevc = try NativeMVHEVCDecoder(views: views, width: Int(codec.width), height: Int(codec.height),
                            tenBit: codec.bits_per_raw_sample > 8 || codec.profile == 2, fullRange: codec.color_range == AVCOL_RANGE_JPEG,
                            timeBase: stream.pointee.time_base,
                            period: rate.num > 0 && rate.den > 0 ? CMTime(value: Int64(rate.den), timescale: rate.num)
                                : CMTime(value: 1, timescale: 24),
                            reorderDepth: Int(codec.video_delay))
                    } catch {
                        throw Failure.unsupportedVideo("mv-hevc")
                    }
                }
            }
            if mvc == nil, mvhevc == nil, hardwareDecodingEnabled || needsDolbyVision,
               let description = try NativeEngineVideoFormat.compressedDescription(for: stream, isoAmbient: isoAmbient) {
                videoDescription = description
                openingHLG = NativeEngineFrameMetadata.openingHLG(description)
            } else {
                guard !needsDolbyVision else { throw NativeEngineVideoFormat.Failure.systemHDRRequired }
                do {
                    videoDecoder = try NativeEngineVideoDecoder(stream: stream, hardwareDecodingEnabled: hardwareDecodingEnabled,
                                                               isoAmbient: isoAmbient, av1Hardware: av1Hardware)
                } catch {
                    let name = avcodec_get_name(stream.pointee.codecpar.pointee.codec_id).map { String(cString: $0) } ?? "?"
                    throw Failure.unsupportedVideo(name)
                }
                // Decoded pictures are large: keep about a third of a second at 4K.
                let pixels = Int(stream.pointee.codecpar.pointee.width) * Int(stream.pointee.codecpar.pointee.height)
                maximumPictures = mvc != nil || mvhevc != nil ? 8 : pixels >= 3_840 * 2_000 ? 10 : pixels >= 1_920 * 1_000 ? 18 : 30
            }
            videoIndex = stream.pointee.index
            videoTimeBase = stream.pointee.time_base
            grid = pictureGrid(stream)
            if grid == nil { gridReport.noteOff() }

            let audioStreams = all.filter { $0.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_AUDIO }
            let tracks = audioStreams.map { audio -> Track in
                func tag(_ key: String) -> String? {
                    av_dict_get(audio.pointee.metadata, key, nil, 0)?.pointee.value.map { String(cString: $0) }
                }
                let codec = audio.pointee.codecpar.pointee
                let profile = avcodec_profile_name(codec.codec_id, codec.profile).map { String(cString: $0) }
                let name = avcodec_get_name(codec.codec_id).map { String(cString: $0) } ?? "audio"
                let disposition = audio.pointee.disposition
                return Track(index: audio.pointee.index, codec: name, profile: profile, language: tag("language"),
                             title: tag("title"), channels: codec.ch_layout.nb_channels,
                             isDefault: disposition & AV_DISPOSITION_DEFAULT != 0,
                             isAudioDescription: disposition & AV_DISPOSITION_VISUAL_IMPAIRED != 0,
                             isCommentary: disposition & AV_DISPOSITION_COMMENT != 0)
            }
            // An explicit stream ID is valid only for a same-file rebuild.
            // On first open, use the saved semantic choice before any sound
            // is queued, without a second seek or an audible default track.
            let requested = preferredAudio ?? selectAudio?(tracks)
            let selected = requested.flatMap { wanted in tracks.first { $0.index == wanted } }
                ?? tracks.first { $0.isDefault } ?? tracks.first
            if let selected, let audioStream = audioStreams.first(where: { $0.pointee.index == selected.index }) {
                audioDecoder = makeAudioSource(audioStream)
            }
            let trackStreams = NativeEngineSubtitleDecoder.trackStreamCount(all)
            for candidate in all where candidate.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE {
                if let decoder = NativeEngineSubtitleDecoder(stream: candidate, trackStreamCount: trackStreams) {
                    subtitleDecoders[candidate.pointee.index] = decoder
                }
            }
            // Only the chosen tracks (and every subtitle) are read; others are skipped at the demuxer.
            for candidate in all {
                let keep = candidate.pointee.index == videoIndex || candidate.pointee.index == audioDecoder?.streamIndex
                    || candidate.pointee.index == mvc?.secondary?.index || subtitleDecoders[candidate.pointee.index] != nil
                candidate.pointee.discard = keep ? AVDISCARD_DEFAULT : AVDISCARD_ALL
            }

            let parameters = stream.pointee.codecpar.pointee
            let rate = stream.pointee.avg_frame_rate.den > 0 && stream.pointee.avg_frame_rate.num > 0
                ? Double(stream.pointee.avg_frame_rate.num) / Double(stream.pointee.avg_frame_rate.den) : nil
            let duration = context.pointee.duration > 0 ? Double(context.pointee.duration) / Double(AV_TIME_BASE) : nil
            let colour = NativeEngineVideoFormat.colour(parameters)
            let result = Opened(duration: duration, videoTrack: videoIndex, decodesVideo: videoDecoder != nil,
                                hardwareDecode: mvc == nil && (videoDecoder?.isHardware ?? true), audioTracks: tracks,
                                selectedAudio: audioDecoder?.streamIndex,
                                subtitles: subtitleDecoders.values.map(\.track).sorted { $0.index < $1.index }, width: parameters.width, height: parameters.height,
                                frameRate: rate, dolbyVisionProfile: NativeEngineVideoFormat.dolbyVision(stream)?.profile,
                                transfer: colour.transfer as String?,
                                declaresSDR: [AVCOL_TRC_BT709, AVCOL_TRC_SMPTE170M, AVCOL_TRC_SMPTE240M,
                                              AVCOL_TRC_IEC61966_2_1, AVCOL_TRC_GAMMA22, AVCOL_TRC_GAMMA28]
                                    .contains(parameters.color_trc))
            opened = result
            return result
        }
    }

    // MARK: Worker control

    func start(at time: Double) {
        condition.lock()
        // A saved start is also a seek: the first decoder generation must
        // discard the keyframe preroll just like later generations do.
        decodeTarget = time
        pendingSeek = (time, nil)
        condition.unlock()
        let worker = Thread { [weak self] in self?.run() }
        worker.name = "VPStudio native demux"
        worker.qualityOfService = .userInitiated
        thread = worker
        worker.start()
        if videoDecoder != nil {
            let decoder = Thread { [weak self] in self?.runDecode() }
            decoder.name = "VPStudio native video decode"
            decoder.qualityOfService = .userInteractive
            decodeThread = decoder
            decoder.start()
        }
    }

    /// Restarts reading at `time`. Optionally switches the audio track.
    func seek(to time: Double, audioTrack: Int32? = nil, forceAudioRebuild: Bool = false) {
        video.reset(); audio.reset()
        condition.lock()
        readerRests = false
        decodeTarget = time
        decoderNeedsRefill = false
        packets.reset()
        pendingSeek = (time, audioTrack)
        rebuildAudio = forceAudioRebuild
        // Wherever this leads, its sound is looked for anew, and waited for.
        edgeLock.withLock { soundTrail = SoundTrail() }
        condition.broadcast()
        condition.unlock()
        input.abandonReadAhead()
        lookback?.abandon()
    }

    /// Nothing more is read for now: the queues have no room, or the file
    /// (or its source) has come to its end.
    var isReaderResting: Bool { condition.withLock { readerRests } }

    /// Pictures were read and wait for the decoder (always false when the
    /// renderer decodes).
    var decoderHasWork: Bool { packets.byteCount > 0 }

    /// Wakes the worker after the renderers consumed data.
    func consumed() {
        condition.lock(); condition.broadcast(); condition.unlock()
    }

    /// Also after `refuse`, which stops the film but leaves its source open. More than once is harmless.
    func stop() {
        condition.withLock { stopped = true; condition.broadcast() }
        packets.stop()
        lookback?.close()
        input.close()
    }

    /// Whether the film has to be read again from the picture on screen, once.
    /// A seek since then has already done it.
    func takeDecoderRefill() -> Bool {
        condition.withLock {
            defer { decoderNeedsRefill = false }
            return decoderNeedsRefill
        }
    }

    /// The system took the picture decoder back. Nothing more is decoded, and hardly more read, until the next seek.
    var decoderIsLost: Bool { decoderLoss != nil }
    var decoderLoss: OSStatus? { condition.withLock { lostGeneration == packets.currentGeneration ? lossStatus : nil } }

    var currentFailure: Failure? { condition.lock(); defer { condition.unlock() }; return failure }

    // MARK: Worker loop

    private func run() {
        guard let packet = av_packet_alloc() else { return }
        defer { var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p) }
        var videoGeneration = video.generation, audioGeneration = audio.generation
        var packetGeneration = packets.currentGeneration
        var ended = false
        var consecutiveErrors = 0
        var awaitingSeekRead = false

        while true {
            condition.lock()
            while !stopped, pendingSeek == nil, ended || isFull() {
                readerRests = true
                condition.wait(until: Date().addingTimeInterval(0.25))
            }
            readerRests = false
            if stopped { condition.unlock(); return }
            let seek = pendingSeek
            pendingSeek = nil
            condition.unlock()

            if let seek {
                videoGeneration = video.generation
                audioGeneration = audio.generation
                packetGeneration = packets.currentGeneration
                ended = false
                consecutiveErrors = 0
                awaitingSeekRead = true
                performSeek(seek.target, switchAudio: seek.audio)
                continue
            }

            let result: Int32
            var sourceHasFailed = false
            do {
                result = try input.withContext { context in
                    let status = nextPacket(context, into: packet)
                    if status >= 0 {
                        let time = Self.seconds(of: packet, in: context)
                        recordCoverage(time)
                        noteReadEdge(packet.pointee.stream_index, time)
                    }
                    return status
                }
            } catch let issue as NativeSourceFailure {
                // A bound file is not a renewable provider link. No retries.
                condition.lock(); failure = .source(issue); condition.unlock()
                if videoDecoder != nil { packets.markEnded(generation: packetGeneration) }
                else { video.markEnded(generation: videoGeneration) }
                audio.markEnded(generation: audioGeneration)
                ended = true
                continue
            } catch {
                result = -1
                sourceHasFailed = input.sourceHasFailed
            }
            if result < 0 {
                // A demuxer can get past an error; a failed source refuses
                // every further try, and the reconnect waits for this end.
                if result == NativeEngineAudioDecoder.AVERROR_EOF_VALUE || sourceHasFailed || consecutiveErrors >= 8 {
                    if result != NativeEngineAudioDecoder.AVERROR_EOF_VALUE {
                        // A stop cancels the read under way. That is no fault of the
                        // source, and a protected disc has already said why it stopped.
                        condition.withLock { if !stopped { failure = .read("read \(result)") } }
                    } else if endsEarly() {
                        // A network file that stops well before its stated length
                        // lost its connection; it didn't finish.
                        condition.lock()
                        failure = input.isBoundSource ? .source(.changed) : .read("ended early")
                        condition.unlock()
                    }
                    appendSound((try? audioDecoder?.decode(nil)) ?? [], generation: audioGeneration)
                    if videoDecoder != nil {
                        packets.markEnded(generation: packetGeneration)
                    } else {
                        video.markEnded(generation: videoGeneration)
                    }
                    audio.markEnded(generation: audioGeneration)
                    ended = true
                } else {
                    consecutiveErrors += 1
                    Thread.sleep(forTimeInterval: 0.05 * Double(consecutiveErrors))
                }
                continue
            }
            if awaitingSeekRead {
                // Only a successful post-seek packet proves recovery.
                condition.lock(); failure = nil; condition.unlock()
                awaitingSeekRead = false
            }
            consecutiveErrors = 0
            defer { av_packet_unref(packet) }

            if videoDecoder != nil, packet.pointee.stream_index == videoIndex || packet.pointee.stream_index == mvc?.secondary?.index {
                packets.append(packet, generation: packetGeneration)
            } else if packet.pointee.stream_index == videoIndex, var description = videoDescription {
                if let openingHLG {
                    self.openingHLG = nil
                    description = NativeEngineFrameMetadata.addingAmbientEnvironment(to: description, sets: openingHLG,
                                                                                     packet: packet.pointee)
                    videoDescription = description
                }
                if let sample = try? NativeEngineSamples.compressedVideo(packet, timeBase: videoTimeBase,
                                                                         description: description, hiddenBefore: hiddenBefore,
                                                                         grid: { self.even($0, $1) }) {
                    video.append(sample, generation: videoGeneration)
                }
            } else if let subtitle = subtitleDecoders[packet.pointee.stream_index] {
                subtitle.decode(packet)
            } else if let decoder = audioDecoder, packet.pointee.stream_index == decoder.streamIndex {
                let sound = (try? decoder.decode(packet)) ?? []
                appendSound(sound, generation: audioGeneration)
                if !sound.isEmpty { noteSoundIsBack() }
            }
        }
    }

    private func pictureGrid(_ stream: UnsafeMutablePointer<AVStream>) -> NativeEnginePictureGrid? {
        func value(_ rate: AVRational) -> Double? { rate.num > 0 && rate.den > 0 ? Double(rate.num) / Double(rate.den) : nil }
        guard let unit = value(stream.pointee.time_base) else { return nil }
        return NativeEnginePictureGrid(container: input.container, unit: unit, trackRate: value(stream.pointee.avg_frame_rate),
                                       streamRate: value(stream.pointee.codecpar.pointee.framerate))
    }

    /// A compressed picture's even time, or nil: it keeps the file's own.
    private func even(_ time: CMTime, _ duration: CMTime) -> (time: CMTime, duration: CMTime)? {
        guard grid != nil else { return nil }
        let placed = grid?.place(time, duration: duration)
        if let grid { gridReport.note(grid) }
        return placed
    }

    /// The same for a decoded picture. Deinterlaced fields keep their times:
    /// the filter puts every second one between two of the file's.
    private func even(_ picture: CMSampleBuffer, from decoder: NativeEngineVideoDecoder) -> CMSampleBuffer {
        guard grid != nil else { return picture }
        if decoder.showsFields { grid = nil; gridReport.noteOff(); return picture }
        let placed = grid?.place(picture) ?? picture
        if let grid { gridReport.note(grid) }
        return placed
    }

    private func isFull() -> Bool {
        let v = video.level, a = audio.level
        // What is read counts. Pictures decoded here do not: they report the
        // size of their pixels, `maximumPictures` bounds them, and eight of
        // two 4K eyes would leave no room for the film. The packets that wait
        // for the decoder count instead: sparse sound must not allow unbounded
        // compressed pictures while we wait for it.
        let atHardLimit = (videoDecoder == nil ? v.bytes : packets.byteCount) + a.bytes >= limits.hardBytes
        let readsOnForSound = audioDecoder != nil && !a.ended && edgeLock.withLock {
            soundTrail.isWorthReadingOn(noneWaits: a.count == 0, atHardLimit: atHardLimit, picture: edges.video,
                                        sound: edges.audio, playhead: playhead)
        }
        if atHardLimit { return true }
        var videoFull = videoDecoder != nil ? packets.byteCount >= limits.videoBytes
            : (v.bytes >= limits.videoBytes || v.ended)
        if !videoFull, let cap = limits.videoSecondsAhead, let ahead = videoSecondsAheadOfPlayhead, ahead >= cap {
            videoFull = true
        }
        return videoFull && (!readsOnForSound || a.seconds >= limits.audioSeconds)
    }

    /// Decode thread: compressed packets in, tagged pictures out.
    private func runDecode() {
        var packetGeneration = UInt64.max
        var videoGeneration = video.generation
        while true {
            condition.lock(); let stop = stopped; condition.unlock()
            if stop { return }
            guard let decoder = videoDecoder else { return }
            let current = packets.currentGeneration
            if current != packetGeneration {
                packetGeneration = current
                videoGeneration = video.generation
                decoder.flush()
                condition.lock(); let target = decodeTarget; condition.unlock()
                decoder.discardBefore = target > 0 ? target : nil
                mvc?.flush(target: target, fallback: baseViewReason)
                mvhevc?.flush(discardBefore: target > 0 ? target : nil)
            }
            let next = packets.next(generation: packetGeneration)
            if next.stale { continue }
            if next.ended {
                for picture in pictures(nil, decoder: decoder, generation: packetGeneration) {
                    video.append(even(picture, from: decoder), generation: videoGeneration)
                }
                video.markEnded(generation: videoGeneration)
                waitForSeekOrStop(packetGeneration)
                continue
            }
            guard let packet = next.packet else { continue }
            let pictures = pictures(packet, decoder: decoder, generation: packetGeneration)
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&owned)
            // The packets stay where they are: a decoder that took them would let the reader run on through the film.
            if decoderIsLost { waitForSeekOrStop(packetGeneration); continue }
            for picture in pictures { video.append(even(picture, from: decoder), generation: videoGeneration) }
            // Hold decoding while enough pictures wait; resume as the renderer takes them.
            while video.level.count >= maximumPictures, packets.currentGeneration == packetGeneration {
                condition.lock(); let stop = stopped; condition.unlock()
                if stop { return }
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
    }

    private func waitForSeekOrStop(_ generation: UInt64) {
        while packets.currentGeneration == generation, !condition.withLock({ stopped }) { Thread.sleep(forTimeInterval: 0.02) }
    }

    private func pictures(_ packet: UnsafeMutablePointer<AVPacket>?, decoder: NativeEngineVideoDecoder,
                          generation: UInt64) -> [CMSampleBuffer] {
        if let mvhevc {
            do { return try mvhevc.decode(packet) } catch NativeMVHEVCDecoder.Failure.lost(let status) {
                PlaybackTrace.emit("multiview decoder lost status=\(status)")
                condition.withLock { lostGeneration = generation; lossStatus = status }
                return []
            } catch {
                // Never a black or one-eyed picture: stop with a failure
                // the player reports (and that a fallback engine can take).
                refuse(.unsupportedVideo("mv-hevc"))
                return []
            }
        }
        guard let mvc else {
            let pictures = (try? decoder.decode(packet)) ?? []
            if decoder.takeRefillRequest() {
                condition.withLock { if packets.currentGeneration == generation { decoderNeedsRefill = true } }
            }
            return pictures
        }
        do {
            let result = try mvc.decode(packet, base: decoder) {
                self.packets.currentGeneration != generation || self.condition.withLock { self.stopped }
            }
            if let reason = mvc.reason, packets.currentGeneration == generation {
                baseViewLock.withLock { baseView = reason }
            }
            return result
        } catch {
            // A scrambled secondary transport is a refusal, not a reason
            // to keep playing a protected disc in mono.
            refuse(.protectedDisc)
            input.close()
            return []
        }
    }

    /// This film can't be shown, whatever is read next. The player still calls `stop`.
    func refuse(_ reason: Failure) {
        condition.withLock { failure = reason; stopped = true; condition.broadcast() }
        video.markEnded(generation: video.generation)
        packets.stop()
        lookback?.close()
    }

    private func performSeek(_ target: Double, switchAudio: Int32?) {
        // What was read ahead belongs to the old place, also when the source
        // has failed for good and refuses the block below. A mark left there
        // made a seek back look full: nothing was read again, and the lost
        // connection was only reported by the no-progress limit.
        resetReadEdges()
        let prerolls = prerollCount
        try? input.withContext { context in
            condition.lock(); let rebuild = rebuildAudio; rebuildAudio = false; condition.unlock()
            if let switchAudio, switchAudio != audioDecoder?.streamIndex || rebuild, let streams = context.pointee.streams,
               switchAudio >= 0, switchAudio < Int32(context.pointee.nb_streams), let stream = streams[Int(switchAudio)],
               stream.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_AUDIO,
               let decoder = makeAudioSource(stream) {
                if let old = audioDecoder, old.streamIndex != switchAudio, let oldStream = streams[Int(old.streamIndex)] {
                    oldStream.pointee.discard = AVDISCARD_ALL
                }
                stream.pointee.discard = AVDISCARD_DEFAULT
                audioDecoder = decoder
            }
            // Behind the network the picture comes first, and `lookback` finds the lines that began before it.
            if !looksBehindTheFilm { prerollSubtitles(in: context, before: target) }
            if timeline != nil {
                // MPEG-TS, HLS and the other loose formats: their seeks can land
                // mid-GOP or after the target, so the keyframe is checked.
                locateKeyframe(in: context, before: target)
            } else {
                // Land on the keyframe at or before the target; frames between it
                // and the target are decoded but not shown, audio is trimmed.
                let found = input.boundedIndexSearch {
                    Self.seekByVideoIndex(context, video: videoIndex, to: target, flags: AVSEEK_FLAG_BACKWARD) >= 0
                        || Self.seekByVideoIndex(context, video: videoIndex, to: target,
                                                flags: AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY) >= 0
                }
                if found || target > 0 { freeStash() }
                if !found, target > 0 { input.refuseUnindexedSkip() }
            }
        }
        findEarlierLines(before: target, hasReadBack: prerollCount != prerolls)
        audioDecoder?.flush()
        audioDecoder?.discardBefore = target > 0 ? target : nil
        hiddenBefore = target > 0 ? target : nil
        segmentStart = nil
    }

    private func findEarlierLines(before target: Double, hasReadBack: Bool) {
        guard let lookback, target > 0.5, !subtitleDecoders.isEmpty, !isCovered(max(0, target - Self.subtitlePreroll), target) else { return }
        let (isShown, chosen) = edgeLock.withLock { (subtitlesShown, shownTracks) }
        guard !condition.withLock({ stopped || pendingSeek != nil }) else { return }
        let place = NativeSubtitleLookback.Place(target: target, tracks: chosen ?? Set(subtitleDecoders.keys),
                                                 timing: audioDecoder?.streamIndex ?? videoIndex, timeline: timeline)
        guard isShown else {
            // A film often opens at its saved place before its subtitles are on. They look from here once they are.
            lookback.remember(place)
            let (isShownNow, tracks) = edgeLock.withLock { (subtitlesShown, shownTracks) }
            if isShownNow { lookback.show(tracks) }
            return
        }
        // They can come on while a local file is being skipped in, too late for its reading back.
        if !hasReadBack { lookback.find(place) }
    }

    // MARK: Subtitle preroll

    /// How far before a seek target subtitles are read, so a line or PGS
    /// picture that started earlier is on screen at the target (KSPlayer uses
    /// the same window).
    static let subtitlePreroll = 10.0

    /// Source-time spans already read from start to end. Subtitle cues from
    /// them are kept, so a seek back into one needs no preroll.
    private var covered: [ClosedRange<Double>] = []
    private var segmentStart: Double?
    /// Side reader only: tracks whose lines the file's own index lists.
    fileprivate var indexedLines = Set<Int32>()
    private(set) var prerollCount = 0

    // MARK: Loose timelines (state; see the extension below)

    /// Set for containers whose timestamps start far from zero or jump
    /// (MPEG-TS/M2TS, MPEG-PS, HLS, WMV, FLV, Ogg, RealMedia). Demux thread only.
    private(set) var timeline: NativeEngineTimeline?
    private var discPositions = [Int32: Int64]()
    /// Per stream: the last packet's raw and playback time, byte and segment start.
    fileprivate var streamClock: [Int32: (raw: Double, playback: Double, duration: Double, byte: Int64, segment: Int64)] = [:]
    /// Packets read while checking a seek's keyframe; handed out before reading on.
    fileprivate var stash: [UnsafeMutablePointer<AVPacket>] = []
    fileprivate let edgeLock = NSLock()
    fileprivate var edges: (video: Double?, audio: Double?) = (nil, nil)
    fileprivate var playhead: Double?
    fileprivate var soundTrail = SoundTrail()
    fileprivate var subtitlesShown = true
    /// The tracks on screen, once the player says which.
    fileprivate var shownTracks: Set<Int32>?

    /// Whether any subtitle track is on screen. While none is, a seek skips
    /// the subtitle preroll: it reads ten seconds of the file before the real
    /// seek (about 100 MB of an 80 Mbps title over the network) to find a line
    /// nobody would see.
    func setSubtitlesShown(_ shown: Bool, tracks: Set<Int32>? = nil) {
        edgeLock.withLock { subtitlesShown = shown; shownTracks = tracks }
        if !shown { lookback?.rest() } else if tracks?.isEmpty != true { lookback?.show(tracks) }
    }

    /// Where the picture is (source time), from the player's clock; bounds
    /// `Limits.videoSecondsAhead`.
    func setPlayhead(_ time: Double) {
        guard time.isFinite else { return }
        edgeLock.withLock { playhead = time }
    }

    /// Seconds of video read past the picture, once both are known.
    var videoSecondsAheadOfPlayhead: Double? {
        edgeLock.withLock {
            guard let video = edges.video, let playhead else { return nil }
            return video - playhead
        }
    }
    /// Seconds of film read and not yet played. nil until something was read after the last seek.
    var secondsInHand: Double? {
        guard let edge = bufferedUntil, let playhead = edgeLock.withLock({ playhead }) else { return nil }
        return max(0, edge - playhead)
    }

    /// Searches behind the film that ran to their end (tests and diagnostics).
    var lookbackCount: Int { lookback?.completedCount ?? 0 }
    /// After a skip. A file on this device is read back for its lines before the skip instead, and is only looked
    /// behind when its subtitles were off then.
    var looksBehindTheFilm: Bool { lookback != nil && input.readsNetwork }

    /// Seek passes the last keyframe check needed (tests and diagnostics).
    fileprivate(set) var lastSeekPasses = 0

    /// What one skip may cost in the formats whose key pictures have to be looked for.
    /// The bytes are 20 seconds of a 100 Mbit/s film; the time keeps clear of the 25 s no-progress limit.
    struct KeyPictureSearch {
        var bytes = 256 * 1_024 * 1_024
        var seconds = 18.0
    }
    /// Tests make it small, before `start`.
    var keyPictureSearch = KeyPictureSearch()

    private func recordCoverage(_ time: Double?) {
        guard let time, time.isFinite else { return }
        let start = segmentStart ?? time
        segmentStart = start
        guard time >= start else { return }
        var span = start...time
        covered.removeAll { existing in
            guard existing.overlaps(span) || existing.upperBound == span.lowerBound else { return false }
            span = min(existing.lowerBound, span.lowerBound)...max(existing.upperBound, span.upperBound)
            return true
        }
        covered.append(span)
    }

    private func isCovered(_ from: Double, _ to: Double) -> Bool {
        covered.contains { $0.lowerBound <= from && $0.upperBound >= to }
    }

    /// Reads only subtitle packets (plus one timing stream, read but not
    /// decoded) from the preroll window up to the target. Audio and video are
    /// discarded at the demuxer, so this costs reading, not decoding.
    private func prerollSubtitles(in context: UnsafeMutablePointer<AVFormatContext>, before target: Double) {
        let from = max(0, target - Self.subtitlePreroll)
        guard !subtitleDecoders.isEmpty, target > 0.5, edgeLock.withLock({ subtitlesShown }), !isCovered(from, target),
              let streams = context.pointee.streams, let packet = av_packet_alloc() else { return }
        defer { var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p) }
        let timing = audioDecoder?.streamIndex ?? videoIndex
        var saved: [(Int, AVDiscard)] = []
        for index in 0..<Int(context.pointee.nb_streams) {
            guard let stream = streams[index] else { continue }
            saved.append((index, stream.pointee.discard))
            let keep = subtitleDecoders[stream.pointee.index] != nil || stream.pointee.index == timing
            stream.pointee.discard = keep ? AVDISCARD_DEFAULT : AVDISCARD_ALL
        }
        var reachedTarget = false
        defer {
            for (index, discard) in saved { streams[index]?.pointee.discard = discard }
            if reachedTarget { recoverIndexedText(in: context, at: target) }
        }
        guard demuxSeek(context, to: from) else { return }
        prerollCount += 1
        for _ in 0..<50_000 {
            condition.lock(); let interrupted = stopped || pendingSeek != nil; condition.unlock()
            if interrupted { return }
            guard readNormalized(context, packet) >= 0 else { return }
            defer { av_packet_unref(packet) }
            if let time = Self.seconds(of: packet, in: context), time >= target {
                reachedTarget = true
                return
            }
            subtitleDecoders[packet.pointee.stream_index]?.decode(packet)
        }
    }

    /// The normal video seek loads Matroska Cues. Use a subtitle index entry
    /// only as a timestamp hint: seeking *by* a sparse subtitle stream can
    /// make FFmpeg walk the file. At most one extra indexed video seek, even
    /// with many languages, and never read from the cue through to the target.
    private func recoverIndexedText(in context: UnsafeMutablePointer<AVFormatContext>, at target: Double) {
        guard input.container == .matroska, target > Self.subtitlePreroll,
              edgeLock.withLock({ subtitlesShown }), let streams = context.pointee.streams,
              let video = streams[Int(videoIndex)] else { return }
        let base = video.pointee.time_base
        guard base.num > 0, base.den > 0 else { return }
        var candidate: Double?
        for (index, decoder) in subtitleDecoders where !decoder.track.isBitmap {
            guard let stream = streams[Int(index)] else { continue }
            let clock = stream.pointee.time_base
            guard clock.num > 0, clock.den > 0 else { continue }
            let scale = Double(clock.num) / Double(clock.den)
            guard let ticks = Int64(exactly: (target / scale).rounded(.down)),
                  let entry = avformat_index_get_entry_from_timestamp(stream, ticks, AVSEEK_FLAG_BACKWARD) else { continue }
            let start = Double(entry.pointee.timestamp) * scale
            guard start >= 0, start < target - Self.subtitlePreroll,
                  !decoder.track.hasCue(startingAt: start) else { continue }
            candidate = max(candidate ?? start, start)
        }
        guard let start = candidate,
              let ticks = Int64(exactly: (start * Double(base.den) / Double(base.num)).rounded(.down)),
              let key = avformat_index_get_entry_from_timestamp(video, ticks, AVSEEK_FLAG_BACKWARD)?.pointee,
              key.timestamp >= 0, key.pos >= 0,
              start - Double(key.timestamp) * Double(base.num) / Double(base.den) <= 5,
              !condition.withLock({ stopped || pendingSeek != nil }),
              let packet = av_packet_alloc() else { return }
        defer { var owned: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&owned) }
        guard input.boundedIndexSearch({
            av_seek_frame(context, videoIndex, key.timestamp, AVSEEK_FLAG_BACKWARD) >= 0
        }) else { return }
        // Keep video packets enabled as a stop clock, even across long
        // subtitle gaps. Read simultaneous signs, not just the first event.
        var bytes = 0
        for _ in 0..<256 {
            guard !condition.withLock({ stopped || pendingSeek != nil }), bytes < 8 * 1_024 * 1_024,
                  av_read_frame(context, packet) >= 0 else { return }
            defer { av_packet_unref(packet) }
            bytes += Int(packet.pointee.size)
            guard let time = Self.seconds(of: packet, in: context) else { continue }
            if packet.pointee.stream_index == videoIndex, time > start + 0.5 { return }
            guard let decoder = subtitleDecoders[packet.pointee.stream_index], !decoder.track.isBitmap,
                  packet.pointee.duration > 0, abs(time - start) < 0.001 else { continue }
            decoder.decode(packet)
        }
    }

    /// A packet's presentation (or decode) time in seconds.
    static func seconds(of packet: UnsafeMutablePointer<AVPacket>, in context: UnsafeMutablePointer<AVFormatContext>) -> Double? {
        let index = Int(packet.pointee.stream_index)
        guard index >= 0, index < Int(context.pointee.nb_streams), let stream = context.pointee.streams?[index] else { return nil }
        let raw = packet.pointee.pts != Int64.min ? packet.pointee.pts : packet.pointee.dts
        guard raw != Int64.min else { return nil }
        let base = stream.pointee.time_base
        guard base.den != 0 else { return nil }
        return Double(raw) * Double(base.num) / Double(base.den)
    }
}

// MARK: - The side reader's own reading

extension NativeEnginePipeline {
    /// Prepares a second reader of the same film: no sound, no pictures, only its lines, into the film's own tracks.
    func openForLines(tracks: [Int32: NativeEngineSubtitleTrack], video: Int32) throws {
        try input.withContext { context in
            videoIndex = video
            for (index, track) in tracks {
                guard index >= 0, index < Int32(context.pointee.nb_streams), let stream = context.pointee.streams?[Int(index)],
                      let decoder = NativeEngineSubtitleDecoder(stream: stream, track: track) else { continue }
                subtitleDecoders[index] = decoder
            }
            guard !subtitleDecoders.isEmpty else { throw Failure.noVideo }
            guard input.container == .matroska else { return }
            // The first seek loads the file's index. What was read at the start of the film is listed too, and says
            // nothing about the rest: only an entry well past it shows that the lines themselves are indexed.
            guard demuxSeek(context, to: 0) else { return }
            for index in subtitleDecoders.keys {
                guard let stream = context.pointee.streams?[Int(index)], case let count = avformat_index_get_entries_count(stream), count > 0,
                      let entry = avformat_index_get_entry(stream, count - 1) else { continue }
                let base = stream.pointee.time_base
                if base.den > 0, Double(entry.pointee.timestamp) * Double(base.num) / Double(base.den) > 30 { indexedLines.insert(index) }
            }
        }
    }

    /// The lines of `tracks` that began before the place's target. `goOn` is asked before every packet: it waits
    /// while the film has none to spare. False when it was cut short.
    func readLines(before place: NativeSubtitleLookback.Place, tracks: Set<Int32>, atMost bytes: Int = NativeSubtitleLookback.maximumBytes,
                   goOn: @escaping () -> Bool) -> Bool {
        (try? input.withContext(reading: .init(atMost: bytes, while: goOn)) { context in
            guard let streams = context.pointee.streams, let packet = av_packet_alloc() else { return false }
            defer { var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p) }
            timeline = place.timeline
            // An MP4's sample table leads straight to each line. Elsewhere one more stream tells how far reading has come.
            let isTabled = input.container == .isoBaseMedia
            for index in 0..<Int32(context.pointee.nb_streams) {
                let isRead = tracks.contains(index) || (!isTabled && index == place.timing)
                streams[Int(index)]?.pointee.discard = isRead ? AVDISCARD_DEFAULT : AVDISCARD_ALL
            }
            var left = tracks
            for index in tracks.intersection(indexedLines) {
                guard let found = readIndexedLine(of: index, in: context, packet, before: place.target, goOn: goOn) else { return false }
                if found { left.remove(index) }
            }
            guard !left.isEmpty else { return true }
            guard goOn(), demuxSeek(context, to: max(0, place.target - Self.subtitlePreroll)) else { return false }
            for _ in 0..<50_000 {
                guard goOn() else { return false }
                let status = readNormalized(context, packet)
                guard status >= 0 else { return status == NativeEngineAudioDecoder.AVERROR_EOF_VALUE }
                defer { av_packet_unref(packet) }
                if let time = Self.seconds(of: packet, in: context), time >= place.target { return true }
                if left.contains(packet.pointee.stream_index) { subtitleDecoders[packet.pointee.stream_index]?.decode(packet) }
            }
            return true
        }) ?? false
    }

    /// Reads the last line an indexed track began before `target`, however long ago. nil: cut short; false: not found.
    private func readIndexedLine(of index: Int32, in context: UnsafeMutablePointer<AVFormatContext>, _ packet: UnsafeMutablePointer<AVPacket>,
                                 before target: Double, goOn: () -> Bool) -> Bool? {
        guard let stream = context.pointee.streams?[Int(index)], stream.pointee.time_base.num > 0, stream.pointee.time_base.den > 0 else { return false }
        let scale = Double(stream.pointee.time_base.num) / Double(stream.pointee.time_base.den)
        guard let ticks = Int64(exactly: (target / scale).rounded(.down)) else { return false }
        // Nothing began before the target: then nothing is up.
        guard let entry = avformat_index_get_entry_from_timestamp(stream, ticks, AVSEEK_FLAG_BACKWARD)?.pointee else { return true }
        guard goOn() else { return nil }
        guard av_seek_frame(context, index, entry.timestamp, AVSEEK_FLAG_BACKWARD) >= 0 else { return false }
        var bytes = 0
        while bytes < 64 * 1_024 * 1_024 {
            guard goOn() else { return nil }
            guard av_read_frame(context, packet) >= 0 else { return false }
            defer { av_packet_unref(packet) }
            bytes += Int(packet.pointee.size)
            guard packet.pointee.stream_index == index else {
                // Reading has passed the line's place without it.
                if let time = Self.seconds(of: packet, in: context), time > Double(entry.timestamp) * scale + 30 { return false }
                continue
            }
            subtitleDecoders[index]?.decode(packet)
            if packet.pointee.pts >= entry.timestamp { return true }
        }
        return false
    }
}

// MARK: - Loose timelines and the buffered edge

extension NativeEnginePipeline {
    /// How far video alone has been read (source time). nil until a video
    /// packet was read after the last seek.
    var videoBufferedUntil: Double? { edgeLock.withLock { edges.video } }

    /// How far audio and video have been read (source time): the end of the
    /// read-ahead buffer. nil until something was read after the last seek.
    var bufferedUntil: Double? {
        edgeLock.withLock {
            switch (edges.video, edges.audio) {
            case let (video?, audio?): soundTrail.isAway ? video : min(video, audio)
            case let (video?, nil): video
            case let (nil, audio?): audio
            case (nil, nil): nil
            }
        }
    }

    fileprivate func resetReadEdges() { edgeLock.withLock { edges = (nil, nil); soundTrail = SoundTrail() } }

    /// The chosen sound has stopped, for a while or for good, and the film
    /// goes on without it. Sound that is read again plays at its own time.
    var soundIsAway: Bool { edgeLock.withLock { soundTrail.isAway } }

    /// Whether the chosen sound is still to be found in what is read.
    fileprivate struct SoundTrail {
        /// Seconds of film read without any sound before it is taken as away. The hard limit can come first.
        static let patience = 30.0
        /// With less than this read past the picture sound is about to run out; with this much it is back.
        static let close = 3.0

        private(set) var isAway = false
        /// The film was read to here when sound was last met, or reading began here.
        private var quietSince: Double?
        /// Sound was met since it was taken as away: it lies behind its picture in the file, and reading on brings it back.
        private var isArriving = false

        mutating func metPicture(at time: Double) { if quietSince == nil { quietSince = time } }

        mutating func metSound(at time: Double, picture: Double?) {
            quietSince = max(picture ?? time, time)
            isArriving = isAway
        }

        /// Asked by the reader before each packet. Sound that still comes, however late, is not away before the hard limit.
        mutating func isWorthReadingOn(noneWaits: Bool, atHardLimit: Bool, picture: Double?, sound: Double?,
                                       playhead: Double?) -> Bool {
            var isQuiet = false
            if let picture, let quietSince { isQuiet = picture - quietSince >= Self.patience }
            if !isAway, noneWaits, atHardLimit || isQuiet, let playhead, (sound ?? -.infinity) < playhead + Self.close {
                isAway = true
                isArriving = false
            }
            return !isAway || (isArriving && !isQuiet)
        }

        mutating func noteReach(of sound: Double?, playhead: Double?) {
            guard isAway, let sound, let playhead, sound >= playhead + Self.close else { return }
            isAway = false
            isArriving = false
        }
    }

    /// Sound that comes back can lie behind the picture. What is over by now is not handed on, or it would be heard late.
    fileprivate func appendSound(_ buffers: [CMSampleBuffer], generation: UInt64) {
        for buffer in buffers {
            let end = CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(buffer), CMSampleBufferGetDuration(buffer)).seconds
            let isOver = edgeLock.withLock { soundTrail.isAway && end <= (playhead ?? -.infinity) }
            if !isOver { audio.append(buffer, generation: generation) }
        }
    }

    /// Called once the sound is appended: whoever finds it back must find it waiting.
    fileprivate func noteSoundIsBack() { edgeLock.withLock { soundTrail.noteReach(of: edges.audio, playhead: playhead) } }

    /// End of file over the network more than 10 s (and 2%) before the
    /// duration the streams declare. Estimated durations don't count. Sound
    /// may stop long before the picture, so the further of the two decides.
    fileprivate func endsEarly() -> Bool {
        guard input.readsNetwork, let opened, opened.durationFromStreams, let duration = opened.duration, duration > 0,
              let edge = edgeLock.withLock({ [edges.video, edges.audio].compactMap { $0 }.max() }) else { return false }
        return edge < duration - max(10, duration * 0.02)
    }

    fileprivate func noteReadEdge(_ index: Int32, _ time: Double?) {
        guard let time, time.isFinite else { return }
        let isVideo = index == videoIndex
        guard isVideo || index == audioDecoder?.streamIndex else { return }
        edgeLock.withLock {
            if isVideo {
                edges.video = max(edges.video ?? time, time)
                soundTrail.metPicture(at: time)
            } else {
                edges.audio = max(edges.audio ?? time, time)
                soundTrail.metSound(at: time, picture: edges.video)
            }
        }
    }

    fileprivate func freeStash() {
        for packet in stash {
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&owned)
        }
        stash.removeAll()
    }

    /// The next packet: anything a seek check already read, then the demuxer.
    fileprivate func nextPacket(_ context: UnsafeMutablePointer<AVFormatContext>, into packet: UnsafeMutablePointer<AVPacket>) -> Int32 {
        while true {
            if !stash.isEmpty {
                var held: UnsafeMutablePointer<AVPacket>? = stash.removeFirst()
                av_packet_move_ref(packet, held)
                av_packet_free(&held)
            } else {
                let status = readNormalized(context, packet)
                if status < 0 { return status }
            }
            guard mvc == nil, packet.pointee.stream_index == videoIndex, let avcLengthSize,
                  let data = packet.pointee.data, packet.pointee.size > 0,
                  let base = NativeBaseView.extract(UnsafeBufferPointer(start: data, count: Int(packet.pointee.size)),
                                                    lengthSize: avcLengthSize) else { return 0 }
            baseViewLock.withLock { if baseView == nil { baseView = .incomplete } }
            if base.isEmpty {
                av_packet_unref(packet)
                if condition.withLock({ stopped || pendingSeek != nil }) { return NativeEngineAudioDecoder.AVERROR_EOF_VALUE }
                continue
            }
            let status = av_packet_make_writable(packet)
            guard status >= 0 else { av_packet_unref(packet); return status }
            base.withUnsafeBufferPointer { packet.pointee.data.update(from: $0.baseAddress!, count: base.count) }
            av_shrink_packet(packet, Int32(base.count))
            return 0
        }
    }

    /// av_read_frame, with timestamps moved onto the playback clock.
    fileprivate func readNormalized(_ context: UnsafeMutablePointer<AVFormatContext>, _ packet: UnsafeMutablePointer<AVPacket>) -> Int32 {
        if let disc = input.discTimeline {
            // The TS demuxer uses 90 kHz for all streams. Some frames in
            // one PES packet inherit its last file position.
            while !condition.withLock({ stopped || pendingSeek != nil }) {
                let status = av_read_frame(context, packet)
                if status < 0 { return status }
                let index = packet.pointee.stream_index
                let position = packet.pointee.pos < 0 ? discPositions[index] : packet.pointee.pos
                discPositions[index] = position
                let pts = packet.pointee.pts, dts = packet.pointee.dts
                let stamp = pts == Int64.min ? dts : pts
                if let position, stamp != Int64.min, let shift = disc.shift(position: position, presentation: stamp) {
                    let movedPTS = pts.addingReportingOverflow(shift)
                    let movedDTS = dts.addingReportingOverflow(shift)
                    if (pts == Int64.min || !movedPTS.overflow) && (dts == Int64.min || !movedDTS.overflow) {
                        if pts != Int64.min { packet.pointee.pts = movedPTS.partialValue }
                        if dts != Int64.min { packet.pointee.dts = movedDTS.partialValue }
                        return status
                    }
                }
                av_packet_unref(packet)
            }
            return NativeEngineAudioDecoder.AVERROR_EOF_VALUE
        }
        let status = av_read_frame(context, packet)
        if status >= 0, timeline != nil { normalize(packet, in: context) }
        return status
    }

    private func normalize(_ packet: UnsafeMutablePointer<AVPacket>, in context: UnsafeMutablePointer<AVFormatContext>) {
        guard var map = timeline else { return }
        let index = packet.pointee.stream_index
        guard index >= 0, index < Int32(context.pointee.nb_streams), let stream = context.pointee.streams?[Int(index)] else { return }
        let base = stream.pointee.time_base
        guard base.num > 0, base.den > 0 else { return }
        // Decode order is monotonic within a run, so it shows a jump cleanly.
        let ticks = packet.pointee.dts != Int64.min ? packet.pointee.dts : packet.pointee.pts
        guard ticks != Int64.min else { return }
        let scale = Double(base.num) / Double(base.den)
        let raw = Double(ticks) * scale
        let previous = streamClock[index]
        let byte: Int64? = packet.pointee.pos >= 0 ? packet.pointee.pos : previous?.byte
        var segment = map.segmentIndex(raw: raw, byte: byte)
        let type = stream.pointee.codecpar?.pointee.codec_type
        // Subtitles are sparse (long gaps are normal); audio and video show jumps.
        if map.mapsBytes, type == AVMEDIA_TYPE_VIDEO || type == AVMEDIA_TYPE_AUDIO, let previous, let byte,
           abs(raw - previous.raw) > NativeEngineTimeline.jump {
            let expected = previous.playback + previous.duration
            if abs(raw + map.segments[segment].offset - expected) > 0.25 {
                map.refine(byte: byte, raw: raw, playback: expected, previousStart: previous.segment)
                timeline = map
                segment = map.segmentIndex(raw: raw, byte: byte)
            }
        }
        var offset = map.segments[segment].offset
        if input.container == .hls {
            // HLS byte positions restart for each fragment. Carry the shift
            // forward per stream instead, joining a reset at the previous
            // packet's end. demuxSeek clears these clocks on a real seek.
            if type == AVMEDIA_TYPE_VIDEO || type == AVMEDIA_TYPE_AUDIO, let previous {
                let step = raw - previous.raw
                if step < -0.5 || step > NativeEngineTimeline.jump {
                    offset = previous.playback + previous.duration - raw
                } else {
                    offset = previous.playback - previous.raw
                }
            } else if type == AVMEDIA_TYPE_SUBTITLE, let picture = streamClock[videoIndex] {
                offset = picture.playback - picture.raw
            }
        }
        guard let shift = Int64(exactly: (offset / scale).rounded()) else { return }
        let pts = packet.pointee.pts, dts = packet.pointee.dts
        let shiftedPTS = pts.addingReportingOverflow(shift), shiftedDTS = dts.addingReportingOverflow(shift)
        guard pts == Int64.min || !shiftedPTS.overflow, dts == Int64.min || !shiftedDTS.overflow else { return }
        if pts != Int64.min { packet.pointee.pts = shiftedPTS.partialValue }
        if dts != Int64.min { packet.pointee.dts = shiftedDTS.partialValue }
        let duration = packet.pointee.duration > 0 ? Double(packet.pointee.duration) * scale : 0
        streamClock[index] = (raw, raw + offset, duration, byte ?? -1, map.segments[segment].byte)
    }

    /// Positions the demuxer at or before `time` (playback clock). Matroska,
    /// MP4 and AVI seek by time exactly as before. A discontinuous file seeks
    /// by byte from its map; a loose one by its raw time, then by byte if the
    /// format has no time seek (KSMEPlayer's fallback).
    @discardableResult
    fileprivate func demuxSeek(_ context: UnsafeMutablePointer<AVFormatContext>, to time: Double, bias: Double = 0) -> Bool {
        input.boundedIndexSearch { position(context, at: time, bias: bias) }
    }

    private func position(_ context: UnsafeMutablePointer<AVFormatContext>, at time: Double, bias: Double) -> Bool {
        if let disc = input.discTimeline {
            discPositions.removeAll()
            return av_seek_frame(context, -1, disc.position(at: time + bias), AVSEEK_FLAG_BYTE) >= 0
        }
        guard let map = timeline else {
            return Self.seekByVideoIndex(context, video: videoIndex, to: time, flags: AVSEEK_FLAG_BACKWARD) >= 0
        }
        streamClock.removeAll()
        // MPEG-TS and MPEG-PS seek by DTS: asking for the first PTS can land
        // *after* the first key picture when pictures reorder, and the film
        // began with its second group of pictures, or, with one group only,
        // showed none. At the origin, start with the first packet.
        if time == 0, input.container == .mpegts || input.container == .mpegps,
           av_seek_frame(context, -1, 0, AVSEEK_FLAG_BYTE) >= 0 { return true }
        let size = context.pointee.pb.map { avio_size($0) }.flatMap { $0 > 0 ? $0 : nil }
        if map.isDiscontinuous, map.mapsBytes, let byte = map.byte(forPlayback: max(0, time + bias), size: size) {
            return av_seek_frame(context, -1, byte, AVSEEK_FLAG_BYTE) >= 0
        }
        let timestamp = Int64((max(0, map.raw(forPlayback: time)) * Double(AV_TIME_BASE)).rounded(.down))
        if av_seek_frame(context, -1, timestamp, AVSEEK_FLAG_BACKWARD) >= 0 { return true }
        if av_seek_frame(context, -1, timestamp, AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY) >= 0 { return true }
        guard Self.seeksByByte(context), let size, let duration = opened?.duration, duration > 0 else { return false }
        let byte = Int64(Double(size) * min(1, max(0, time / duration)))
        return av_seek_frame(context, -1, byte, AVSEEK_FLAG_BYTE) >= 0
    }

    /// A time seek through the video stream's own index.
    ///
    /// `av_seek_frame(-1)` lets FFmpeg choose a "default" stream, and it
    /// avoids any stream marked AVDISCARD_ALL. The subtitle preroll discards
    /// video, so FFmpeg chose the audio stream, and a Matroska audio stream is
    /// only indexed as far as it has been read (the file's Cues list video).
    /// FFmpeg then parsed every cluster from the last read position to the
    /// target: a +300 s skip read the whole span in between, and on a slow
    /// CDN the no-progress limit failed it ("the stream stopped responding").
    /// Naming the video stream uses the Cues and reads at the target.
    static func seekByVideoIndex(_ context: UnsafeMutablePointer<AVFormatContext>, video index: Int32,
                                 to seconds: Double, flags: Int32) -> Int32 {
        let microseconds = Int64((max(0, seconds) * Double(AV_TIME_BASE)).rounded(.down))
        guard index >= 0, index < Int32(context.pointee.nb_streams), let stream = context.pointee.streams?[Int(index)],
              stream.pointee.time_base.num > 0, stream.pointee.time_base.den > 0 else {
            return av_seek_frame(context, -1, microseconds, flags)
        }
        // The same conversion av_seek_frame applies to its default stream.
        let timestamp = av_rescale(microseconds, Int64(stream.pointee.time_base.den),
                                   Int64(AV_TIME_BASE) * Int64(stream.pointee.time_base.num))
        return av_seek_frame(context, index, timestamp, flags)
    }

    /// The formats KSMEPlayer byte-seeks: timestamps may jump, bytes can be
    /// addressed, and not Ogg (its pages don't resynchronise cleanly).
    fileprivate static func seeksByByte(_ context: UnsafeMutablePointer<AVFormatContext>) -> Bool {
        guard let format = context.pointee.iformat?.pointee else { return false }
        let name = format.name.map { String(cString: $0) } ?? ""
        return format.flags & AVFMT_TS_DISCONT != 0 && format.flags & AVFMT_NO_BYTE_SEEK == 0 && name != "ogg"
    }

    private enum KeyframeScan {
        case found(Double, [UnsafeMutablePointer<AVPacket>])
        case none, interrupted
    }

    /// Seeks so reading resumes at a keyframe at or before `target`. A
    /// transport stream's time seek can land mid-GOP, and an HLS seek lands
    /// on the first keyframe after its time, so each landing is checked and
    /// the seek backs off until the keyframe is early enough. In a
    /// discontinuous file the byte estimate is also corrected toward where
    /// the keyframe actually was.
    fileprivate func locateKeyframe(in context: UnsafeMutablePointer<AVFormatContext>, before target: Double) {
        freeStash()
        let margins: [Double] = [0.4, 2, 6, 15, 40, 120]
        let mapped = input.discTimeline != nil || (timeline?.isDiscontinuous == true && timeline?.mapsBytes == true)
        var margin = 0, bias = 0.0, passes = 0
        defer { lastSeekPasses = passes }
        // One budget for all of it: each look reads further back, and a film without marked key pictures has none to find.
        var bytesLeft = keyPictureSearch.bytes
        let deadline = ProcessInfo.processInfo.systemUptime + keyPictureSearch.seconds
        // Read in order, a key picture after the target is of no use. Where the place is
        // an estimate by bytes, how late it is corrects the estimate.
        var end = mapped ? nil : target + 1
        while margin < margins.count, passes < 8, bytesLeft > 0, ProcessInfo.processInfo.systemUptime < deadline {
            passes += 1
            let from = max(0, target - margins[margin])
            guard demuxSeek(context, to: from, bias: bias) else { break }
            var first: Double?
            let scan = scanForKeyframe(context, target: target, giveUpAfter: end, first: &first, bytesLeft: &bytesLeft, deadline: deadline)
            // Nothing usable from here on, so the next look ends where this one began. A second more: pictures are
            // stored out of order. A time far before the place asked for is a damaged one, or says nothing about it.
            if let last = end, let first, first > from - 3 { end = min(last, first + 1) }
            switch scan {
            case .interrupted:
                return
            case .none:
                // No key picture from here on: the target is in the last group of pictures, or in
                // a long one. The one before it is further back, not missing.
                guard from > 0 else { margin = margins.count; continue }
                margin += 1
            case .found(let key, let held):
                if key > target + 0.0005, from > 0 || bias > 0 {
                    held.forEach { var p: UnsafeMutablePointer<AVPacket>? = $0; av_packet_free(&p) }
                    if mapped { bias -= key - from }
                    margin += 1
                    continue
                }
                if mapped, key < from - 3, passes < 6 {
                    // The byte estimate landed well before the window: move it on.
                    held.forEach { var p: UnsafeMutablePointer<AVPacket>? = $0; av_packet_free(&p) }
                    bias += from - key
                    continue
                }
                stash = held
                return
            }
        }
        // No usable keyframe found: read on from a plain seek to the target.
        if !demuxSeek(context, to: target), target > 0 { input.refuseUnindexedSkip() }
    }

    /// Sound and captions kept from before a key picture. Two seconds of them, unless the file is damaged.
    private static let heldBytes = 16 * 1_024 * 1_024

    /// `first`: the first picture met. What is read is taken off `bytesLeft`, tracks nobody plays included.
    private func scanForKeyframe(_ context: UnsafeMutablePointer<AVFormatContext>, target: Double, giveUpAfter end: Double?,
                                 first: inout Double?, bytesLeft: inout Int, deadline: TimeInterval) -> KeyframeScan {
        var held: [UnsafeMutablePointer<AVPacket>] = [], heldSize = 0
        func drop() { held.forEach { var p: UnsafeMutablePointer<AVPacket>? = $0; av_packet_free(&p) } }
        // A playlist's segments are not read through the context's own reader: there the packets are all that is known.
        let start = context.pointee.pb?.pointee.bytes_read ?? 0
        var bytes = 0
        func read() -> Int { max(bytes, Int(clamping: (context.pointee.pb?.pointee.bytes_read ?? start) - start)) }
        defer { bytesLeft -= read() }
        for _ in 0..<20_000 {
            condition.lock(); let interrupted = stopped || pendingSeek != nil; condition.unlock()
            if interrupted { drop(); return .interrupted }
            guard let packet = av_packet_alloc() else { break }
            guard readNormalized(context, packet) >= 0 else {
                var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p)
                break
            }
            bytes += Int(packet.pointee.size)
            if packet.pointee.stream_index == videoIndex {
                if packet.pointee.flags & AV_PKT_FLAG_KEY != 0, let time = Self.seconds(of: packet, in: context) {
                    if first == nil { first = time }
                    held.append(packet)
                    return .found(time, held)
                }
                // Pictures before the first keyframe can't be decoded.
                let time = Self.seconds(of: packet, in: context)
                if first == nil { first = time }
                var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p)
                if let end, let time, time > end { break }
            } else if let time = Self.seconds(of: packet, in: context), time >= target - 1 {
                // Sound and captions muxed just ahead of the keyframe may still be on screen at the target.
                held.append(packet)
                heldSize += Int(packet.pointee.size)
            } else {
                var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p)
            }
            if read() >= bytesLeft || heldSize > Self.heldBytes || ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        drop()
        return .none
    }

    /// Normalises the start time and, for byte-addressable formats, samples
    /// timestamps at even byte steps to find discontinuities. Runs at open.
    fileprivate func buildTimeline(in context: UnsafeMutablePointer<AVFormatContext>) -> NativeEngineTimeline {
        let format = context.pointee
        let start = format.start_time != Int64.min ? Double(format.start_time) / Double(AV_TIME_BASE) : 0
        guard Self.seeksByByte(context), let pb = format.pb, pb.pointee.seekable & AVIO_SEEKABLE_NORMAL != 0,
              videoIndex >= 0, let packet = av_packet_alloc() else { return NativeEngineTimeline(start: start) }
        defer { var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p) }
        let size = avio_size(pb)
        guard size > 0 else { return NativeEngineTimeline(start: start) }
        let steps: Int64 = 10
        var samples: [(byte: Int64, raw: Double)] = []
        for step in 0...steps {
            let byte = step == steps ? max(0, size - 256 * 1_024) : size * step / steps
            if let last = samples.last, byte <= last.byte { continue }
            guard av_seek_frame(context, -1, byte, AVSEEK_FLAG_BYTE) >= 0 else { continue }
            for _ in 0..<600 {
                guard av_read_frame(context, packet) >= 0 else { break }
                defer { av_packet_unref(packet) }
                guard packet.pointee.stream_index == videoIndex, packet.pointee.pos >= 0,
                      let stream = context.pointee.streams?[Int(videoIndex)] else { continue }
                let ticks = packet.pointee.dts != Int64.min ? packet.pointee.dts : packet.pointee.pts
                let base = stream.pointee.time_base
                guard ticks != Int64.min, base.num > 0, base.den > 0 else { continue }
                samples.append((packet.pointee.pos, Double(ticks) * Double(base.num) / Double(base.den)))
                break
            }
        }
        var map = NativeEngineTimeline(samples: samples, start: start, size: size)
        if map.isDiscontinuous { pinBoundaries(&map, samples: samples, in: context, packet: packet) }
        _ = av_seek_frame(context, -1, 0, AVSEEK_FLAG_BYTE)
        return map
    }

    /// Samples only bracket a jump. Narrow each bracket by bisection, then
    /// read across it in order, so the next recording starts exactly one
    /// frame after the last picture of the previous one.
    private func pinBoundaries(_ map: inout NativeEngineTimeline, samples: [(byte: Int64, raw: Double)],
                               in context: UnsafeMutablePointer<AVFormatContext>, packet: UnsafeMutablePointer<AVPacket>) {
        guard let rate = map.byteRate, rate > 0, let stream = context.pointee.streams?[Int(videoIndex)] else { return }
        let base = stream.pointee.time_base
        guard base.num > 0, base.den > 0 else { return }
        let scale = Double(base.num) / Double(base.den)
        let fps = stream.pointee.avg_frame_rate
        let frame = fps.num > 0 && fps.den > 0 ? Double(fps.den) / Double(fps.num) : 0.04
        func video() -> (pos: Int64, raw: Double, duration: Double)? {
            guard packet.pointee.stream_index == videoIndex, packet.pointee.pos >= 0 else { return nil }
            let ticks = packet.pointee.dts != Int64.min ? packet.pointee.dts : packet.pointee.pts
            guard ticks != Int64.min else { return nil }
            let duration = packet.pointee.duration > 0 ? Double(packet.pointee.duration) * scale : frame
            return (packet.pointee.pos, Double(ticks) * scale, duration)
        }
        func firstVideo(at byte: Int64) -> (byte: Int64, raw: Double)? {
            guard av_seek_frame(context, -1, byte, AVSEEK_FLAG_BYTE) >= 0 else { return nil }
            for _ in 0..<600 {
                guard av_read_frame(context, packet) >= 0 else { return nil }
                defer { av_packet_unref(packet) }
                if let found = video() { return (found.pos, found.raw) }
            }
            return nil
        }
        let sorted = samples.sorted { $0.byte < $1.byte }
        var index = 1
        while index < map.segments.count {
            defer { index += 1 }
            let start = map.segments[index].byte
            guard let after = sorted.firstIndex(where: { $0.byte == start }), after > 0 else { continue }
            var low = sorted[after - 1], high = sorted[after]
            for _ in 0..<32 where high.byte - low.byte > 64 * 1_024 {
                guard let probe = firstVideo(at: (low.byte + high.byte) / 2), probe.byte > low.byte, probe.byte < high.byte else { break }
                let fromLow = abs(probe.raw - (low.raw + Double(probe.byte - low.byte) / rate))
                let fromHigh = abs(probe.raw - (high.raw - Double(high.byte - probe.byte) / rate))
                if fromLow <= fromHigh { low = probe } else { high = probe }
            }
            guard av_seek_frame(context, -1, low.byte, AVSEEK_FLAG_BYTE) >= 0 else { continue }
            var previous: (raw: Double, duration: Double)?
            for _ in 0..<20_000 {
                guard av_read_frame(context, packet) >= 0 else { break }
                defer { av_packet_unref(packet) }
                guard let found = video() else { continue }
                if let previous, abs(found.raw - previous.raw) > NativeEngineTimeline.jump {
                    let last = previous.raw + map.segments[index - 1].offset
                    map.refine(byte: found.pos, raw: found.raw, playback: last + previous.duration,
                               previousStart: map.segments[index - 1].byte)
                    break
                }
                previous = (found.raw, found.duration)
                if found.pos > high.byte + 64 * 1_024 { break }
            }
        }
    }
}
