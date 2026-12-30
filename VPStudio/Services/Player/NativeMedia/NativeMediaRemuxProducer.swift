import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Incremental source demux -> fMP4 packets plus authored text cues. The
/// synchronous sink provides backpressure; no unbounded AsyncStream or movie
/// buffer is created here. A publisher/player lifetime is a separate owner.
final class NativeMediaRemuxProducer: @unchecked Sendable {
    typealias TimeBase = NativeRemuxTimestampBootstrap.Rational
    enum Codec: String, Sendable {
        case h264, hevc, av1, vp8, vp9, mpeg2, mpeg4Visual, aac, ac3, eac3, subRip, webVTT, ass, tx3g, pgs
        var isVideo: Bool { [.h264, .hevc, .av1, .vp8, .vp9].contains(self) || legacyFormat != nil }
        var legacyFormat: NativeLegacyVideoFormat? {
            switch self {
            case .mpeg2: .mpeg2Main
            case .mpeg4Visual: .mpeg4Visual
            default: nil
            }
        }
        var isAudio: Bool { self == .aac || self == .ac3 || self == .eac3 }
        var isSubtitle: Bool { isTextSubtitle || self == .pgs }
        var isTextSubtitle: Bool { isMatroskaSubtitle || self == .tx3g }
        var isMatroskaSubtitle: Bool { self == .subRip || self == .webVTT || self == .ass }
    }
    enum Status: Sendable { case idle, running, completed, failed, cancelled }
    enum Failure: Error, Equatable {
        case invalidExecutor, alreadyStarted, cancelled, unsupportedTracks
        case metadataTooLarge, bootstrapLimit, invalidTiming, bufferLimit
        case invalidSubtitle, invalidFragment, invalidSeek, unsupportedSeek, downstream, ffmpeg(Int32)
        case input(NativeMediaInput.Failure)
        case muxer(NativeFragmentMuxer.Failure)
        case bootstrap(NativeRemuxTimestampBootstrap.Failure)
    }
    struct Track: Sendable, Equatable {
        let index: Int32
        let codec: Codec
        let timeBase: TimeBase
        let language: String?
        let title: String?
        let isDefault: Bool
        let isForced: Bool
        let isAudioDescription: Bool
        let isAccessibilityCaption: Bool
        let dolbyVision: NativeDolbyVisionProfile8?
        var hasHDR10Plus = false
        let channels: Int?
        let sampleRate: Int?
        let aacProfile: NativeAACAudioConfiguration.Profile
        let vp8Signal: NativeVideoRendition.VP8SourceSignal?

        var audioFrameDuration: TimeInterval? {
            guard codec.isAudio, let sampleRate, (8_000...192_000).contains(sampleRate) else { return nil }
            return Double(codec == .aac ? aacProfile.samplesPerPacket : 1_536) / Double(sampleRate)
        }

        init(index: Int32, codec: Codec, timeBase: TimeBase, language: String?, title: String?,
             isDefault: Bool, isForced: Bool, channels: Int? = nil, sampleRate: Int? = nil,
             isAudioDescription: Bool = false, aacProfile: NativeAACAudioConfiguration.Profile = .lowComplexity,
             vp8Signal: NativeVideoRendition.VP8SourceSignal? = nil, isAccessibilityCaption: Bool = false,
             dolbyVision: NativeDolbyVisionProfile8? = nil) {
            self.index = index; self.codec = codec; self.timeBase = timeBase
            self.language = language; self.title = title; self.isDefault = isDefault
            self.isForced = isForced; self.channels = channels; self.sampleRate = sampleRate
            self.isAudioDescription = codec.isAudio && isAudioDescription
            self.isAccessibilityCaption = codec.isSubtitle && isAccessibilityCaption
            self.dolbyVision = dolbyVision
            self.aacProfile = aacProfile
            self.vp8Signal = vp8Signal
        }
    }
    struct Manifest: Sendable {
        let sessionID: UUID
        let tracks: [Track]
        let sourceDuration: TimeInterval?
        let requestedSourceTime: TimeInterval
        /// First coded key packet, not a claim about the first visible frame.
        let decodeAnchorSourceTime: TimeInterval
        let timestampShiftMicroseconds: Int64
        let trackOffsets: [Int32: Int64]
        /// Original source DTS in each track's time base. Standalone native
        /// fragment assets normalize their first decode time; a publisher must
        /// retain this origin rather than confusing asset time with source time.
        /// A cold single-fragment request may omit late tracks; their clocks
        /// are checked on delivery, not used to establish the source epoch.
        let trackDecodeStarts: [Int32: Int64]
    }
    struct Initialization: Sendable {
        let trackIndex: Int32
        let timeBase: TimeBase
        let bytes: Data
    }
    struct Fragment: Sendable {
        let trackIndex: Int32
        let sequence: Int
        let timeBase: TimeBase
        let timing: NativeFragmentTiming
        let bytes: Data
        let sourcePacketsRead: Int
        /// Nil for audio; video retains its first packet's coded access type.
        /// Even IDR signaling is not a standalone-decoding/conformance proof.
        let videoAccessPoint: NativeVideoAccessPoint?
    }
    typealias SubtitleCue = NativeSubtitleCue
    struct Completion: Sendable {
        let sourcePacketsRead: Int
        let trackPacketCounts: [Int32: Int]
        let fragmentCounts: [Int32: Int]
    }
    enum Event: Sendable {
        case manifest(Manifest)
        case initialization(Initialization)
        case fragment(Fragment)
        case subtitle(SubtitleCue)
        case completed(Completion)
    }

    private final class TrackState {
        var descriptor: Track
        let stream: UnsafeMutablePointer<AVStream>
        var muxer: NativeFragmentMuxer?
        var offset: Int64 = 0
        var pendingBytes = 0
        var packetCount = 0
        var fragmentCount = 0
        var fragmentStart: Int64?
        /// A soundtrack this piece can do without turned out to have a hole here. Nothing more of it is taken.
        var isLeftOut = false
        /// Its piece was given to the consumer, who may have ended the run with it.
        var isHandedOver = false
        /// Where the sound taken so far ends, in the track's own time base.
        var soundEnd: Int64?
        var lastPresentation: Int64?
        let accessPointFormat: NativeVideoAccessPoint.Format?
        let assHeader: NativeASSDialogue.Header
        var firstVideoAccessPoint: NativeVideoAccessPoint?
        init(descriptor: Track, stream: UnsafeMutablePointer<AVStream>) {
            self.descriptor = descriptor; self.stream = stream
            if descriptor.codec == .ass, let parameters = stream.pointee.codecpar,
               let bytes = parameters.pointee.extradata,
               (1...128 * 1_024).contains(parameters.pointee.extradata_size) {
                assHeader = .init(codecPrivate: Data(bytes: bytes, count: Int(parameters.pointee.extradata_size)))
            } else {
                assHeader = .init()
            }
            if let parameters = stream.pointee.codecpar, let bytes = parameters.pointee.extradata,
               parameters.pointee.extradata_size > 0, parameters.pointee.extradata_size <= 4 * 1_024 * 1_024,
               descriptor.codec == .h264 || descriptor.codec == .hevc {
                accessPointFormat = NativeVideoAccessPoint.Format(codec: descriptor.codec == .h264 ? .h264 : .hevc,
                    configuration: UnsafeRawBufferPointer(start: bytes, count: Int(parameters.pointee.extradata_size)),
                    requiresDolbyVisionRPU: descriptor.dolbyVision != nil)
            } else { accessPointFormat = nil }
        }
    }

    let id = UUID()
    private let input: NativeMediaInput
    private let maximumBufferedBytes: Int
    private let requestedSourceTime: TimeInterval
    private let fragmentBoundaries: [TimeInterval]?
    private let sequentialReadAheadBytes: Int?
    private let generationEnd: TimeInterval?
    private let requiresHDR10Plus: Bool
    private let initialFragmentIndex: Int32
    private let convertedAudioTrackIndices: Set<Int32>
    private let stagedAV1VideoIndex: Int32?
    private let stagedVP8VideoIndex: Int32?
    private let stagedVP9VideoIndex: Int32?
    private let stagedAVCHigh10Index: Int32?
    typealias StagedLegacyVideo = (index: Int32, format: NativeLegacyVideoFormat)
    private let stagedLegacyVideo: StagedLegacyVideo?
    private let indexedTimedTextTracks: [Int32: NativeISOSubtitleTrack]
    private let indexedChapterTracks: [Int32: Int32]
    private let indexedAudioDescriptions: [Int32: Int32]
    private let indexedAACProfiles: [Int32: NativeAACAudioConfiguration.Profile]
    private let matroskaTimedTrackCount: Int?
    private let matroskaCueCatalog: NativeMatroskaCueCatalog?
    private let indexedMatroskaWebVTT: [Int32: NativeMatroskaCueCatalog.Track]
    private let bitmapSubtitleTracks: Set<Int32>
    /// Copied soundtracks nobody asked for. A piece is not refused because one of them stops before the film
    /// does or has a hole: it is waited for a little past the piece, and then left out.
    private let optionalAudioTracks: Set<Int32>
    /// Of those, the ones known to have sound in this piece, however far back in the file: waited for like the
    /// picture. And the ones known to have none, or not enough: not taken at all.
    private let presentAudioTracks: Set<Int32>
    private let absentAudioTracks: Set<Int32>
    /// And the film's only soundtrack once it is known to have ended: silence takes its place to the end of the piece.
    private let endedAudioTracks: Set<Int32>
    /// The soundtracks that had a packet at or after the time asked for, or one without a time. To be read when the run is over.
    private(set) var heardAudioTracks: Set<Int32> = []
    /// The film's first packet of each AC-3 and E-AC-3 soundtrack: its silence is made like it.
    private var openingDolbyPackets: [Int32: Data] = [:]
    /// Sound lies beside its picture in most files. Never more in vain than the network reader keeps for the next piece.
    static let optionalAudioWait: TimeInterval = 1
    static let optionalAudioWaitBytes = 8 * 1_024 * 1_024
    private struct EndRequested: Error {}
    private let lock = NSLock()
    private var currentStatus: Status = .idle
    private var cancellationRequested = false
    var status: Status { lock.withLock { currentStatus } }
    var isCancelled: Bool { lock.withLock { cancellationRequested } }

    init(input: NativeMediaInput, maximumBufferedBytes: Int = 64 * 1_024 * 1_024, seekingToSourceTime: TimeInterval = 0,
         fragmentBoundaries: [TimeInterval]? = nil, endingAtSourceTime: TimeInterval? = nil,
         initialFragmentIndex: Int32 = 1, convertedAudioTrackIndices: Set<Int32> = [], optionalAudioTracks: Set<Int32> = [],
         presentAudioTracks: Set<Int32> = [], absentAudioTracks: Set<Int32> = [], endedAudioTracks: Set<Int32> = [],
         indexedTimedTextTracks: [Int32: NativeISOSubtitleTrack] = [:], indexedAudioDescriptions: [Int32: Int32] = [:],
         indexedChapterTracks: [Int32: Int32] = [:],
         indexedAACProfiles: [Int32: NativeAACAudioConfiguration.Profile] = [:],
         matroskaTimedTrackCount: Int? = nil,
         matroskaCueCatalog: NativeMatroskaCueCatalog? = nil,
         requiresHDR10Plus: Bool = false,
         bitmapSubtitleTracks: Set<Int32> = [],
         sequentialReadAheadBytes: Int? = nil,
         stagedAV1VideoIndex: Int32? = nil, stagedVP8VideoIndex: Int32? = nil, stagedVP9VideoIndex: Int32? = nil,
         stagedAVCHigh10Index: Int32? = nil,
         stagedLegacyVideo: StagedLegacyVideo? = nil) throws {
        guard maximumBufferedBytes > 0, maximumBufferedBytes <= 64 * 1_024 * 1_024 else { throw Failure.bufferLimit }
        guard seekingToSourceTime.isFinite, seekingToSourceTime >= 0,
              seekingToSourceTime < Double(Int64.max) / Double(AV_TIME_BASE) else { throw Failure.invalidSeek }
        self.input = input
        let stagedIndices = [stagedAV1VideoIndex, stagedVP8VideoIndex, stagedVP9VideoIndex,
                             stagedAVCHigh10Index, stagedLegacyVideo?.index].compactMap { $0 }
        guard stagedIndices.count <= 1, stagedIndices.allSatisfy({ (0..<32).contains($0) }) else { throw Failure.unsupportedTracks }
        self.stagedAV1VideoIndex = stagedAV1VideoIndex
        self.stagedVP8VideoIndex = stagedVP8VideoIndex
        self.stagedVP9VideoIndex = stagedVP9VideoIndex
        self.stagedAVCHigh10Index = stagedAVCHigh10Index
        self.stagedLegacyVideo = stagedLegacyVideo
        self.maximumBufferedBytes = maximumBufferedBytes
        guard sequentialReadAheadBytes.map({ (1...1_024 * 1_024).contains($0) }) ?? true else { throw Failure.bufferLimit }
        self.sequentialReadAheadBytes = sequentialReadAheadBytes
        requestedSourceTime = seekingToSourceTime
        if let fragmentBoundaries {
            guard !fragmentBoundaries.isEmpty, fragmentBoundaries.count <= 20_001,
                  fragmentBoundaries.first == 0,
                  fragmentBoundaries.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  zip(fragmentBoundaries, fragmentBoundaries.dropFirst()).allSatisfy({ $0.0 < $0.1 }),
                  fragmentBoundaries.contains(seekingToSourceTime) else { throw Failure.invalidSeek }
        }
        self.fragmentBoundaries = fragmentBoundaries
        if let endingAtSourceTime {
            guard fragmentBoundaries?.first(where: { $0 > seekingToSourceTime }) == endingAtSourceTime
            else { throw Failure.invalidSeek }
        }
        generationEnd = endingAtSourceTime
        self.optionalAudioTracks = endingAtSourceTime == nil ? [] : optionalAudioTracks
        self.presentAudioTracks = presentAudioTracks
        self.absentAudioTracks = absentAudioTracks
        self.endedAudioTracks = endedAudioTracks.intersection(self.optionalAudioTracks)
        guard initialFragmentIndex > 0 else { throw Failure.invalidTiming }
        self.initialFragmentIndex = initialFragmentIndex
        guard matroskaTimedTrackCount.map({ input.container == .matroska && (1...32).contains($0) }) ?? true
        else { throw Failure.unsupportedTracks }
        self.matroskaTimedTrackCount = matroskaTimedTrackCount
        self.matroskaCueCatalog = matroskaCueCatalog
        self.requiresHDR10Plus = requiresHDR10Plus
        let webVTT = matroskaCueCatalog?.tracks.enumerated().compactMap { index, track in
            track.isMatroskaWebVTT ? (Int32(index), track) : nil
        } ?? []
        guard webVTT.isEmpty || (input.container == .matroska && matroskaCueCatalog?.tracks.count == matroskaTimedTrackCount)
        else { throw Failure.unsupportedTracks }
        indexedMatroskaWebVTT = Dictionary(uniqueKeysWithValues: webVTT)
        guard bitmapSubtitleTracks.isEmpty || (input.container == .matroska
            && bitmapSubtitleTracks.allSatisfy({ (0..<32).contains($0) })
            && bitmapSubtitleTracks.isDisjoint(with: convertedAudioTrackIndices)) else { throw Failure.unsupportedTracks }
        self.bitmapSubtitleTracks = bitmapSubtitleTracks
        guard indexedAACProfiles.isEmpty || input.container == .isoBaseMedia,
              indexedAACProfiles.keys.allSatisfy({ (0..<32).contains($0) && !convertedAudioTrackIndices.contains($0) })
        else { throw Failure.unsupportedTracks }
        self.indexedAACProfiles = indexedAACProfiles
        guard convertedAudioTrackIndices.count <= 31, convertedAudioTrackIndices.allSatisfy({ $0 >= 0 }) else { throw Failure.unsupportedTracks }
        self.convertedAudioTrackIndices = convertedAudioTrackIndices
        guard indexedTimedTextTracks.count <= 31,
              indexedTimedTextTracks.allSatisfy({ (0..<32).contains($0.key) && $0.key == $0.value.outputTrackIndex }),
              convertedAudioTrackIndices.isDisjoint(with: indexedTimedTextTracks.keys) else { throw Failure.unsupportedTracks }
        self.indexedTimedTextTracks = indexedTimedTextTracks
        guard indexedChapterTracks.isEmpty || (input.container == .isoBaseMedia
            && indexedChapterTracks.allSatisfy({ (0..<32).contains($0.key) && $0.value > 0 })
            && Set(indexedChapterTracks.values).count == indexedChapterTracks.count
            && indexedChapterTracks.keys.allSatisfy({
                indexedTimedTextTracks[$0] == nil && indexedAudioDescriptions[$0] == nil
                    && indexedAACProfiles[$0] == nil && !convertedAudioTrackIndices.contains($0) && !stagedIndices.contains($0)
            })) else { throw Failure.unsupportedTracks }
        self.indexedChapterTracks = indexedChapterTracks
        guard indexedAudioDescriptions.isEmpty || (input.container == .isoBaseMedia
            && indexedAudioDescriptions.count <= 31
            && indexedAudioDescriptions.allSatisfy({ (0..<32).contains($0.key) && $0.value != 0 })
            && Set(indexedAudioDescriptions.values).count == indexedAudioDescriptions.count
            && convertedAudioTrackIndices.isDisjoint(with: indexedAudioDescriptions.keys)
            && indexedTimedTextTracks.keys.allSatisfy({ indexedAudioDescriptions[$0] == nil })) else { throw Failure.unsupportedTracks }
        self.indexedAudioDescriptions = indexedAudioDescriptions
    }

    deinit { input.cancel() }

    func cancel() {
        lock.lock()
        cancellationRequested = true
        if currentStatus == .idle { currentStatus = .cancelled }
        lock.unlock()
        input.cancel()
    }

    /// Call on a dedicated user-initiated demux worker. The sink is called on
    /// that worker and must release any backpressure wait when cancelled.
    func run(_ sink: (Event) throws -> Void) throws {
        try runWhile { event in try sink(event); return true }
    }

    /// A synchronous consumer may finish a bounded generation after its wanted
    /// fragments. This is a successful stop, not EOF or a fabricated completed
    /// movie. Input is revoked before the next generation can open its source.
    func runWhile(_ sink: (Event) throws -> Bool) throws {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        try lock.withLock {
            guard !cancellationRequested else { throw Failure.cancelled }
            guard currentStatus == .idle else { throw Failure.alreadyStarted }
            currentStatus = .running
        }
        defer { input.cancel() }
        do {
            do {
                try input.withSourceContext { context, reader in
                    try produce(context: context, reader: reader) { event in
                        if try !sink(event) { throw EndRequested() }
                    }
                }
            } catch is EndRequested {}
            try lock.withLock {
                guard !cancellationRequested else { throw Failure.cancelled }
                currentStatus = .completed
            }
        } catch {
            let mapped: Failure
            if let value = error as? Failure { mapped = value }
            else if let value = error as? NativeMediaInput.Failure { mapped = value == .cancelled ? .cancelled : .input(value) }
            else if let value = error as? NativeFragmentMuxer.Failure { mapped = .muxer(value) }
            else if let value = error as? NativeRemuxTimestampBootstrap.Failure { mapped = .bootstrap(value) }
            else { mapped = .invalidFragment }
            let failure = lock.withLock {
                let value: Failure = cancellationRequested ? .cancelled : mapped
                currentStatus = value == .cancelled ? .cancelled : .failed
                return value
            }
            throw failure
        }
    }

    private func produce(context: UnsafeMutablePointer<AVFormatContext>, reader: any NativeMediaByteReader,
                         sink: (Event) throws -> Void) throws {
        let coverArt = try Self.coverArtIndices(in: context) {
            guard input.container == .matroska else { return nil }
            if let matroskaTimedTrackCount { return matroskaTimedTrackCount }
            do { return try NativeMatroskaCueCatalog.read(from: reader).tracks.count }
            catch { throw Failure.unsupportedTracks }
        }
        try validateChapterTracks(in: context)
        let chapterTracks = Set(indexedChapterTracks.keys)
        // Keep independently indexed subtitle descriptors in the manifest.
        // Their parser owns the cues; the generic FFmpeg packet path either
        // doesn't know this mapping or uses different WebVTT conventions.
        let ignoredPackets = coverArt.union(chapterTracks).union(bitmapSubtitleTracks).union(indexedMatroskaWebVTT.keys)
        let (states, mediaTrackCount) = try inventory(context, coverArt: coverArt, chapterTracks: chapterTracks)
        let byIndex = Dictionary(uniqueKeysWithValues: states.map { ($0.descriptor.index, $0) })
        let video = states.first { $0.descriptor.codec.isVideo }!
        let sourceLength = try reader.size()
        guard indexedTimedTextTracks.values.allSatisfy({ $0.sourceByteCount == sourceLength }) else { throw Failure.unsupportedTracks }
        if !indexedMatroskaWebVTT.isEmpty {
            guard matroskaCueCatalog?.tracks.count == mediaTrackCount, matroskaCueCatalog?.sourceLength == sourceLength
            else { throw Failure.unsupportedTracks }
        }
        let required = Set(states.filter { !$0.descriptor.codec.isSubtitle }.map { $0.descriptor.index })
        let duration = context.pointee.duration
        let sourceDuration = duration > 0 && duration != Int64.min ? Double(duration) / Double(AV_TIME_BASE) : nil
        if requestedSourceTime > 0 {
            guard let sourceDuration, requestedSourceTime < sourceDuration else { throw Failure.invalidSeek }
        }
        var packet = av_packet_alloc()
        guard let allocated = packet else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        var prefix: [UnsafeMutablePointer<AVPacket>] = []
        defer {
            for value in prefix { var value: UnsafeMutablePointer<AVPacket>? = value; av_packet_free(&value) }
            av_packet_free(&packet)
        }
        var sourcePacketsRead = 0, bufferedBytes = 0
        var firstDecodeTimes: [Int32: Int64] = [:]
        var videoPackets: [UnsafeMutablePointer<AVPacket>] = []
        var resolved: [Int64]?
        func readPrefix(requiring starts: Set<Int32>) throws {
            while resolved == nil || !starts.isSubset(of: Set(firstDecodeTimes.keys)) {
                try checkCancellation()
                guard prefix.count < 512 else { throw Failure.bootstrapLimit }
                let result = av_read_frame(context, allocated)
                guard result >= 0 else { throw Failure.ffmpeg(result) }
                sourcePacketsRead += 1
                guard sourcePacketsRead <= 10_000 else { throw Failure.bootstrapLimit }
                let index = allocated.pointee.stream_index
                if convertedAudioTrackIndices.contains(index) || ignoredPackets.contains(index) { av_packet_unref(allocated); continue }
                guard let state = byIndex[allocated.pointee.stream_index] else { throw Failure.unsupportedTracks }
                let storage = try Self.packetStorage(allocated.pointee)
                guard storage <= min(maximumBufferedBytes, 8 * 1_024 * 1_024) - bufferedBytes,
                      let copy = av_packet_clone(allocated) else { throw Failure.bootstrapLimit }
                prefix.append(copy)
                bufferedBytes += storage
                av_packet_unref(allocated)
                if state === video {
                    guard videoPackets.count < NativeRemuxTimestampBootstrap.maximumPacketCount else { throw Failure.bootstrapLimit }
                    videoPackets.append(copy)
                    let timings = videoPackets.map {
                        NativeRemuxTimestampBootstrap.Timing(presentation: $0.pointee.pts == Int64.min ? nil : $0.pointee.pts,
                                                            decode: $0.pointee.dts == Int64.min ? nil : $0.pointee.dts)
                    }
                    do {
                        resolved = try NativeRemuxTimestampBootstrap.resolve(timings, timeBase: state.descriptor.timeBase,
                            frameRate: .init(numerator: state.stream.pointee.avg_frame_rate.num, denominator: state.stream.pointee.avg_frame_rate.den))
                        firstDecodeTimes[state.descriptor.index] = resolved![0]
                    } catch NativeRemuxTimestampBootstrap.Failure.insufficientEvidence {
                        resolved = nil
                    }
                } else if required.contains(state.descriptor.index) {
                    guard copy.pointee.dts != Int64.min else { throw Failure.invalidTiming }
                    if firstDecodeTimes[state.descriptor.index] == nil { firstDecodeTimes[state.descriptor.index] = copy.pointee.dts }
                }
            }
            for (value, dts) in zip(videoPackets, resolved!) { value.pointee.dts = dts }
        }
        try readPrefix(requiring: required)
        let soundStarts = firstDecodeTimes
        for value in prefix {
            let packet = value.pointee
            guard let codec = byIndex[packet.stream_index]?.descriptor.codec, codec == .ac3 || codec == .eac3,
                  openingDolbyPackets[packet.stream_index] == nil, let bytes = packet.data, packet.size > 0 else { continue }
            openingDolbyPackets[packet.stream_index] = Data(bytes: bytes, count: Int(packet.size))
        }
        // The timestamp bootstrap already reads the opening access unit for
        // every generation. Capture its authored signal before a cold seek
        // replaces those packets. A later seek anchor cannot set the baseline.
        let dolbyAmbientEnvironment = try Self.dolbyAmbientEnvironment(video: video, opening: videoPackets.first)
        let checksHDR10Plus = input.container == .matroska
            && video.stream.pointee.codecpar.map { NativeHDR10PlusHEVC.supports($0.pointee) } == true
        if checksHDR10Plus {
            guard let opening = videoPackets.first?.pointee, opening.size > 0, let bytes = opening.data,
                  let parameters = video.stream.pointee.codecpar?.pointee, let configuration = parameters.extradata,
                  (23...1_048_576).contains(parameters.extradata_size) else { throw Failure.unsupportedTracks }
            let units = try NativeHEVCParameterSets(configuration: Data(bytes: configuration, count: Int(parameters.extradata_size)))
            video.descriptor.hasHDR10Plus = try units.openingHDR10Plus(
                in: UnsafeRawBufferPointer(start: bytes, count: Int(opening.size)))
        }
        guard !requiresHDR10Plus || video.descriptor.hasHDR10Plus,
              !video.descriptor.hasHDR10Plus || video.descriptor.dolbyVision == nil else { throw Failure.unsupportedTracks }
        let micros = AVRational(num: 1, den: AV_TIME_BASE)
        var earliest: Int64 = 0
        for state in states where required.contains(state.descriptor.index) {
            let converted = av_rescale_q_rnd(firstDecodeTimes[state.descriptor.index]!, state.stream.pointee.time_base, micros, AV_ROUND_DOWN)
            guard converted != Int64.min else { throw Failure.invalidTiming }
            earliest = min(earliest, converted)
        }
        let shift = -earliest
        // Establish the original epoch before seeking. Recomputing it from a
        // later keyframe would make every resume generation start a new clock.
        if requestedSourceTime > 0 {
            for value in prefix { var value: UnsafeMutablePointer<AVPacket>? = value; av_packet_free(&value) }
            prefix.removeAll(); videoPackets.removeAll(); firstDecodeTimes.removeAll()
            resolved = nil; bufferedBytes = 0
            let target = try Self.ticks(requestedSourceTime, base: video.descriptor.timeBase,
                                        exactFrame: input.container == .avi)
            // avformat_seek_file ignores BACKWARD; the maximum must be target.
            let result = avformat_seek_file(context, video.descriptor.index, Int64.min, target, target, 0)
            guard result >= 0 else { throw Failure.ffmpeg(result) }
            // The opening prefix already proved the shared epoch. A cold
            // fragment only needs the keyframe clock here; waiting for audio
            // in this prefix mistakes mux interleave for missing video DTS.
            try readPrefix(requiring: generationEnd == nil ? required : [video.descriptor.index])
        }
        if let sequentialReadAheadBytes, let adjustable = reader as? any NativeMediaReadAheadControlling {
            try adjustable.setReadAhead(bytes: min(sequentialReadAheadBytes, adjustable.maximumReadAheadBytes))
        }
        guard let firstVideo = videoPackets.first, firstVideo.pointee.pts != Int64.min,
              firstVideo.pointee.flags & AV_PKT_FLAG_KEY != 0 else { throw Failure.invalidTiming }
        let sourceBase = video.descriptor.timeBase
        let anchor: TimeInterval
        if input.container == .avi {
            // idx1 boundaries are integer frame ordinals times one tick.
            // Divide first, as the index does: multiplying before division
            // can put the exact same keyframe just after the requested bound.
            anchor = Double(firstVideo.pointee.pts) * (Double(sourceBase.numerator) / Double(sourceBase.denominator))
        } else {
            anchor = Double(firstVideo.pointee.pts) * Double(sourceBase.numerator) / Double(sourceBase.denominator)
        }
        // In whole ticks: the same instant, calculated two ways, may differ in its last digit.
        if requestedSourceTime > 0, try firstVideo.pointee.pts > Self.ticks(requestedSourceTime, base: sourceBase,
                                                                          exactFrame: input.container == .avi) {
            throw Failure.invalidSeek
        }
        var restoredCaptions: [SubtitleCue] = []
        func restoresPacketCaption(_ state: TrackState) -> Bool {
            state.descriptor.codec.isMatroskaSubtitle && indexedMatroskaWebVTT[state.descriptor.index] == nil
        }
        if requestedSourceTime > 0, states.contains(where: restoresPacketCaption) {
            do {
                let catalog = try matroskaCueCatalog ?? NativeMatroskaCueCatalog.read(from: reader)
                guard catalog.sourceLength == sourceLength else { throw Failure.unsupportedSeek }
                guard catalog.tracks.count == mediaTrackCount else { throw Failure.unsupportedSeek }
                for state in states {
                    let ordinal = Int(state.descriptor.index)
                    guard catalog.tracks.indices.contains(ordinal) else { throw Failure.unsupportedSeek }
                    let track = catalog.tracks[ordinal]
                    let matches: Bool
                    switch state.descriptor.codec {
                    case .h264: matches = track.type == 1 && track.codecID == "V_MPEG4/ISO/AVC"
                    case .hevc: matches = track.type == 1 && track.codecID == "V_MPEGH/ISO/HEVC"
                    case .av1: matches = track.type == 1 && track.codecID == "V_AV1"
                    case .vp8: matches = track.type == 1 && track.codecID == "V_VP8" && track.codecPrivate.isEmpty
                    case .vp9: matches = track.type == 1 && track.codecID == "V_VP9"
                    case .mpeg2, .mpeg4Visual:
                        matches = state.stream.pointee.codecpar.map { parameters in
                            state.descriptor.codec.legacyFormat?.canStageMatroska(track, probed: parameters.pointee) == true
                        } ?? false
                    case .aac: matches = track.type == 2 && (track.codecID == "A_AAC" || track.codecID.hasPrefix("A_AAC/"))
                    case .ac3: matches = track.type == 2 && track.codecID == "A_AC3"
                    case .eac3: matches = track.type == 2 && track.codecID == "A_EAC3"
                    case .subRip: matches = track.type == 17 && track.codecID == "S_TEXT/UTF8"
                    case .webVTT: matches = track.isWebVTT
                    case .ass: matches = track.isASS
                    case .pgs: matches = track.isPGS && bitmapSubtitleTracks.contains(state.descriptor.index)
                    case .tx3g: matches = false
                    }
                    guard state.descriptor.index == Int32(ordinal), matches else { throw Failure.unsupportedSeek }
                }
                let scale = Double(catalog.timestampScaleNanoseconds) / 1_000_000_000
                let earliestPicture = videoPackets.map { Double($0.pointee.pts) * Double(video.descriptor.timeBase.numerator) / Double(video.descriptor.timeBase.denominator) }.min() ?? anchor
                let start = max(0, min(earliestPicture, requestedSourceTime)) / scale
                let end = requestedSourceTime / scale
                guard start.isFinite, end.isFinite, end < Double(Int64.max - 1) else { throw Failure.unsupportedSeek }
                var restoredBytes = 0
                for state in states where restoresPacketCaption(state) {
                    let ordinal = Int(state.descriptor.index)
                    let interval = try catalog.subtitleInterval(trackNumber: catalog.tracks[ordinal].number,
                        sourceStart: Int64(start.rounded(.down)), sourceEnd: Int64(end.rounded(.down)) + 1,
                        timestampShiftMicroseconds: shift, from: reader)
                    guard interval.cues.count <= 1_024 - restoredCaptions.count else { throw Failure.bufferLimit }
                    for cue in interval.cues {
                        guard cue.payloadByteCount <= min(maximumBufferedBytes, 4 * 1_024 * 1_024) - restoredBytes else { throw Failure.bufferLimit }
                        restoredBytes += cue.payloadByteCount
                    }
                    restoredCaptions += interval.cues
                }
            } catch let failure as Failure { throw failure }
            catch { throw Failure.unsupportedSeek }
        }
        var initializationBytes = 0
        for state in states {
            state.offset = av_rescale_q_rnd(shift, micros, state.stream.pointee.time_base, AV_ROUND_UP)
            guard state.offset >= 0 else { throw Failure.invalidTiming }
            if !state.descriptor.codec.isSubtitle && state.descriptor.codec != .vp8 {
                let writer = try NativeFragmentMuxer(stream: UnsafePointer(state.stream), timestampOffset: state.offset,
                    maximumFragmentBytes: maximumBufferedBytes, initialFragmentIndex: initialFragmentIndex,
                    authorsUntrimmedAAC: indexedAACProfiles[state.descriptor.index] != nil,
                    legacySource: state.descriptor.codec.legacyFormat, avcHigh10Source: state.descriptor.index == stagedAVCHigh10Index,
                    dolbyVision: state.descriptor.dolbyVision,
                    dolbyAmbientEnvironment: state === video ? dolbyAmbientEnvironment : nil,
                    hdr10Plus: state === video && checksHDR10Plus ? state.descriptor.hasHDR10Plus : nil,
                    isCancelled: { [weak self] in self?.isCancelled ?? true })
                state.muxer = writer
            }
        }
        try emit(.manifest(Manifest(sessionID: id, tracks: states.map(\.descriptor),
            sourceDuration: sourceDuration, requestedSourceTime: requestedSourceTime, decodeAnchorSourceTime: anchor,
            timestampShiftMicroseconds: shift, trackOffsets: Dictionary(uniqueKeysWithValues: states.map { ($0.descriptor.index, $0.offset) }),
            trackDecodeStarts: firstDecodeTimes)), sink)
        var publishedInitializations = Set<Int32>()
        func publishInitialization(_ state: TrackState) throws {
            if let muxer = state.muxer, !muxer.initialization.isEmpty,
               !publishedInitializations.contains(state.descriptor.index) {
                guard muxer.initialization.count <= 4 * 1_024 * 1_024 - initializationBytes else { throw Failure.metadataTooLarge }
                initializationBytes += muxer.initialization.count
                try emit(.initialization(Initialization(trackIndex: state.descriptor.index,
                    timeBase: Self.timeBase(muxer.outputTimeBase), bytes: muxer.initialization)), sink)
                publishedInitializations.insert(state.descriptor.index)
            }
        }
        for state in states { try publishInitialization(state) }
        for cue in restoredCaptions { try emit(.subtitle(cue), sink) }
        var pendingBytes = 0, skippedDeliveredBytes = 0
        var audioBoundary = Dictionary(uniqueKeysWithValues: states.filter { $0.descriptor.codec.isAudio }.map { state in
            (state.descriptor.index, fragmentBoundaries?.firstIndex(where: { $0 > requestedSourceTime }) ?? 0)
        })
        func flush(_ state: TrackState, final: Bool = false) throws {
            guard state.descriptor.codec.legacyFormat == nil, state.descriptor.index != stagedAVCHigh10Index,
                  let muxer = state.muxer else { return }
            let bytes = try final ? muxer.finish() : muxer.finishFragment()
            try publishInitialization(state)
            guard !bytes.isEmpty else { return }
            let timing: NativeFragmentTiming
            do { timing = try NativeFragmentTiming(fragment: bytes) } catch { throw Failure.invalidFragment }
            pendingBytes -= state.pendingBytes
            state.pendingBytes = 0
            state.isHandedOver = true
            try emit(.fragment(Fragment(trackIndex: state.descriptor.index, sequence: state.fragmentCount,
                timeBase: Self.timeBase(muxer.outputTimeBase), timing: timing, bytes: bytes, sourcePacketsRead: sourcePacketsRead,
                videoAccessPoint: state.firstVideoAccessPoint)), sink)
            state.firstVideoAccessPoint = nil
            state.fragmentCount += 1
        }
        func isOptional(_ state: TrackState) -> Bool {
            state.descriptor.codec.isAudio && optionalAudioTracks.contains(state.descriptor.index)
        }
        /// Everything that was asked for is made; only soundtracks nobody asked for are missing.
        func lacksOnlyOptionalAudio(exceptPresent: Bool = false) -> Bool {
            !optionalAudioTracks.isEmpty && states.allSatisfy { state in
                state.fragmentCount > 0 || state.isLeftOut || state.descriptor.codec.isSubtitle
                    || isOptional(state) && !(exceptPresent && presentAudioTracks.contains(state.descriptor.index))
                    // These are made by their own encoder and never get a piece here.
                    || state.descriptor.codec.legacyFormat != nil
                    || [stagedAV1VideoIndex, stagedVP8VideoIndex, stagedVP9VideoIndex, stagedAVCHigh10Index].contains(state.descriptor.index)
            }
        }
        /// Text and a picture that has its own encoder never get a piece here. Past the piece they say nothing about the
        /// sound that is still looked for, and must not end the search.
        func isPastThePieceWithoutOneOfItsOwn(_ state: TrackState, _ source: AVPacket) -> Bool {
            guard let generationEnd, source.pts != Int64.min, state.descriptor.codec.isSubtitle || state.descriptor.codec == .vp8
                    || state.descriptor.codec.legacyFormat != nil || state.descriptor.index == stagedAVCHigh10Index else { return false }
            return Double(source.pts) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator) > generationEnd + 2
        }
        func leaveOut(_ state: TrackState) {
            state.isLeftOut = true
            pendingBytes -= state.pendingBytes
            state.pendingBytes = 0
            state.fragmentStart = nil
        }
        for state in states where isOptional(state) && absentAudioTracks.contains(state.descriptor.index) { leaveOut(state) }
        func append(_ value: UnsafeMutablePointer<AVPacket>) throws {
            try checkCancellation()
            if convertedAudioTrackIndices.contains(value.pointee.stream_index)
                || indexedTimedTextTracks[value.pointee.stream_index] != nil
                || ignoredPackets.contains(value.pointee.stream_index) { return }
            guard let state = byIndex[value.pointee.stream_index] else { throw Failure.unsupportedTracks }
            let source = value.pointee
            if state.descriptor.codec.isAudio, source.dts == Int64.min
                || Double(source.dts) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator) >= requestedSourceTime {
                heardAudioTracks.insert(state.descriptor.index)
            }
            if state.isLeftOut { return }
            if let generationEnd, !optionalAudioTracks.isEmpty, source.pts != Int64.min, !isOptional(state) {
                let time = Double(source.pts) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator)
                if time > generationEnd + Self.optionalAudioWait || skippedDeliveredBytes > Self.optionalAudioWaitBytes,
                   lacksOnlyOptionalAudio(exceptPresent: true) { throw EndRequested() }
            }
            if generationEnd != nil, state.fragmentCount > 0 || isPastThePieceWithoutOneOfItsOwn(state, source) {
                // A/V can be ordered differently on disk. We have already
                // checked and emitted this track's interval; don't accumulate
                // a second fragment while scanning for the missing tracks.
                let bytes = try Self.packetStorage(source)
                guard bytes <= maximumBufferedBytes - skippedDeliveredBytes else {
                    if lacksOnlyOptionalAudio() { throw EndRequested() }
                    throw Failure.bufferLimit
                }
                skippedDeliveredBytes += bytes
                return
            }
            guard source.pts != Int64.min, source.duration > 0 else {
                if isOptional(state) { return leaveOut(state) }
                throw Failure.invalidTiming
            }
            if let generationEnd {
                guard Double(source.pts) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator) <= generationEnd + 2 else {
                    if isOptional(state) { return leaveOut(state) }
                    if lacksOnlyOptionalAudio() { throw EndRequested() }
                    throw Failure.invalidTiming
                }
            }
            if state.descriptor.codec == .vp8 || state.descriptor.codec.legacyFormat != nil || state.descriptor.index == stagedAVCHigh10Index {
                // Some translated tracks have a private initializer only;
                // VP8 carries its source signal in the manifest, not MP4.
                // The independent decoder/encoder owns all picture delivery.
                state.packetCount += 1
                return
            }
            if fragmentBoundaries != nil, requestedSourceTime > 0, state.descriptor.codec.isAudio,
               Double(source.dts) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator) < requestedSourceTime {
                return
            }
            if let muxer = state.muxer {
                let startsFragment: Bool
                if state === video {
                    guard state.packetCount > 0 || source.flags & AV_PKT_FLAG_KEY != 0 else { throw Failure.invalidTiming }
                    startsFragment = source.flags & AV_PKT_FLAG_KEY != 0
                } else {
                    if let fragmentBoundaries {
                        let boundary = audioBoundary[state.descriptor.index]!
                        let time = Double(source.dts) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator)
                        startsFragment = boundary < fragmentBoundaries.count && time >= fragmentBoundaries[boundary]
                        if startsFragment {
                            guard boundary + 1 == fragmentBoundaries.count || time < fragmentBoundaries[boundary + 1] else {
                                if isOptional(state) { return leaveOut(state) }
                                throw Failure.invalidTiming
                            }
                            audioBoundary[state.descriptor.index] = boundary + 1
                        }
                    } else {
                        let elapsed = state.fragmentStart.map { source.dts.subtractingReportingOverflow($0) }
                        if let elapsed, elapsed.overflow { throw Failure.invalidTiming }
                        startsFragment = elapsed.map { Double($0.partialValue) * Double(state.descriptor.timeBase.numerator) / Double(state.descriptor.timeBase.denominator) >= 2 } ?? false
                    }
                }
                if startsFragment, state.fragmentStart != nil {
                    try flush(state)
                    state.fragmentStart = nil
                    if generationEnd != nil {
                        guard state.fragmentCount == 1 else { throw Failure.invalidFragment }
                        return
                    }
                }
                let storage = try Self.packetStorage(source)
                guard storage <= maximumBufferedBytes - pendingBytes else { throw Failure.bufferLimit }
                if state === video, state.fragmentStart == nil {
                    state.firstVideoAccessPoint = state.accessPointFormat?.classify(
                        UnsafeRawBufferPointer(start: source.data, count: Int(source.size))) ?? .unknown
                }
                try muxer.append(value)
                if let length = state.descriptor.audioFrameDuration {
                    // The last packet can say that less than a whole frame of it counts. It is decoded as a whole one.
                    let frame = Int64(length * Double(state.descriptor.timeBase.denominator) / Double(state.descriptor.timeBase.numerator))
                    state.soundEnd = source.dts + max(source.duration, frame)
                }
                state.pendingBytes += storage
                pendingBytes += storage
                if state.fragmentStart == nil { state.fragmentStart = source.dts }
            } else {
                guard source.size <= 32_768, source.size >= 0, source.data != nil else { throw Failure.invalidSubtitle }
                let data = Data(bytes: source.data!, count: Int(source.size))
                guard var text = String(data: data, encoding: .utf8), !text.contains("\0"),
                      state.lastPresentation.map({ source.pts >= $0 }) ?? true else { throw Failure.invalidSubtitle }
                let shifted = source.pts.addingReportingOverflow(state.offset)
                let end = shifted.partialValue.addingReportingOverflow(source.duration)
                guard !shifted.overflow, !end.overflow else { throw Failure.invalidTiming }
                let webVTT: NativeWebVTTCue?
                if state.descriptor.codec == .webVTT {
                    guard source.side_data_elems >= 0, source.side_data_elems <= 64,
                          source.side_data_elems == 0 || source.side_data != nil else { throw Failure.invalidSubtitle }
                    func sideText(_ type: AVPacketSideDataType) throws -> String? {
                        var size = 0
                        guard let bytes = av_packet_get_side_data(value, type, &size) else { return nil }
                        guard size >= 0, size <= 4_096,
                              let text = String(data: Data(bytes: bytes, count: size), encoding: .utf8) else { throw Failure.invalidSubtitle }
                        return text
                    }
                    webVTT = try NativeWebVTTCue(identifier: sideText(AV_PKT_DATA_WEBVTT_IDENTIFIER),
                        settings: sideText(AV_PKT_DATA_WEBVTT_SETTINGS), text: text)
                } else if state.descriptor.codec == .ass {
                    do { webVTT = try NativeASSDialogue.cue(packet: text, header: state.assHeader) }
                    catch { throw Failure.invalidSubtitle }
                    guard let webVTT else {
                        state.lastPresentation = source.pts
                        state.packetCount += 1
                        return
                    }
                    text = webVTT.text
                } else if state.descriptor.codec == .subRip {
                    let payload = NativeSubtitleWebVTT.subRipPayload(text)
                    text = payload.text
                    webVTT = payload.webVTT
                } else {
                    webVTT = nil
                }
                let restored = restoredCaptions.contains { cue in
                    cue.trackIndex == state.descriptor.index && cue.text == text && cue.webVTT == webVTT &&
                    av_compare_ts(cue.start, cue.timeBase.avValue, shifted.partialValue, state.stream.pointee.time_base) == 0 &&
                    av_compare_ts(cue.duration, cue.timeBase.avValue, source.duration, state.stream.pointee.time_base) == 0
                }
                if !restored {
                    try emit(.subtitle(SubtitleCue(trackIndex: state.descriptor.index, start: shifted.partialValue,
                        duration: source.duration, timeBase: state.descriptor.timeBase, text: text, webVTT: webVTT,
                        webVTTClockOffsetMilliseconds: av_rescale_q_rnd(state.offset, state.stream.pointee.time_base,
                            AVRational(num: 1, den: 1_000), AV_ROUND_NEAR_INF))), sink)
                }
                state.lastPresentation = source.pts
            }
            state.packetCount += 1
        }
        func readPiece() throws {
            for value in prefix { try append(value) }
            // Release the bounded prefix as soon as it is consumed, not at EOF.
            for value in prefix { var value: UnsafeMutablePointer<AVPacket>? = value; av_packet_free(&value) }
            prefix.removeAll()
            videoPackets.removeAll()
            while true {
                try checkCancellation()
                let result = av_read_frame(context, allocated)
                if result == -541_478_725 { break }
                guard result >= 0 else { throw Failure.ffmpeg(result) }
                sourcePacketsRead += 1
                if generationEnd != nil, sourcePacketsRead > 200_000 {
                    if lacksOnlyOptionalAudio() { throw EndRequested() }
                    throw Failure.bufferLimit
                }
                try append(allocated)
                av_packet_unref(allocated)
            }
        }
        /// The film's only sound ended before this piece did: silence goes on in its steps to the end of the piece.
        func addSilence() throws {
            for state in states where endedAudioTracks.contains(state.descriptor.index) && !state.isHandedOver && !state.isLeftOut {
                let track = state.descriptor
                guard let generationEnd, let muxer = state.muxer, let unit = silentUnit(for: track),
                      let length = track.audioFrameDuration, let first = soundStarts[track.index] else { continue }
                let tick = Double(track.timeBase.numerator) / Double(track.timeBase.denominator)
                func ticks(_ step: Int) -> Int64 { first + Int64((Double(step) * length / tick).rounded()) }
                let from = state.soundEnd.map { Double($0) * tick - length / 2 } ?? requestedSourceTime
                var step = max(0, Int((from - Double(first) * tick) / length) - 1)
                while Double(ticks(step)) * tick < from { step += 1 }
                while Double(ticks(step)) * tick < generationEnd {
                    try checkCancellation()
                    var packet = av_packet_alloc()
                    defer { av_packet_free(&packet) }
                    guard let silent = packet, av_new_packet(silent, Int32(unit.count)) >= 0 else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
                    unit.copyBytes(to: silent.pointee.data, count: unit.count)
                    silent.pointee.pts = ticks(step)
                    silent.pointee.dts = ticks(step)
                    silent.pointee.duration = ticks(step + 1) - ticks(step)
                    silent.pointee.stream_index = track.index
                    silent.pointee.flags = AV_PKT_FLAG_KEY
                    try muxer.append(silent)
                    step += 1
                }
                try flush(state)
            }
        }
        do { try readPiece() } catch let end as EndRequested {
            try addSilence()
            throw end
        }
        try addSilence()
        for state in states where generationEnd == nil || state.fragmentCount == 0 {
            if isOptional(state), state.fragmentStart == nil { continue }
            try flush(state, final: true)
        }
        try emit(.completed(Completion(sourcePacketsRead: sourcePacketsRead,
            trackPacketCounts: Dictionary(uniqueKeysWithValues: states.map { ($0.descriptor.index, $0.packetCount) }),
            fragmentCounts: Dictionary(uniqueKeysWithValues: states.map { ($0.descriptor.index, $0.fragmentCount) }))), sink)
    }

    /// One silent packet that fits the soundtrack, or nil where that would be a guess. To be asked once the run has opened the film.
    func silentUnit(for track: Track) -> Data? {
        switch track.codec {
        case .aac: track.aacProfile == .lowComplexity ? NativeAACSilence.unit(channels: track.channels) : nil
        case .ac3, .eac3: openingDolbyPackets[track.index].flatMap(NativeDolbySilence.unit(like:))
        default: nil
        }
    }

    private static func dolbyAmbientEnvironment(video: TrackState, opening: UnsafeMutablePointer<AVPacket>?) throws -> Data? {
        guard video.descriptor.dolbyVision?.compatibility == .hlg else { return nil }
        guard let opening = opening?.pointee, opening.flags & AV_PKT_FLAG_KEY != 0, opening.size > 0,
              let bytes = opening.data, let parameters = video.stream.pointee.codecpar?.pointee,
              let configuration = parameters.extradata, (23...1_048_576).contains(parameters.extradata_size) else {
            throw Failure.unsupportedTracks
        }
        let packet = UnsafeRawBufferPointer(start: bytes, count: Int(opening.size))
        guard video.accessPointFormat?.classify(packet) == .idr else { throw Failure.unsupportedTracks }
        let evidence = try NativeHEVCParameterSets(
            configuration: Data(bytes: configuration, count: Int(parameters.extradata_size)), checksAmbientEnvironment: true)
        let signalled = try evidence.openingAmbientEnvironment(in: packet)
        guard signalled == nil || evidence.ambientEnvironment == nil || evidence.ambientEnvironment == signalled,
              let ambient = evidence.ambientEnvironment ?? signalled else { throw Failure.unsupportedTracks }
        return ambient
    }

    /// FFmpeg exposes Matroska cover Attachments as video streams and queues
    /// their still packets at open/seek. Only an attachment after all verified
    /// TrackEntry records can be omitted; an actual second video still fails.
    static func coverArtIndices(in context: UnsafePointer<AVFormatContext>,
                                timedTrackCount: () throws -> Int?) throws -> Set<Int32> {
        guard context.pointee.nb_streams > 0, context.pointee.nb_streams <= 32 else { throw Failure.unsupportedTracks }
        let count = Int(context.pointee.nb_streams)
        var result = Set<Int32>(), remainingBytes = 4 * 1_024 * 1_024
        var provenTimedCount: Int?
        for ordinal in 0..<count {
            guard let stream = context.pointee.streams[ordinal] else { throw Failure.unsupportedTracks }
            guard stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC != 0 else { continue }
            if provenTimedCount == nil { provenTimedCount = try timedTrackCount() }
            let packet = stream.pointee.attached_pic
            let size = Int(packet.size)
            guard let timed = provenTimedCount, timed > 0, ordinal >= timed,
                  stream.pointee.index == Int32(ordinal), packet.stream_index == Int32(ordinal),
                  size > 0, size <= 2 * 1_024 * 1_024, size <= remainingBytes, let data = packet.data,
                  let parameters = stream.pointee.codecpar, parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO
            else { throw Failure.unsupportedTracks }
            let signature: [UInt8]
            switch parameters.pointee.codec_id {
            case AV_CODEC_ID_MJPEG: signature = [0xff, 0xd8, 0xff]
            case AV_CODEC_ID_PNG: signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
            default: throw Failure.unsupportedTracks
            }
            guard size >= signature.count, UnsafeBufferPointer(start: data, count: signature.count).elementsEqual(signature)
            else { throw Failure.unsupportedTracks }
            remainingBytes -= size
            result.insert(Int32(ordinal))
        }
        return result
    }

    private func validateChapterTracks(in context: UnsafePointer<AVFormatContext>) throws {
        for (index, id) in indexedChapterTracks {
            guard Int(index) < Int(context.pointee.nb_streams), let stream = context.pointee.streams[Int(index)],
                  stream.pointee.index == index, stream.pointee.id == id, let parameters = stream.pointee.codecpar,
                  parameters.pointee.codec_tag == 0x74786574 /* text */ else { throw Failure.unsupportedTracks }
            // The MOV demuxer can classify the same legacy text as chapter
            // data or leave it as a subtitle when a chpl table already exists.
            let codec = parameters.pointee
            let data = codec.codec_type == AVMEDIA_TYPE_DATA && codec.codec_id == AV_CODEC_ID_BIN_DATA
            let text = codec.codec_type == AVMEDIA_TYPE_SUBTITLE && codec.codec_id == AV_CODEC_ID_MOV_TEXT
            guard data || text else { throw Failure.unsupportedTracks }
        }
    }

    private func inventory(_ context: UnsafeMutablePointer<AVFormatContext>, coverArt: Set<Int32>,
                           chapterTracks: Set<Int32>) throws -> ([TrackState], Int) {
        var result: [TrackState] = [], videoCount = 0, convertedFound = Set<Int32>(), timedTextFound = Set<Int32>()
        var firstAttachment: Int?, fontBytes = 0
        for index in 0..<Int(context.pointee.nb_streams) {
            guard let stream = context.pointee.streams[index], let parameters = stream.pointee.codecpar else { throw Failure.unsupportedTracks }
            if chapterTracks.contains(stream.pointee.index) { continue }
            if coverArt.contains(stream.pointee.index) {
                firstAttachment = firstAttachment ?? index
                continue
            }
            if parameters.pointee.codec_type == AVMEDIA_TYPE_ATTACHMENT {
                // ASS typefaces are not timed tracks and native dialogue does
                // not load them. Preserve the ordinal mapping for real tracks.
                let bytes = Int(parameters.pointee.extradata_size)
                guard input.container == .matroska, result.contains(where: { $0.descriptor.codec == .ass }),
                      [AV_CODEC_ID_TTF, AV_CODEC_ID_OTF].contains(parameters.pointee.codec_id),
                      bytes > 0, bytes <= 1_024 * 1_024, bytes <= 4 * 1_024 * 1_024 - fontBytes,
                      parameters.pointee.extradata != nil else { throw Failure.unsupportedTracks }
                firstAttachment = firstAttachment ?? index
                fontBytes += bytes
                continue
            }
            guard firstAttachment == nil else { throw Failure.unsupportedTracks }
            if convertedAudioTrackIndices.contains(stream.pointee.index) {
                // These tracks have an explicit owner in the movie session;
                // an ordinary producer still rejects unsupported inventory.
                guard parameters.pointee.codec_type == AVMEDIA_TYPE_AUDIO,
                      NativeAudioRendition.supportsSourceCodec(parameters.pointee.codec_id) else { throw Failure.unsupportedTracks }
                if let pcm = NativePCMSourceFormat.format(for: parameters.pointee.codec_id), input.container != .matroska {
                    guard input.container == .avi, NativeAVICueCatalog.supportsPCMSource(pcm) else {
                        throw Failure.unsupportedTracks
                    }
                }
                convertedFound.insert(stream.pointee.index)
                continue
            }
            let codec: Codec
            switch (parameters.pointee.codec_type, parameters.pointee.codec_id) {
            case (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_H264):
                if stream.pointee.index == stagedAVCHigh10Index {
                    guard [NativeMediaInput.Container.matroska, .isoBaseMedia].contains(input.container),
                          NativeVideoRendition.isAVCHigh10(parameters.pointee),
                          NativeVideoRendition.supports(parameters.pointee) else { throw Failure.unsupportedTracks }
                }
                codec = .h264; videoCount += 1
            case (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_HEVC): codec = .hevc; videoCount += 1
            case (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_AV1):
                guard stagedAV1VideoIndex == stream.pointee.index else { throw Failure.unsupportedTracks }
                codec = .av1; videoCount += 1
            case (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_VP8):
                guard stagedVP8VideoIndex == stream.pointee.index, input.container == .matroska,
                      NativeVideoRendition.supports(parameters.pointee) else { throw Failure.unsupportedTracks }
                codec = .vp8; videoCount += 1
            case (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_VP9):
                guard stagedVP9VideoIndex == stream.pointee.index else { throw Failure.unsupportedTracks }
                codec = .vp9; videoCount += 1
            case (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_MPEG2VIDEO), (AVMEDIA_TYPE_VIDEO, AV_CODEC_ID_MPEG4):
                guard let stagedLegacyVideo, stagedLegacyVideo.index == stream.pointee.index,
                      input.container == .matroska || (input.container == .avi
                          && stagedLegacyVideo.format == .mpeg4Visual
                          && NativeLegacyVideoFormat.usesVFWClock(parameters.pointee)
                          && parameters.pointee.profile == FF_PROFILE_MPEG4_SIMPLE && parameters.pointee.video_delay == 0),
                      stagedLegacyVideo.format == NativeLegacyVideoFormat(codecID: parameters.pointee.codec_id),
                      NativeVideoRendition.supports(parameters.pointee, classicAVI: input.container == .avi) else { throw Failure.unsupportedTracks }
                codec = stagedLegacyVideo.format == .mpeg2Main ? .mpeg2 : .mpeg4Visual
                videoCount += 1
            case (AVMEDIA_TYPE_AUDIO, AV_CODEC_ID_AAC): codec = .aac
            case (AVMEDIA_TYPE_AUDIO, AV_CODEC_ID_AC3): codec = .ac3
            case (AVMEDIA_TYPE_AUDIO, AV_CODEC_ID_EAC3): codec = .eac3
            case (AVMEDIA_TYPE_SUBTITLE, AV_CODEC_ID_SUBRIP): codec = .subRip
            case (AVMEDIA_TYPE_SUBTITLE, AV_CODEC_ID_WEBVTT), (AVMEDIA_TYPE_SUBTITLE, AV_CODEC_ID_NONE):
                if let indexed = indexedMatroskaWebVTT[stream.pointee.index] {
                    let privateBytes = indexed.codecPrivate
                    // Match the file's independent EBML inventory against
                    // the demuxed track, not a filename or generic text hint.
                    guard parameters.pointee.extradata_size == Int32(privateBytes.count),
                          let extra = parameters.pointee.extradata,
                          privateBytes.elementsEqual(UnsafeBufferPointer(start: extra, count: privateBytes.count))
                    else { throw Failure.unsupportedTracks }
                } else {
                    guard parameters.pointee.codec_id == AV_CODEC_ID_WEBVTT else { throw Failure.unsupportedTracks }
                }
                codec = .webVTT
            case (AVMEDIA_TYPE_SUBTITLE, AV_CODEC_ID_ASS):
                guard input.container == .matroska else { throw Failure.unsupportedTracks }
                codec = .ass
            case (AVMEDIA_TYPE_SUBTITLE, AV_CODEC_ID_HDMV_PGS_SUBTITLE):
                guard bitmapSubtitleTracks.contains(stream.pointee.index),
                      parameters.pointee.extradata_size == 0 else { throw Failure.unsupportedTracks }
                codec = .pgs
            case (AVMEDIA_TYPE_SUBTITLE, AV_CODEC_ID_MOV_TEXT):
                guard let owner = indexedTimedTextTracks[stream.pointee.index],
                      owner.sourceTrackID == stream.pointee.id else { throw Failure.unsupportedTracks }
                codec = .tx3g
                timedTextFound.insert(stream.pointee.index)
            default: throw Failure.unsupportedTracks
            }
            let timeBase = Self.timeBase(stream.pointee.time_base)
            guard timeBase.isPositive, av_dict_count(stream.pointee.metadata) <= 128 else { throw Failure.metadataTooLarge }
            let channels = Int(parameters.pointee.ch_layout.nb_channels)
            let sampleRate = Int(parameters.pointee.sample_rate)
            let aacProfile: NativeAACAudioConfiguration.Profile
            if codec == .aac, input.container == .matroska || indexedAACProfiles[stream.pointee.index] != nil {
                let length = Int(parameters.pointee.extradata_size)
                guard (2...64).contains(length), let bytes = parameters.pointee.extradata,
                      let configuration = NativeAACAudioConfiguration(Data(bytes: bytes, count: length)),
                      let profile = configuration.profile(sampleRate: sampleRate, channels: channels) else { throw Failure.unsupportedTracks }
                let expected: Int32
                switch profile {
                case .lowComplexity: expected = FF_PROFILE_AAC_LOW
                case .highEfficiency: expected = FF_PROFILE_AAC_HE
                case .highEfficiencyV2:
                    // The coded configuration and the actual codec probe must
                    // both attest PS. The plan also checks the source headers
                    // and served initialization for the specific container.
                    guard parameters.pointee.profile == FF_PROFILE_AAC_HE_V2 else { throw Failure.unsupportedTracks }
                    expected = FF_PROFILE_AAC_HE_V2
                }
                guard parameters.pointee.profile == expected || parameters.pointee.profile == FF_PROFILE_UNKNOWN else {
                    throw Failure.unsupportedTracks
                }
                if let indexed = indexedAACProfiles[stream.pointee.index] {
                    guard indexed == profile, parameters.pointee.profile == expected else { throw Failure.unsupportedTracks }
                }
                aacProfile = profile
            } else {
                if codec == .aac, input.container == .isoBaseMedia {
                    // The legacy ISO route is still AAC-LC only unless the
                    // independent native index proved an untrimmed AAC group.
                    guard parameters.pointee.profile == FF_PROFILE_AAC_LOW,
                          parameters.pointee.extradata_size >= 2,
                          let bytes = parameters.pointee.extradata, bytes[0] >> 3 == 2 else {
                        throw Failure.unsupportedTracks
                    }
                }
                aacProfile = .lowComplexity
            }
            let isAudioDescription: Bool
            if let persistentID = indexedAudioDescriptions[stream.pointee.index] {
                guard codec.isAudio, stream.pointee.id == persistentID else { throw Failure.unsupportedTracks }
                isAudioDescription = true
            } else {
                isAudioDescription = input.container == .matroska
                    && stream.pointee.disposition & AV_DISPOSITION_VISUAL_IMPAIRED != 0
            }
            let vp8Signal = codec == .vp8 ? try NativeVideoRendition.VP8SourceSignal(parameters.pointee,
                sampleAspect: stream.pointee.sample_aspect_ratio) : nil
            let dolbyVision = codec == .hevc && input.container == .matroska ? try NativeDolbyVisionProfile8.read(from: stream) : nil
            let descriptor = Track(index: stream.pointee.index, codec: codec, timeBase: timeBase,
                language: try Self.metadata("language", stream: stream, limit: 64),
                title: try Self.metadata("title", stream: stream, limit: 512),
                isDefault: stream.pointee.disposition & AV_DISPOSITION_DEFAULT != 0,
                isForced: indexedTimedTextTracks[stream.pointee.index]?.isForced
                    ?? (stream.pointee.disposition & AV_DISPOSITION_FORCED != 0),
                channels: codec.isAudio ? channels : nil,
                sampleRate: codec.isAudio ? sampleRate : nil,
                isAudioDescription: isAudioDescription, aacProfile: aacProfile, vp8Signal: vp8Signal,
                isAccessibilityCaption: input.container == .matroska
                    && stream.pointee.disposition & AV_DISPOSITION_HEARING_IMPAIRED != 0, dolbyVision: dolbyVision)
            result.append(TrackState(descriptor: descriptor, stream: stream))
        }
        guard convertedFound == convertedAudioTrackIndices, timedTextFound == Set(indexedTimedTextTracks.keys),
              Set(result.lazy.filter { $0.descriptor.codec == .pgs }.map { $0.descriptor.index }) == bitmapSubtitleTracks,
              Set(indexedMatroskaWebVTT.keys).isSubset(of: Set(result.lazy.filter { $0.descriptor.codec == .webVTT }.map { $0.descriptor.index })),
              videoCount == 1, Set(result.map { $0.descriptor.index }).count == result.count,
              Set(indexedAudioDescriptions.keys).isSubset(of: Set(result.map { $0.descriptor.index })) else {
            throw Failure.unsupportedTracks
        }
        if let stagedAV1VideoIndex {
            guard result.contains(where: { $0.descriptor.index == stagedAV1VideoIndex && $0.descriptor.codec == .av1 }) else {
                throw Failure.unsupportedTracks
            }
        }
        if let stagedVP8VideoIndex {
            guard result.contains(where: { $0.descriptor.index == stagedVP8VideoIndex && $0.descriptor.vp8Signal != nil }) else {
                throw Failure.unsupportedTracks
            }
        }
        if let stagedVP9VideoIndex {
            guard result.contains(where: { $0.descriptor.index == stagedVP9VideoIndex && $0.descriptor.codec == .vp9 }) else {
                throw Failure.unsupportedTracks
            }
        }
        if let stagedAVCHigh10Index {
            guard result.contains(where: { $0.descriptor.index == stagedAVCHigh10Index && $0.descriptor.codec == .h264 }) else {
                throw Failure.unsupportedTracks
            }
        }
        if let stagedLegacyVideo {
            guard result.contains(where: { $0.descriptor.index == stagedLegacyVideo.index
                && $0.descriptor.codec.legacyFormat == stagedLegacyVideo.format }) else {
                throw Failure.unsupportedTracks
            }
        }
        return (result, firstAttachment ?? Int(context.pointee.nb_streams))
    }

    private func emit(_ event: Event, _ sink: (Event) throws -> Void) throws {
        try checkCancellation()
        do { try sink(event) }
        catch is EndRequested { throw EndRequested() }
        catch { if isCancelled { throw Failure.cancelled }; throw Failure.downstream }
        try checkCancellation()
    }

    private func checkCancellation() throws { if isCancelled { throw Failure.cancelled } }
    static func ticks(_ seconds: TimeInterval, base: TimeBase, exactFrame: Bool = false) throws -> Int64 {
        let value = seconds * Double(base.denominator) / Double(base.numerator)
        guard value.isFinite, value >= 0, value < Double(Int64.max) else { throw Failure.invalidSeek }
        // A time made from a whole tick can come back a hair below it (258.258 s is
        // 258257.99999999997 ms). Rounding that down seeks one key picture early.
        let nearest = value.rounded()
        if abs(value - nearest) < max(0.0001, 2 * value.ulp) { return Int64(nearest) }
        return Int64(value.rounded(exactFrame ? .toNearestOrAwayFromZero : .down))
    }
    private static func timeBase(_ value: AVRational) -> TimeBase { .init(numerator: value.num, denominator: value.den) }
    private static func metadata(_ key: String, stream: UnsafeMutablePointer<AVStream>, limit: Int) throws -> String? {
        guard let entry = av_dict_get(stream.pointee.metadata, key, nil, 0), let value = entry.pointee.value else { return nil }
        let count = strnlen(value, limit + 1)
        guard count <= limit, let text = String(bytes: UnsafeBufferPointer(start: UnsafeRawPointer(value).assumingMemoryBound(to: UInt8.self), count: count), encoding: .utf8) else {
            throw Failure.metadataTooLarge
        }
        return text.isEmpty ? nil : text
    }

    private static func packetStorage(_ packet: AVPacket) throws -> Int {
        guard packet.size >= 0, packet.size <= 16 * 1_024 * 1_024,
              packet.side_data_elems >= 0, packet.side_data_elems <= 64,
              packet.side_data_elems == 0 || packet.side_data != nil else { throw Failure.bufferLimit }
        var bytes = Int(packet.size) + 128
        if let sideData = packet.side_data {
            for index in 0..<Int(packet.side_data_elems) {
                let size = sideData[index].size
                guard size <= 1_024 * 1_024, size == 0 || sideData[index].data != nil,
                      Int(size) <= 17 * 1_024 * 1_024 - bytes else { throw Failure.bufferLimit }
                bytes += Int(size)
            }
        }
        return bytes
    }
}
