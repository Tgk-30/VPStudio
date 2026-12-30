import Foundation
import Combine
import CoreMedia
import AudioToolbox
import Libavcodec
import Libavformat
import Libavutil

/// Owns an actual seekable HLS movie, its source generations, loopback endpoint,
/// and bounded in-memory cache. Video generations remain serialized; decoded
/// audio and captions have separate foreground workers and share the source pin.
final class NativeMediaVODSession: @unchecked Sendable {
    typealias Resource = NativeMediaLoopbackResource
    typealias Producer = NativeMediaRemuxProducer
    typealias ReaderFactory = @Sendable (NativeMediaHTTPRangeReader.RepresentationPin) throws -> any NativeMediaByteReader
    typealias BitmapSubtitleWindow = NativeMatroskaCueCatalog.PGSTimeline.Window
    enum Failure: Error, Equatable { case stopped, unavailable, busy, unsupported, unsupportedVideoClock, unsupportedAudioClock, invalidGeneration, cacheLimit, videoConversionRequired }
    struct Snapshot: Sendable {
        let activeJobs: Int
        let waitingForegroundJobs: Int
        let generations: Int
        let videoEncodingAttempts: Int
        let lastGenerationUptime: TimeInterval?
        let cacheBytes: Int
        let sourceCacheBytes: Int
        let stopped: Bool
    }
    struct CachedScrubFragment: Sendable {
        let initialization: Data
        let media: Data
        let presentationShift: TimeInterval
    }

    private final class Job: @unchecked Sendable {
        let priority: NativeVideoGenerationPriority?
        private let lock = NSLock()
        private var cancelled = false
        private var reader: (any NativeMediaByteReader)?
        private var producer: Producer?
        init(priority: NativeVideoGenerationPriority?) { self.priority = priority }
        var isCancelled: Bool { lock.withLock { cancelled || priority?.wasPreempted == true } }
        func check() throws { if isCancelled { throw CancellationError() } }
        func install(reader: any NativeMediaByteReader) throws {
            let cancel = lock.withLock { self.reader = reader; return cancelled }
            if cancel { reader.cancel(); throw CancellationError() }
        }
        func install(producer: Producer) throws {
            let cancel = lock.withLock { self.producer = producer; return cancelled }
            if cancel { producer.cancel(); throw CancellationError() }
        }
        func cancel() {
            let values = lock.withLock { cancelled = true; return (reader, producer) }
            values.1?.cancel(); values.0?.cancel()
        }
        func finish() { lock.withLock { reader = nil; producer = nil } }
    }

    private struct BootstrapVideo {
        let sequence: Int
        let result: NativeVideoRendition.Result
    }

    private let factory: ReaderFactory
    private let metadataFactory: ReaderFactory?
    private let container: NativeMediaInput.Container
    private let expectedReadyRemoteLength: Int64?
    private let requiresDolbyVision: Bool
    private let requiresHDR10Plus: Bool
    private let consumesBitmapSubtitles: Bool
    private let compositesBitmapTrack: Int32?
    private let pin = NativeMediaHTTPRangeReader.RepresentationPin()
    private let maximumCacheBytes: Int
    private let lookaheadDepth: Int
    private let memoryHeadroom: @Sendable () -> Bool
    private let videoFrameBudget = NativeVideoFrameBudget()
    private let queue = DispatchQueue(label: "VPStudio.native-vod-source", qos: .userInitiated)
    private let subtitleQueue = DispatchQueue(label: "VPStudio.native-vod-captions", qos: .userInitiated)
    private let subtitleCopyQueue = DispatchQueue(label: "VPStudio.native-vod-caption-copy", qos: .utility)
    private let audioQueue = DispatchQueue(label: "VPStudio.native-vod-audio", qos: .userInitiated)
    private let lock = NSLock()
    private var jobs: [UUID: Job] = [:]
    private var waitingForegroundJobs = 0
    private var stopped = false
    private var starting = false
    private var metadataSource: NativeISOAssetSource?
    private var metadataTask: Task<NativeISOSampleCatalog, Error>?
    private var server: NativeMediaLoopbackServer?
    private var generationCount = 0
    private var videoEncodingAttempts = 0
    private var lastGenerationUptime: TimeInterval?
    /// Copied soundtracks found far behind their picture in the file, until one is missing again.
    private var farBehindAudio = Set<Int32>()
    /// Whether the film's last piece is without its only soundtrack. Nil until that was looked at.
    private var onlySoundHasEnded: Bool?
    /// The first piece known to need silence in place of that soundtrack.
    private var silenceBegins = Int.max
    private var retainedBytes = 0
    private var readyPlan: NativeMediaVODPlan?
    /// The source's frame-packed 3D layout (Matroska StereoMode), read while
    /// bootstrapping. The remuxed stream AVPlayer sees doesn't carry it.
    private var inspectedStereo: NativeStereoLayout?
    private var lookahead: NativeVideoLookahead?
    private var lookaheadStopTask: Task<Void, Never>?
    private var cache: [Resource: Data] = [:]
    private var recency: [Resource] = []
    private var authoredCaptions = NativeAuthoredCaptionCache()
    let captionUpdates = PassthroughSubject<Void, Never>()
    let subtitleCopyIdentity = UUID()
    #if DEBUG && targetEnvironment(simulator)
    private let qaCaptionResourceTrace = NativeCaptionResourceTrace(owner: .generation)
    #endif
    // Worker-confined state. Metadata is bounded separately by the input/parser.
    private var plan: NativeMediaVODPlan?

    var snapshot: Snapshot {
        lock.withLock { Snapshot(activeJobs: jobs.count + (metadataSource == nil ? 0 : 1), waitingForegroundJobs: waitingForegroundJobs, generations: generationCount, videoEncodingAttempts: videoEncodingAttempts, lastGenerationUptime: lastGenerationUptime, cacheBytes: retainedBytes,
                                sourceCacheBytes: pin.cachedByteCount, stopped: stopped) }
    }

    var transportSnapshot: NativeMediaLoopbackServer.Snapshot? { lock.withLock { server?.snapshot } }
    var authoredChapters: [NativeMediaChapter]? { lock.withLock { readyPlan?.authoredChapters } }
    var containerStereo: NativeStereoLayout? { lock.withLock { stopped ? nil : inspectedStereo } }
    var authoredSourceDuration: TimeInterval? { lock.withLock { stopped ? nil : readyPlan?.boundaries.last } }
    var localAudioNames: [NativeMediaVODPlan.LocalAudioName] {
        lock.withLock { stopped ? [] : readyPlan?.localAudioNames ?? [] }
    }
    var audioRenditionNames: Set<String> {
        lock.withLock { stopped ? [] : readyPlan?.audioRenditionNames ?? [] }
    }
    func authoredAudio(rendition: String) -> NativeMediaVODPlan.AuthoredAudio? {
        lock.withLock { stopped ? nil : readyPlan?.audioRenditions[rendition] }
    }

    /// The stream plan, not AVFoundation's advisory selection groups, knows
    /// which renditions the loopback server actually authored.
    var authoredRenditionCounts: (audio: Int, text: Int)? {
        lock.withLock {
            guard !stopped, let plan = readyPlan else { return nil }
            let tracks = plan.manifest.tracks
            return (tracks.lazy.filter { $0.codec.isAudio }.count,
                    plan.videoConversion?.bitmap == nil ? tracks.lazy.filter { $0.codec.isTextSubtitle }.count : 0)
        }
    }

    func matchesPacketPreservingFile(duration: TimeInterval, audioCount: Int,
                                     forcedByTextID: [CMPersistentTrackID: Bool], videoCodec: Producer.Codec,
                                     hdr: NativeMediaHLSVideoDescription.HEVCSignal?,
                                     chapters: NativeLoadedSubtitleComposition.Chapters) -> Bool {
        lock.withLock {
            guard let plan = readyPlan, case .iso(let index) = plan.catalog,
                  plan.videoConversion == nil, !plan.allowsVideoConversion, plan.audioConversions.isEmpty,
                  chapters.matches(trackIDs: Set(index.chapterTracks.values), markers: plan.authoredChapters),
                  let end = plan.boundaries.last, abs(end - duration) <= index.precision,
                  let video = plan.manifest.tracks.first(where: { $0.codec.isVideo }), video.codec == videoCodec else { return false }
            if videoCodec == .hevc {
                guard let initialization = plan.initializations[video.index],
                      let description = try? NativeMediaHLSVideoDescription(initialization: initialization),
                      description.videoRange == hdr?.videoRange,
                      description.codec.hasPrefix("hvc1.1.") && description.bitDepth == 8
                        || description.codec.hasPrefix("hvc1.2.") && description.bitDepth == 10 else { return false }
                if let hdr {
                    guard let source = index.tracks[video.index]?.formats.first?.description,
                          NativeMediaHLSVideoDescription.HEVCSignal(format: source) == hdr,
                          (try? NativeMediaHLSVideoDescription.hevcSignal(in: initialization)) == hdr
                    else { return false }
                }
            }
            let tracks = plan.manifest.tracks
            let subtitles = tracks.filter { $0.codec.isSubtitle }
            return tracks.count == 1 + audioCount + forcedByTextID.count
                && tracks.filter { $0.codec.isVideo }.count == 1
                && tracks.filter { $0.codec.isAudio }.count == audioCount
                && subtitles.count == forcedByTextID.count
                && index.timedText.count == forcedByTextID.count
                && subtitles.allSatisfy { track in
                    guard track.codec == .tx3g, let text = index.timedText[track.index] else { return false }
                    return forcedByTextID[text.sourceTrackID] == text.isForced && text.isForced == track.isForced
                }
        }
    }

    @concurrent
    func loadedSubtitleEndpoint(sources: [NativeLoadedSubtitleHLS.Source], requiredID: Int?,
                                sourceTime: TimeInterval, indexedTiming: NativeIndexedSubtitleTiming? = nil) async throws
        -> (URL, NativeMediaLoopbackServer, [NativeLoadedSubtitleHLS.Choice]) {
        guard let plan = lock.withLock({ stopped ? nil : readyPlan }) else { throw Failure.unavailable }
        let rendition = try NativeLoadedSubtitleHLS(plan: plan, sources: sources, requiredID: requiredID,
                                                   sourceTime: sourceTime, indexedTiming: indexedTiming)
        guard let sequence = try plan.startupSequences(at: sourceTime, includingLookahead: false).first
        else { throw Failure.unavailable }
        let resources = rendition.forcedResources(sequence: sequence)
        let startup: [Resource: Data]
        if resources.isEmpty && indexedTiming == nil { startup = [:] }
        else {
            // Qualify the exact startup neighborhood before handing AVKit a
            // replacement item. Only indexed text is borrowed from the source.
            startup = try await perform(on: subtitleQueue) { job in
                try self.withReader(job) { reader in
                    let interval = try plan.interval(sequence: sequence)
                    var windows: [Int32: NativeSubtitleInterval] = [:]
                    var result: [Resource: Data] = [:]
                    if let indexedTiming {
                        let current = Resource.subtitle(track: indexedTiming.track, sequence: sequence)
                        result[current] = try rendition.indexedResponse(current, plan: plan, from: reader)
                    }
                    for resource in resources {
                        try job.check()
                        guard let track = rendition.forcedTrack(for: resource) else { throw Failure.unavailable }
                        if windows[track] == nil {
                            windows[track] = try plan.subtitleInterval(track: track, interval: interval, from: reader)
                        }
                        guard let response = try rendition.response(resource, forced: windows[track]) else { throw Failure.unavailable }
                        result[resource] = response
                    }
                    return result
                }
            }
        }
        let endpoint = try NativeMediaLoopbackServer { [weak self] resource in
            guard let self, self.lock.withLock({ !self.stopped }) else { throw Failure.stopped }
            if let data = startup[resource] { return data }
            if rendition.usesIndexedTiming(resource) {
                // Do not retain adjusted WebVTT in the shared window cache.
                return try await self.perform(on: self.subtitleQueue) { job in
                    try self.withReader(job) { reader in
                        try rendition.indexedResponse(resource, plan: plan, from: reader)
                    }
                }
            }
            if case .subtitle(_, let sequence) = resource, let track = rendition.forcedTrack(for: resource) {
                return try await self.perform(on: self.subtitleQueue) { job in
                    let interval = try plan.interval(sequence: sequence)
                    let forced = try self.withReader(job) { reader in
                        try plan.subtitleInterval(track: track, interval: interval, from: reader)
                    }
                    guard let data = try rendition.response(resource, forced: forced) else { throw Failure.unavailable }
                    return data
                }
            }
            if let data = try rendition.response(resource) { return data }
            return try await self.resource(resource)
        }
        do {
            let url = try await endpoint.start()
            try Task.checkCancellation()
            guard lock.withLock({ !stopped }) else { throw Failure.stopped }
            return (url, endpoint, rendition.choices)
        } catch {
            endpoint.stop()
            throw error
        }
    }

    struct CaptionWindow: Sendable, Equatable {
        let track: Int32
        let sequence: Int
    }

    func authoredCaptionTrack(names: [String], language: String?) -> Int32? {
        lock.withLock {
            guard !stopped, names.count <= 9, names.allSatisfy({ $0.utf8.count <= 1_024 }) else { return nil }
            return readyPlan?.subtitleTrackIndex(names: names, language: language)
        }
    }

    var subtitleRenditionNames: Set<String> {
        lock.withLock {
            guard !stopped, let readyPlan else { return [] }
            return Set(readyPlan.subtitleRenditions.keys)
        }
    }

    var bitmapSubtitleTracks: [Producer.Track] {
        lock.withLock { stopped ? [] : readyPlan?.bitmapSubtitleTracks ?? [] }
    }

    var compositedBitmapTrack: Int32? {
        lock.withLock { stopped || readyPlan?.videoConversion?.bitmap == nil ? nil : compositesBitmapTrack }
    }

    func canCreateBitmapVideoRendition(track: Int32) -> Bool {
        lock.withLock {
            !stopped && readyPlan?.supportsBitmapVideoRendition == true
                && readyPlan?.bitmapSubtitleTracks.contains(where: { $0.index == track }) == true
        }
    }

    func makeBitmapVideoRendition(track: Int32) throws -> NativeMediaVODSession {
        guard canCreateBitmapVideoRendition(track: track) else { throw Failure.unsupported }
        // The local factory closes over the original representation pin;
        // reopening only the same path would admit a replaced download.
        return try .init(maximumCacheBytes: maximumCacheBytes, maximumVideoLookahead: lookaheadDepth,
            memoryHeadroom: memoryHeadroom, consumesBitmapSubtitles: true, compositesBitmapTrack: track,
            readerFactory: factory)
    }

    func bitmapSubtitleWindow(track: Int32, at sourceTime: TimeInterval) -> BitmapSubtitleWindow? {
        lock.withLock { stopped ? nil : readyPlan?.bitmapWindow(track: track, at: sourceTime) }
    }

    func loadBitmapSubtitle(_ window: BitmapSubtitleWindow) async throws -> NativePGSDisplaySet? {
        guard let timeline = lock.withLock({ stopped ? nil : readyPlan?.bitmapTimeline }) else { throw Failure.unavailable }
        return try await perform(on: subtitleQueue) { job in
            try self.withReader(job) { reader in
                guard let local = reader as? NativeMediaFileReader else { throw Failure.unsupported }
                let result = try timeline.decode(window, from: local)
                try job.check()
                return result
            }
        }
    }

    func authoredCaption(named rendition: String) -> NativeMediaVODPlan.AuthoredCaption? {
        lock.withLock {
            guard !stopped, rendition.utf8.count <= 1_024 else { return nil }
            return readyPlan?.subtitleRenditions[rendition]
        }
    }

    func canCopyEmbeddedText(track: Int32) -> Bool {
        lock.withLock { embeddedTextCopyCatalog(track: track) != nil }
    }

    private func embeddedTextCopyCatalog(track: Int32) -> NativeMatroskaCueCatalog? {
        guard !stopped, let plan = readyPlan, case .matroska(let catalog) = plan.catalog,
              plan.manifest.tracks.contains(where: { $0.index == track && ($0.codec == .subRip || $0.codec == .webVTT) }) else { return nil }
        return catalog
    }

    func prepareEmbeddedTextCopy(track: Int32) async throws -> SubtitleCueTimeline {
        guard let catalog = lock.withLock({ embeddedTextCopyCatalog(track: track) }) else { throw Failure.unsupported }
        return try await perform(on: subtitleCopyQueue) { job in
            try self.withReader(job, factory: self.metadataFactory) { reader in
                try catalog.textCopy(trackIndex: track, from: reader, checkCancellation: job.check)
            }
        }
    }

    func captionPresentation(track: Int32, at sourceTime: TimeInterval) -> NativeAuthoredCaptionCache.Presentation? {
        lock.withLock {
            guard !stopped else { return nil }
            return authoredCaptions.presentation(track: track, at: sourceTime)
        }
    }

    func captionWindow(track: Int32, at sourceTime: TimeInterval) -> CaptionWindow? {
        lock.withLock {
            guard !stopped, let readyPlan,
                  let sequence = NativeMediaVODPlan.captionSequence(at: sourceTime, boundaries: readyPlan.boundaries) else { return nil }
            return CaptionWindow(track: track, sequence: sequence)
        }
    }

    func scrubPreviewBucket(at sourceTime: TimeInterval) -> TimeInterval? {
        lock.withLock {
            guard !stopped, let readyPlan, let end = readyPlan.boundaries.last,
                  sourceTime.isFinite, sourceTime >= 0 else { return nil }
            let time = min(sourceTime, end.nextDown)
            guard let sequence = NativeMediaVODPlan.captionSequence(at: time, boundaries: readyPlan.boundaries),
                  let interval = try? readyPlan.interval(sequence: sequence) else { return nil }
            return PlayerSeekPreviewPolicy.fragmentBucket(for: time, in: interval)
        }
    }

    /// A read-only peek: a preview must not open a reader, fill a missing
    /// segment, bump playback's LRU, or change the scheduled rendition.
    func cachedScrubFragment(at sourceTime: TimeInterval) -> CachedScrubFragment? {
        lock.withLock {
            guard !stopped, let readyPlan, readyPlan.supportsBufferedScrubPreview,
                  let sequence = NativeMediaVODPlan.captionSequence(at: sourceTime, boundaries: readyPlan.boundaries),
                  let video = readyPlan.manifest.tracks.first(where: { $0.index == readyPlan.videoIndex }),
                  let initialization = readyPlan.deliveryInitialization(track: video.index),
                  let media = cache[.segment(track: video.index, sequence: sequence)],
                  initialization.count + media.count <= 6 * 1_024 * 1_024 else { return nil }
            let shift = Double(readyPlan.manifest.trackOffsets[video.index] ?? 0)
                * Double(video.timeBase.numerator) / Double(video.timeBase.denominator)
            return CachedScrubFragment(initialization: initialization, media: media, presentationShift: shift)
        }
    }

    func forcedCaptionTrack(forLoadedLanguage language: String) -> Int32? {
        lock.withLock {
            guard !stopped, let readyPlan else { return nil }
            return try? readyPlan.forcedTrack(forLoadedLanguage: language)
        }
    }

    func hasCaptionWindow(_ window: CaptionWindow) -> Bool {
        lock.withLock { !stopped && authoredCaptions.contains(track: window.track, sequence: window.sequence) }
    }

    func loadCaptionWindow(_ window: CaptionWindow) async throws -> Bool {
        if hasCaptionWindow(window) { return true }
        guard let plan = lock.withLock({ readyPlan }) else { throw Failure.unavailable }
        // The HTTP response may still be cached after its parsed cue window is
        // evicted. Demand the authored window itself, never an A/V segment.
        return try await perform(on: subtitleQueue) { job in
            if !self.hasCaptionWindow(window) {
                _ = try self.subtitle(track: window.track, sequence: window.sequence, plan: plan, job: job)
            }
            return self.hasCaptionWindow(window)
        }
    }

    /// Off only where a test needs the conversion path itself.
    private let copiesOpenGOPs: Bool

    init(maximumCacheBytes: Int = 64 * 1_024 * 1_024, container: NativeMediaInput.Container = .matroska,
         maximumVideoLookahead: Int = 2, memoryHeadroom: @escaping @Sendable () -> Bool = { NativeVideoLookaheadPolicy.hasMemoryHeadroom() },
         requiresDolbyVision: Bool = false, requiresHDR10Plus: Bool = false, expectedReadyRemoteLength: Int64? = nil,
         consumesBitmapSubtitles: Bool = false, compositesBitmapTrack: Int32? = nil, copiesOpenGOPs: Bool = true,
         metadataReaderFactory: ReaderFactory? = nil,
         readerFactory: @escaping ReaderFactory) throws {
        guard maximumCacheBytes > 0, maximumCacheBytes <= 64 * 1_024 * 1_024 else { throw Failure.cacheLimit }
        guard !requiresHDR10Plus || (container == .matroska && !requiresDolbyVision && compositesBitmapTrack == nil)
        else { throw Failure.unsupported }
        if let compositesBitmapTrack {
            guard container == .matroska, consumesBitmapSubtitles, !requiresDolbyVision,
                  (0..<32).contains(compositesBitmapTrack) else { throw Failure.unsupported }
        }
        self.maximumCacheBytes = maximumCacheBytes; factory = readerFactory
        self.copiesOpenGOPs = copiesOpenGOPs
        lookaheadDepth = NativeVideoLookaheadPolicy.depth(cacheBytes: maximumCacheBytes, requested: maximumVideoLookahead)
        self.memoryHeadroom = memoryHeadroom
        self.container = container; metadataFactory = metadataReaderFactory
        self.requiresDolbyVision = requiresDolbyVision
        self.requiresHDR10Plus = requiresHDR10Plus
        self.consumesBitmapSubtitles = consumesBitmapSubtitles
        self.compositesBitmapTrack = compositesBitmapTrack
        self.expectedReadyRemoteLength = expectedReadyRemoteLength
    }

    convenience init(stream: StreamInfo, consumesBitmapSubtitles: Bool = false, compositesBitmapTrack: Int32? = nil,
                     localRepresentationPin: NativeMediaFileReader.RepresentationPin? = nil, copiesOpenGOPs: Bool = true,
                     expectedDebridFileLength: Int64? = nil) throws {
        guard stream.sourceInput == nil else { throw Failure.unsupported }
        let suffix = (stream.fileName as NSString).pathExtension.lowercased()
        let container: NativeMediaInput.Container = AVIContainerName.matches(extension: suffix) ? .avi
            : ["mp4", "m4v", "mov"].contains(suffix) ? .isoBaseMedia : .matroska
        let requiresDolbyVision = container == .matroska && stream.hdr == .dolbyVision
        let requiresHDR10Plus = container == .matroska && stream.hdr == .hdr10Plus
        if compositesBitmapTrack != nil {
            guard stream.streamURL.isFileURL, stream.hdr == .sdr,
                  SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue) == .mono
            else { throw Failure.unsupported }
        }
        if stream.streamURL.isFileURL {
            let pin = stream.savedResumeRepresentation ?? localRepresentationPin ?? NativeMediaFileReader.RepresentationPin()
            try self.init(container: container, requiresDolbyVision: requiresDolbyVision,
                          requiresHDR10Plus: requiresHDR10Plus,
                          consumesBitmapSubtitles: consumesBitmapSubtitles, compositesBitmapTrack: compositesBitmapTrack,
                          copiesOpenGOPs: copiesOpenGOPs) { _ in
                try NativeMediaFileReader(url: stream.streamURL, representationPin: pin)
            }
        } else {
            try self.init(container: container, requiresDolbyVision: requiresDolbyVision,
                          requiresHDR10Plus: requiresHDR10Plus,
                          expectedReadyRemoteLength: Self.readyNativeRangeLength(stream) ?? Self.readyProgressiveRangeLength(stream)
                              ?? stream.issuedDebridFileLength ?? expectedDebridFileLength,
                          copiesOpenGOPs: copiesOpenGOPs,
                          metadataReaderFactory: { pin in try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 32 * 1_024, representationPin: pin) }) {
                pin in try NativeMediaHTTPRangeReader(stream: stream, initialReadAheadBytes: 32 * 1_024, representationPin: pin)
            }
        }
    }

    /// A candidate, not a promise: inspect every actual track and the authored
    /// seek/caption index before exposing an endpoint. Extensionless CDNs use
    /// the release filename. Probe audio rather than treating its metadata label
    /// as the actual codec. Basic HDR retains actual coded colour; dynamic HDR
    /// and spatial paths still require their own metadata/rendering support.
    static func canAttempt(_ stream: StreamInfo) -> Bool {
        guard stream.sourceInput == nil else { return false }
        let suffix = (stream.fileName as NSString).pathExtension.lowercased()
        if AVIContainerName.matches(extension: suffix) {
            return stream.hdr == .sdr && PlayerStreamURLPolicy.isLaunchable(stream)
                && (stream.codec == .xvid || isUntaggedManagedAVI(stream) || readyUntaggedAVILength(stream) != nil)
        }
        if ["mp4", "m4v", "mov"].contains(suffix) {
            // Do not probe/bridge ordinary progressive playback up front.
            // A release tag only nominates a candidate; the index, decoder
            // and rendered sample description must independently agree.
            return stream.hdr == .sdr && [.h264, .unknown].contains(stream.codec)
                && NativeISOHigh10ReleaseHint.matches(fileName: stream.fileName)
                && PlayerStreamURLPolicy.isLaunchable(stream)
        }
        return ["mkv", "webm"].contains(suffix)
            && ([.h264, .h265, .av1, .vp9, .unknown].contains(stream.codec)
                || (suffix == "mkv" && stream.codec == .xvid && stream.hdr == .sdr))
            && ([.sdr, .hdr10, .hlg].contains(stream.hdr)
                || (suffix == "mkv" && [.dolbyVision, .hdr10Plus].contains(stream.hdr) && [.h265, .unknown].contains(stream.codec)))
            && PlayerStreamURLPolicy.isLaunchable(stream)
    }

    static func readyUntaggedAVILength(_ stream: StreamInfo) -> Int64? {
        guard !stream.streamURL.isFileURL, stream.codec == .unknown, stream.hdr == .sdr,
              AVIContainerName.matches(fileName: stream.fileName) else { return nil }
        if let length = stream.issuedDebridFileLength { return length }
        return stream.permitsUntaggedReadyAVIInspection ? issuedReadyRangeLength(stream) : nil
    }

    /// Ready YAWF file capabilities already point at the media endpoint.
    /// The first real range read can establish representation and length;
    /// a disposable redirect/format probe adds no evidence for this case.
    static func readyNativeRangeLength(_ stream: StreamInfo) -> Int64? {
        if let length = readyUntaggedAVILength(stream), !stream.issuedDebridFileRequiresURLResolution {
            return length
        }
        guard canAttempt(stream) else { return nil }
        return issuedReadyRangeLength(stream)
    }

    static func readyProgressiveRangeLength(_ stream: StreamInfo) -> Int64? {
        guard canAttemptProgressivePacketCopy(stream) else { return nil }
        return issuedReadyRangeLength(stream)
    }

    private static func issuedReadyRangeLength(_ stream: StreamInfo) -> Int64? {
        guard !stream.streamURL.isFileURL, let length = stream.issuedReadyFileLength,
              let context = stream.recoveryContext, context.effectiveResolutionAuthority == .yawfStream,
              context.reuseExistingTransferOnly == true, context.resolvedFileName == stream.fileName,
              context.resolvedFileSizeBytes == length else { return nil }
        return length
    }

    /// Downloads deliberately do not persist a codec guess. Their existing
    /// local-copy authority is enough to check a bounded AVI index, not to
    /// assume that arbitrary AVI URLs have the same playable profile.
    static func isUntaggedManagedAVI(_ stream: StreamInfo) -> Bool {
        stream.codec == .unknown && stream.hdr == .sdr && stream.localCheckpointFingerprint != nil
            && AVIContainerName.matches(fileName: stream.fileName)
            && AVIContainerName.matches(extension: stream.streamURL.pathExtension)
    }

    static func verifiesManagedAVIIndex(_ stream: StreamInfo,
                                        representationPin: NativeMediaFileReader.RepresentationPin) async -> Bool {
        guard isUntaggedManagedAVI(stream), !Task.isCancelled else { return false }
        let worker = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                let reader = try NativeMediaFileReader(url: stream.streamURL, representationPin: representationPin)
                _ = try NativeAVICueCatalog.read(from: reader) { try Task.checkCancellation() }
                try Task.checkCancellation()
                return true
            } catch {
                return false
            }
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Progressive timed text can disappear from AVKit after a cold seek.
    /// Consider packet-preserving delivery only; the catalog must prove the
    /// complete inventory before we replace the progressive item.
    static func canAttemptProgressiveCaptionResume(_ stream: StreamInfo, sourceTime: TimeInterval) -> Bool {
        sourceTime.isFinite && sourceTime >= 15 && canAttemptProgressivePacketCopy(stream)
    }

    static func canAttemptRemoteProgressiveCaptions(_ stream: StreamInfo) -> Bool {
        // Some direct TorBox links have only one connection slot. Reopening
        // one while AVPlayer owns it can stall the original picture.
        !stream.streamURL.isFileURL && !TorBoxPlaybackPolicy.canBypassNetworkPreflight(stream)
            && canAttemptProgressivePacketCopy(stream)
    }

    private static func canAttemptProgressivePacketCopy(_ stream: StreamInfo) -> Bool {
        ["mp4", "m4v", "mov"].contains((stream.fileName as NSString).pathExtension.lowercased())
            && [.h264, .h265, .unknown].contains(stream.codec)
            && (stream.hdr == .sdr || (stream.codec != .h264 && [.hdr10, .hlg].contains(stream.hdr)))
            && SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue) == .mono
            && PlayerStreamURLPolicy.isLaunchable(stream)
    }

    /// Download records do not know their codec. Validate actual probed video;
    /// do not mistake their default SDR label for evidence about HDR fidelity.
    static func supportsSDRVideo(codec: AVCodecID, transfer: AVColorTransferCharacteristic, hasHDRMetadata: Bool) -> Bool {
        [AV_CODEC_ID_H264, AV_CODEC_ID_HEVC].contains(codec)
            && transfer != AVCOL_TRC_SMPTE2084 && transfer != AVCOL_TRC_ARIB_STD_B67 && !hasHDRMetadata
    }

    static func supportsNativeVideo(_ parameters: AVCodecParameters, hasHDRMetadata: Bool, hasUnsupportedHDR: Bool) -> Bool {
        guard !hasUnsupportedHDR else { return false }
        if parameters.codec_id == AV_CODEC_ID_H264 {
            if parameters.profile & 0xff == FF_PROFILE_H264_HIGH_10 || parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue {
                return !hasHDRMetadata && NativeVideoRendition.supports(parameters)
            }
            guard [AV_PIX_FMT_YUV420P.rawValue, AV_PIX_FMT_YUVJ420P.rawValue, AV_PIX_FMT_NONE.rawValue]
                .contains(parameters.format) else { return false }
        }
        if NativeLegacyVideoFormat(codecID: parameters.codec_id) != nil || parameters.codec_id == AV_CODEC_ID_VP8 {
            return !hasHDRMetadata && NativeVideoRendition.supports(parameters)
        }
        if parameters.codec_id == AV_CODEC_ID_AV1 || parameters.codec_id == AV_CODEC_ID_VP9 {
            guard !hasHDRMetadata || [AVCOL_TRC_SMPTE2084, AVCOL_TRC_ARIB_STD_B67].contains(parameters.color_trc) else { return false }
            return NativeVideoRendition.supports(parameters)
        }
        if parameters.color_trc == AVCOL_TRC_SMPTE2084 || parameters.color_trc == AVCOL_TRC_ARIB_STD_B67 {
            return parameters.codec_id == AV_CODEC_ID_HEVC && parameters.profile == FF_PROFILE_HEVC_MAIN_10
                && parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue
                && parameters.color_primaries == AVCOL_PRI_BT2020 && parameters.color_space == AVCOL_SPC_BT2020_NCL
        }
        // Wide-gamut bytes without an authored transfer cannot be labelled SDR
        // merely because no static metadata was repeated (HLG needs none).
        if parameters.color_trc == AVCOL_TRC_UNSPECIFIED,
           parameters.color_primaries == AVCOL_PRI_BT2020 || parameters.color_space == AVCOL_SPC_BT2020_NCL {
            return false
        }
        return supportsSDRVideo(codec: parameters.codec_id, transfer: parameters.color_trc, hasHDRMetadata: hasHDRMetadata)
    }

    deinit { stop() }

    /// The returned URL is an owner-issued capability, never a reason to relax
    /// the application's policy for arbitrary supplied loopback stream URLs.
    func start(preparingSourceTime: TimeInterval? = nil, requiresProgressiveCaptionInventory: Bool = false,
               verifiesAuthoredCaptionsAtStartup: Bool = false, requiresPacketPreservation: Bool = false,
               episodeStart: PlayerAuthoredEpisodeStart? = nil) async throws -> URL {
        if requiresPacketPreservation, container != .isoBaseMedia { throw Failure.unsupported }
        try lock.withLock {
            guard !stopped else { throw Failure.stopped }
            guard !starting, readyPlan == nil else { throw Failure.busy }
            starting = true
        }
        defer { lock.withLock { starting = false } }
        return try await withTaskCancellationHandler {
            let iso = container == .isoBaseMedia
                ? try await prepareISOCatalog(requiresProgressiveCaptionTrack: requiresProgressiveCaptionInventory) : nil
            if requiresProgressiveCaptionInventory {
                guard let iso, Self.hasProgressiveCaptionInventory(iso) else { throw Failure.unsupported }
            }
            try await perform { job in
                guard self.plan == nil else { throw Failure.unavailable }
                var (candidate, bootstrapVideo) = try self.bootstrap(job, isoCatalog: iso,
                                                                  requiresPacketPreservation: requiresPacketPreservation || requiresProgressiveCaptionInventory,
                                                                  preparingSourceTime: preparingSourceTime ?? 0)
                if requiresProgressiveCaptionInventory {
                    try Self.verifyProgressiveCaptionMedia(candidate)
                }
                func verifyStartup(_ plan: NativeMediaVODPlan, at sourceTime: TimeInterval) throws {
                    for (ordinal, sequence) in try plan.startupSequences(at: sourceTime,
                        includingLookahead: plan.videoConversion == nil).enumerated() {
                        let interval = try plan.interval(sequence: sequence)
                        if requiresProgressiveCaptionInventory || verifiesAuthoredCaptionsAtStartup {
                            // Check the actual authored text at the checkpoint.
                            // Do not pre-cache it here: later served requests
                            // also publish cues for the windowed caption layer.
                            try self.withReader(job) { reader in
                                for track in plan.manifest.tracks where track.codec == .tx3g {
                                    let captions = try plan.subtitleInterval(track: track.index, interval: interval, from: reader)
                                    _ = try NativeSubtitleWebVTT.data(cues: captions.cues,
                                        intervalStartMilliseconds: captions.startMilliseconds,
                                        intervalEndMilliseconds: captions.endMilliseconds)
                                }
                            }
                        }
                        let group = try self.generatePiece(sequence: sequence, interval: interval, plan: plan, job: job,
                                                      requiredAudio: plan.defaultAudioTracks,
                                                      includingConvertedAudio: ordinal == 0,
                                                      bootstrapVideo: sequence == bootstrapVideo?.sequence ? bootstrapVideo?.result : nil)
                        if sequence == bootstrapVideo?.sequence { bootstrapVideo = nil }
                        try self.retain(group)
                    }
                }
                let authoredStart = episodeStart?.position(chapters: candidate.authoredChapters.map(\.playerChapter),
                                                            duration: candidate.boundaries.last ?? 0)
                if let preparingSourceTime = authoredStart ?? preparingSourceTime
                    ?? (bootstrapVideo == nil && !verifiesAuthoredCaptionsAtStartup ? nil : 0) {
                    do { try verifyStartup(candidate, at: preparingSourceTime) }
                    catch Failure.videoConversionRequired {
                        guard !requiresProgressiveCaptionInventory, !requiresPacketPreservation else { throw Failure.videoConversionRequired }
                        try job.check()
                        // No endpoint has escaped. Do not mix private remuxed
                        // startup bytes with a newly encoded sample entry.
                        self.lock.withLock {
                            self.cache.removeAll(); self.recency.removeAll(); self.retainedBytes = 0
                        }
                        (candidate, bootstrapVideo) = try self.bootstrap(job, convertingVideo: true, isoCatalog: iso,
                                                                       preparingSourceTime: preparingSourceTime)
                        try verifyStartup(candidate, at: preparingSourceTime)
                    }
                    try candidate.preferStartup(at: preparingSourceTime)
                    PlaybackTrace.emit("native remux startup segments verified sourceTime=\(preparingSourceTime)")
                }
                self.plan = candidate
                try self.lock.withLock {
                    guard !self.stopped else { throw Failure.stopped }
                    self.readyPlan = candidate
                    self.lookahead = self.makeLookahead(plan: candidate)
                }
            }
            let server = try NativeMediaLoopbackServer { [weak self] resource in
                guard let self else { throw Failure.stopped }
                return try await self.resource(resource)
            }
            let accepted = lock.withLock {
                guard !stopped, self.server == nil else { return false }
                self.server = server; return true
            }
            guard accepted else { server.stop(); throw Failure.stopped }
            return try await server.start()
        } onCancel: { self.stop() }
    }

    static func hasProgressiveCaptionInventory(_ catalog: NativeISOSampleCatalog) -> Bool {
        var videoCount = 0, textCount = 0
        for track in catalog.tracks {
            guard track.formats.count == 1, let format = track.formats.first else { return false }
            switch (format.mediaType, format.mediaSubtype) {
            case (kCMMediaType_Video, 0x61766331): videoCount += 1 // avc1
            case (kCMMediaType_Video, kCMVideoCodecType_HEVC):
                guard track.canPreserveFlatHEVC,
                      NativeMediaHLSVideoDescription.HEVCSignal(format: format.description) != nil else { return false }
                videoCount += 1
            case (kCMMediaType_Audio, kAudioFormatMPEG4AAC), (kCMMediaType_Audio, kAudioFormatMPEG4AAC_HE),
                 (kCMMediaType_Audio, kAudioFormatMPEG4AAC_HE_V2): break
            case (kCMMediaType_Audio, kAudioFormatAC3), (kCMMediaType_Audio, kAudioFormatEnhancedAC3):
                guard NativeISODolbyConfiguration(track: track) != nil else { return false }
            case (kCMMediaType_Text, kCMTextFormatType_3GText),
                 (kCMMediaType_Subtitle, kCMTextFormatType_3GText): textCount += 1
            default: return false
            }
        }
        // A silent movie still needs its authored caption clock. Any audio
        // that is present must pass the same inventory and packet checks.
        return videoCount == 1 && textCount > 0
    }

    private static func verifyProgressiveCaptionMedia(_ plan: NativeMediaVODPlan) throws {
        guard case .iso(let source) = plan.catalog, plan.videoConversion == nil,
              !plan.allowsVideoConversion, plan.audioConversions.isEmpty,
              let video = plan.manifest.tracks.first(where: { $0.codec.isVideo }) else { throw Failure.unsupported }
        for track in plan.manifest.tracks where track.codec == .ac3 || track.codec == .eac3 {
            guard let original = source.tracks[track.index],
                  let configuration = NativeISODolbyConfiguration(track: original),
                  let encoded = plan.initializations[track.index],
                  try configuration.matches(initialization: encoded, track: track) else { throw Failure.unsupported }
        }
        guard video.codec != .h264 else { return }
        guard video.codec == .hevc, let track = source.tracks[video.index], track.canPreserveFlatHEVC,
              let format = track.formats.first,
              let signal = NativeMediaHLSVideoDescription.HEVCSignal(format: format.description),
              let encoded = plan.initializations[video.index],
              try NativeMediaHLSVideoDescription.hevcSignal(in: encoded) == signal,
              try NativeMediaHLSVideoDescription(initialization: encoded).videoRange == signal.videoRange
        else { throw Failure.unsupported }
    }

    /// Revoke first, then callers await shutdown before opening another source.
    /// Task.cancel alone does not wake synchronous AVIO/range-body waits.
    func stop() {
        let values = lock.withLock {
            stopped = true
            readyPlan = nil
            authoredCaptions.removeAll()
            if lookaheadStopTask == nil, let lookahead {
                lookaheadStopTask = Task { await lookahead.shutdown() }
            }
            let values = (server, Array(jobs.values), metadataSource, metadataTask); server = nil
            return values
        }
        values.0?.stop(); values.1.forEach { $0.cancel() }; values.2?.cancel(); values.3?.cancel()
    }

    func shutdown() async {
        stop()
        await lock.withLock { lookaheadStopTask }?.value
        let preparation = lock.withLock { metadataTask }
        _ = await preparation?.result
        await withCheckedContinuation { continuation in
            queue.async {
                self.plan = nil
                self.subtitleQueue.async {
                    self.audioQueue.async {
                        self.lock.withLock {
                            self.cache.removeAll(); self.recency.removeAll(); self.readyPlan = nil; self.lookahead = nil; self.retainedBytes = 0
                        }
                        self.pin.removeCachedBytes()
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func prepareISOCatalog(requiresProgressiveCaptionTrack: Bool) async throws -> NativeISOSampleCatalog {
        try Task.checkCancellation()
        let source = try NativeISOAssetSource(reader: (metadataFactory ?? factory)(pin),
                                              expectedSourceLength: expectedReadyRemoteLength)
        let task = Task { try await source.readCatalog(requiresProgressiveCaptionTrack: requiresProgressiveCaptionTrack) }
        let accepted = lock.withLock {
            guard !stopped, metadataSource == nil else { return false }
            metadataSource = source; metadataTask = task
            return true
        }
        guard accepted else {
            source.cancel(); task.cancel(); _ = await task.result
            throw Failure.stopped
        }
        defer {
            lock.withLock { if metadataSource === source { metadataSource = nil; metadataTask = nil } }
        }
        return try await task.value
    }

    func resource(_ resource: Resource) async throws -> Data {
        #if DEBUG && targetEnvironment(simulator)
        let requestedAt = ProcessInfo.processInfo.systemUptime
        #else
        let requestedAt: TimeInterval = 0
        #endif
        traceDemand(resource, event: "requested", since: requestedAt)
        try Task.checkCancellation()
        if case .segment(let track, let sequence) = resource,
           let scheduler = lock.withLock({ readyPlan?.videoIndex == track ? lookahead : nil }) {
            let bytes = try await scheduler.resource(sequence: sequence)
            traceDemand(resource, event: "video.ready", since: requestedAt)
            return bytes
        }
        if let bytes = try readyResponse(resource) {
            try Task.checkCancellation()
            traceDemand(resource, event: "ready", since: requestedAt)
            return bytes
        }
        if case .segment(let track, let sequence) = resource,
           let plan = lock.withLock({ readyPlan }), let configuration = plan.audioConversions[track] {
            return try await perform(on: audioQueue) { job in
                try self.audioSegment(configuration: configuration, sequence: sequence, plan: plan, job: job)
            }
        }
        if case .subtitle(let track, let sequence) = resource, let plan = lock.withLock({ readyPlan }) {
            return try await perform(on: subtitleQueue) { job in
                if let bytes = self.cached(resource) { return bytes }
                return try self.subtitle(track: track, sequence: sequence, plan: plan, job: job)
            }
        }
        return try await perform { job in
            self.traceDemand(resource, event: "source.begin", since: requestedAt)
            defer { self.traceDemand(resource, event: "source.end", since: requestedAt) }
            guard let plan = self.plan else { throw Failure.unavailable }
            if let data = plan.playlists[resource] { return data }
            if case .initialization(let track) = resource {
                guard let data = plan.deliveryInitialization(track: track) else { throw NativeMediaVODPlan.Failure.resourceUnavailable }
                return data
            }
            if let data = self.cached(resource) { return data }
            switch resource {
            case .segment(let track, let sequence):
                guard plan.manifest.tracks.contains(where: { $0.index == track && !$0.codec.isSubtitle }) else { throw NativeMediaVODPlan.Failure.resourceUnavailable }
                // A direct caller can arrive before startup has published its
                // plan. Do not lose its exact track when that plan becomes ready.
                if let configuration = plan.audioConversions[track] {
                    return try self.audioSegment(configuration: configuration, sequence: sequence, plan: plan, job: job)
                }
                let interval = try plan.interval(sequence: sequence)
                // Audio preroll must not encode an unrequested picture range.
                // Keep packet-copy groups and private startup verification intact.
                let includesVideo = track == plan.videoIndex || plan.videoConversion == nil
                let group = try self.generatePiece(sequence: sequence, interval: interval, plan: plan, job: job,
                                                   requiredAudio: [track], includingVideo: includesVideo)
                guard let bytes = group[resource] else { throw Failure.unavailable }
                try self.retain(group)
                return bytes
            case .subtitle(let track, let sequence):
                return try self.subtitle(track: track, sequence: sequence, plan: plan, job: job)
            default: throw NativeMediaVODPlan.Failure.resourceUnavailable
            }
        }
    }

    private func traceDemand(_ resource: Resource, event: String, since requestedAt: TimeInterval) {
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.isEnabled,
           ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_RESOURCE_TRACE"] == "1" {
            PlaybackTrace.emit("native resource event=\(event) resource=\(resource.path) elapsed=\(ProcessInfo.processInfo.systemUptime - requestedAt)")
        }
        #endif
    }

    private func subtitle(track: Int32, sequence: Int, plan: NativeMediaVODPlan, job: Job) throws -> Data {
        guard let descriptor = plan.manifest.tracks.first(where: { $0.index == track && $0.codec.isTextSubtitle }) else {
            throw NativeMediaVODPlan.Failure.resourceUnavailable
        }
        let interval = try plan.interval(sequence: sequence)
        let captions = try withReader(job) { reader in
            return try plan.subtitleInterval(track: track, interval: interval, from: reader)
        }
        let data = try NativeSubtitleWebVTT.data(cues: captions.cues, intervalStartMilliseconds: captions.startMilliseconds,
                                               intervalEndMilliseconds: captions.endMilliseconds)
        let entry = NativeAuthoredCaptionCache.Entry(webVTT: data, track: track, sequence: sequence,
            sourceInterval: interval, clockOffset: captions.clockOffsetSeconds, preservesStyling: plan.preservesCaptionStyling(for: descriptor))
        try retain([.subtitle(track: track, sequence: sequence): data])
        let changed = lock.withLock {
            guard !stopped, readyPlan != nil, let entry else { return false }
            return authoredCaptions.retain(entry)
        }
        if changed { captionUpdates.send() }
        #if DEBUG && targetEnvironment(simulator)
        qaCaptionResourceTrace.record(.subtitle(track: track, sequence: sequence), phase: .generated, bytes: data)
        #endif
        return data
    }

    private func makeLookahead(plan: NativeMediaVODPlan) -> NativeVideoLookahead? {
        guard plan.videoConversion != nil, lookaheadDepth > 0 else { return nil }
        return NativeVideoLookahead(videoTrack: plan.videoIndex, sequenceCount: plan.boundaries.count - 1, depth: lookaheadDepth,
            cached: { [weak self] sequence in self?.cached(.segment(track: plan.videoIndex, sequence: sequence)) },
            mayPrefetch: { [memoryHeadroom] sequence in
                memoryHeadroom() && ((try? plan.interval(sequence: sequence)).map {
                    NativeVideoLookaheadPolicy.permitsInterval(seconds: $0.upperBound - $0.lowerBound)
                } ?? false)
            },
            generate: { [weak self] sequence, priority in
                guard let self else { throw Failure.stopped }
                return try await self.perform(priority: priority) { job in
                    try self.generate(sequence: sequence, interval: plan.interval(sequence: sequence), plan: plan, job: job,
                                      requiredAudio: [])
                }
            },
            publish: { [weak self] group in
                guard let self else { throw Failure.stopped }
                try self.retain(group)
            },
            isTransient: { error in
                (error as? Failure) == .busy || (error as? NativeVideoRendition.Failure) == .cancelled
            })
    }

    private func perform<T: Sendable>(on worker: DispatchQueue? = nil, priority: NativeVideoGenerationPriority? = nil,
                                      _ operation: @escaping @Sendable (Job) throws -> T) async throws -> T {
        let id = UUID(), job = Job(priority: priority)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if priority?.isSpeculative != true {
                let preempted = lock.withLock {
                    jobs.values.filter { item in
                        guard let token = item.priority else { return false }
                        return token.preempt() || token.wasPreempted
                    }
                }
                preempted.forEach { $0.cancel() }
                // Captions are foreground too. Cancelled source work may still
                // own the last slot until its synchronous reader has drained.
                try await waitForPreemptedCapacity()
            }
            return try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if stopped { lock.unlock(); continuation.resume(throwing: Failure.stopped); return }
                if jobs.count >= 4 { lock.unlock(); continuation.resume(throwing: Failure.busy); return }
                if priority?.isSpeculative == true,
                   jobs.values.contains(where: { $0.priority?.isSpeculative != true }) {
                    _ = priority?.preempt()
                    lock.unlock(); continuation.resume(throwing: Failure.busy); return
                }
                jobs[id] = job
                (worker ?? queue).async {
                    let result: Result<T, any Error>
                    do { try job.check(); let value = try operation(job); try job.check(); result = .success(value) }
                    catch { self.traceGenerationFailure(error); result = .failure(error) }
                    // Release/cancel the old IO owner before resuming its client
                    // or starting the next queued generation.
                    job.finish()
                    _ = self.lock.withLock { self.jobs.removeValue(forKey: id) }
                    continuation.resume(with: result)
                }
                lock.unlock()
            }
        } onCancel: { job.cancel() }
    }

    private func waitForPreemptedCapacity() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        var registered = false
        defer { if registered { lock.withLock { waitingForegroundJobs -= 1 } } }
        while true {
            try Task.checkCancellation()
            let waiting = try lock.withLock {
                guard !stopped else { throw Failure.stopped }
                return jobs.count >= 4 && jobs.values.contains { $0.priority?.wasPreempted == true }
            }
            guard waiting else { return }
            if !registered { lock.withLock { waitingForegroundJobs += 1 }; registered = true }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.busy }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func withReader<T>(_ job: Job, factory readerFactory: ReaderFactory? = nil,
                               _ operation: (any NativeMediaByteReader) throws -> T) throws -> T {
        try job.check()
        let reader = try (readerFactory ?? factory)(pin)
        defer { reader.cancel() }
        try (reader as? NativeMediaHTTPRangeReader)?.setRequestPriorityProvider { [priority = job.priority] in
            priority?.isSpeculative == true ? .lookahead : .demand
        }
        try job.install(reader: reader)
        return try operation(reader)
    }

    private func traceGenerationFailure(_ error: any Error) {
        #if DEBUG && targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_GENERATION_PROFILE"] == "1" else { return }
        let category: String
        switch error {
        case is CancellationError: category = "cancelled"
        case let value as Failure: category = "session.\(value)"
        case let value as NativeMediaVODPlan.Failure: category = "plan.\(value)"
        case let value as NativeVideoRendition.Failure: category = "video.\(value)"
        case let value as NativeFragmentMuxer.Failure: category = "muxer.\(value)"
        default: category = "unclassified"
        }
        PlaybackTrace.emit("QA native generation ended with category=\(category)")
        #endif
    }

    private func checkReadyRemoteLength(_ reader: any NativeMediaByteReader) throws {
        if let expectedReadyRemoteLength, try reader.size() != expectedReadyRemoteLength {
            throw NativeStreamDeliveryIssue.fileChanged
        }
    }

    private func bootstrap(_ job: Job, convertingVideo: Bool = false, isoCatalog: NativeISOSampleCatalog? = nil,
                           requiresPacketPreservation: Bool = false,
                           preparingSourceTime: TimeInterval = 0) throws -> (plan: NativeMediaVODPlan, video: BootstrapVideo?) {
        let avi: NativeAVICueCatalog?
        if container == .avi {
            guard !requiresPacketPreservation else { throw Failure.unsupported }
            // The RIFF walker reads many adjacent 4- and 8-byte fields.
            // Use bounded pages for those reads, then give the demuxer its
            // own adaptive cursor. Both readers share the same entity pin.
            avi = try withReader(job, factory: metadataFactory) { reader in
                // Compare the pinned Content-Range total before indexing or
                // opening a muxer. The catalog reuses this same representation.
                try checkReadyRemoteLength(reader)
                return try NativeAVICueCatalog.read(from: reader, checkCancellation: job.check)
            }
        } else {
            avi = nil
        }
        // Small EBML header reads otherwise become separate HTTP trips through
        // the adaptive demux cursor. Group nearby reads in the metadata reader;
        // both readers still use the session's same representation pin.
        let prefetchedMatroska: NativeMatroskaCueCatalog?
        if container == .matroska, let metadataFactory {
            prefetchedMatroska = try withReader(job, factory: metadataFactory) { reader in
                try checkReadyRemoteLength(reader)
                return try NativeMatroskaCueCatalog.read(from: reader)
            }
        } else {
            prefetchedMatroska = nil
        }
        return try withReader(job) { reader in
            // Local media still shares its original single bootstrap cursor.
            let matroska = try prefetchedMatroska
                ?? (container == .matroska
                    ? NativeMatroskaCueCatalog.read(from: reader, allowsIndexedPGS: consumesBitmapSubtitles) : nil)
            let bitmapIndices = Set(matroska?.tracks.enumerated().compactMap { index, track in
                track.isPGS ? Int32(index) : nil
            } ?? [])
            let bitmapTimeline: NativeMatroskaCueCatalog.PGSTimeline?
            if bitmapIndices.isEmpty {
                bitmapTimeline = nil
            } else {
                // Never make an unreadable caption stream look like a
                // successful video-only preparation.
                guard consumesBitmapSubtitles, let matroska, let local = reader as? NativeMediaFileReader
                else { throw Failure.unsupported }
                bitmapTimeline = try matroska.verifiedPGSTimeline(from: local, checkCancellation: job.check)
            }
            let bitmap: NativeBitmapVideoCompositor.Source?
            if let track = self.compositesBitmapTrack {
                guard let bitmapTimeline, let matroska, bitmapIndices.contains(track) else { throw Failure.unsupported }
                bitmap = .init(timeline: bitmapTimeline, trackNumber: matroska.tracks[Int(track)].number)
            } else { bitmap = nil }
            let input = try NativeMediaInput.openingVOD(reader: reader, container: container, matroska: matroska)
            let iso = try isoCatalog.map { catalog in
                try input.withContext { context in
                    try NativeISOPlaybackIndex(catalog: catalog, streams: (0..<Int(context.pointee.nb_streams)).map {
                        let stream = context.pointee.streams[$0]!
                        return .init(index: stream.pointee.index, persistentID: stream.pointee.id)
                    })
                }
            }
            guard let chapterDuration = iso?.duration ?? matroska.map({
                $0.durationTicks * Double($0.timestampScaleNanoseconds) / 1_000_000_000
            }) ?? avi?.duration else { throw Failure.unsupported }
            let authoredChapters = try input.authoredChapters(duration: chapterDuration)
            var convertedIndices = Set<Int32>(), allowsVideoConversion = false
            var supportsBitmapVideoRendition = false
            var mustPreserveHDR10Plus = requiresHDR10Plus
            var stagedAV1VideoIndex: Int32?
            var stagedVP8VideoIndex: Int32?
            var stagedVP9VideoIndex: Int32?
            var stagedAVCHigh10Index: Int32?
            var stagedLegacyVideo: Producer.StagedLegacyVideo?
            let frameDuration = try input.withContext { context -> Double in
                let coverArt = try Producer.coverArtIndices(in: context) { matroska?.tracks.count }
                let videos = (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                    .filter { $0.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_VIDEO && !coverArt.contains($0.pointee.index) }
                guard videos.count == 1 else { throw Failure.unsupported }
                let video = videos[0], parameters = video.pointee.codecpar!.pointee
                let stereo = NativeEngineVideoFormat.stereo(video)
                lock.withLock { inspectedStereo = stereo }
                if let avi {
                    guard Int(context.pointee.nb_streams) == avi.tracks.count,
                          video.pointee.index == avi.videoIndex, context.pointee.nb_chapters == 0 else { throw Failure.unsupported }
                    for (index, track) in avi.tracks.enumerated() {
                        guard let actual = context.pointee.streams[index]?.pointee,
                              actual.index == Int32(index), try track.matches(actual) else { throw Failure.unsupported }
                        switch track.format {
                        case .pcm, .mp3: convertedIndices.insert(actual.index)
                        case .video: break
                        }
                    }
                }
                func hasMetadata(_ types: [AVPacketSideDataType]) -> Bool {
                    types.contains { type in
                        if av_stream_get_side_data(video, type, nil) != nil { return true }
                        guard parameters.nb_coded_side_data > 0, parameters.nb_coded_side_data <= 64,
                              let values = parameters.coded_side_data else { return false }
                        return (0..<Int(parameters.nb_coded_side_data)).contains { values[$0].type == type }
                    }
                }
                let hdrMetadata = hasMetadata([AV_PKT_DATA_MASTERING_DISPLAY_METADATA, AV_PKT_DATA_CONTENT_LIGHT_LEVEL])
                let hasDolbyVision = hasMetadata([AV_PKT_DATA_DOVI_CONF])
                let dolbyVision = container == .matroska && hasDolbyVision ? try NativeDolbyVisionProfile8.read(from: video) : nil
                guard !requiresDolbyVision || dolbyVision != nil else { throw Failure.unsupported }
                if dolbyVision != nil, hasMetadata([AV_PKT_DATA_STEREO3D, AV_PKT_DATA_SPHERICAL]) {
                    throw Failure.unsupported
                }
                mustPreserveHDR10Plus = mustPreserveHDR10Plus || hasMetadata([AV_PKT_DATA_DYNAMIC_HDR10_PLUS])
                let unsupportedHDR = (hasDolbyVision && dolbyVision == nil)
                    || (mustPreserveHDR10Plus && (container != .matroska || hasDolbyVision || !NativeHDR10PlusHEVC.supports(parameters)))
                let supported = avi != nil
                    ? !hdrMetadata && !unsupportedHDR && NativeVideoRendition.supports(parameters, classicAVI: true)
                    : Self.supportsNativeVideo(parameters, hasHDRMetadata: hdrMetadata, hasUnsupportedHDR: unsupportedHDR)
                guard supported else { throw Failure.unsupported }
                supportsBitmapVideoRendition = bitmapTimeline != nil && !requiresPacketPreservation
                    && !hdrMetadata && !unsupportedHDR && !mustPreserveHDR10Plus && dolbyVision == nil
                    && !hasMetadata([AV_PKT_DATA_STEREO3D, AV_PKT_DATA_SPHERICAL, AV_PKT_DATA_DISPLAYMATRIX, AV_PKT_DATA_A53_CC])
                    && NativeBitmapVideoCompositor.supports(parameters, aspect: video.pointee.sample_aspect_ratio)
                if bitmap != nil {
                    guard supportsBitmapVideoRendition else { throw Failure.unsupported }
                } else {
                    allowsVideoConversion = !requiresPacketPreservation && !unsupportedHDR && !mustPreserveHDR10Plus && dolbyVision == nil
                        && NativeVideoRendition.supports(parameters, classicAVI: avi != nil)
                }
                if parameters.codec_id == AV_CODEC_ID_AV1 { stagedAV1VideoIndex = video.pointee.index }
                if parameters.codec_id == AV_CODEC_ID_VP8 {
                    let index = Int(video.pointee.index)
                    guard let matroska, matroska.tracks.indices.contains(index), matroska.tracks[index].type == 1,
                          matroska.tracks[index].codecID == "V_VP8", matroska.tracks[index].codecPrivate.isEmpty
                    else { throw Failure.unsupported }
                    stagedVP8VideoIndex = video.pointee.index
                }
                if parameters.codec_id == AV_CODEC_ID_VP9 { stagedVP9VideoIndex = video.pointee.index }
                if NativeVideoRendition.isAVCHigh10(parameters) {
                    let index = Int(video.pointee.index)
                    guard allowsVideoConversion else { throw Failure.unsupported }
                    if let matroska {
                        guard matroska.tracks.indices.contains(index), matroska.tracks[index].type == 1,
                              matroska.tracks[index].codecID == "V_MPEG4/ISO/AVC" else { throw Failure.unsupported }
                        _ = try NativeAVCHigh10Configuration(matroska.tracks[index].codecPrivate)
                    } else {
                        guard let formats = iso?.tracks[video.pointee.index]?.formats, formats.count == 1,
                              let authored = formats[0].avcHigh10Configuration,
                              Int(parameters.extradata_size) == authored.bytes.count,
                              let bytes = parameters.extradata,
                              Data(bytes: bytes, count: authored.bytes.count) == authored.bytes
                        else { throw Failure.unsupported }
                    }
                    stagedAVCHigh10Index = video.pointee.index
                }
                if let legacy = NativeLegacyVideoFormat(codecID: parameters.codec_id) {
                    let index = Int(video.pointee.index)
                    if avi == nil {
                        guard let matroska, matroska.tracks.indices.contains(index),
                              legacy.canStageMatroska(matroska.tracks[index], probed: parameters)
                        else { throw Failure.unsupported }
                    }
                    stagedLegacyVideo = (index: video.pointee.index, format: legacy)
                }
                for index in 0..<Int(context.pointee.nb_streams) {
                    if avi != nil { break } // The RIFF track types and clocks were checked above.
                    guard let stream = context.pointee.streams[index], let parameters = stream.pointee.codecpar else { throw Failure.unsupported }
                    if parameters.pointee.codec_type == AVMEDIA_TYPE_AUDIO,
                       NativeAudioRendition.supportsSourceCodec(parameters.pointee.codec_id) {
                        if let pcm = NativePCMSourceFormat.format(for: parameters.pointee.codec_id) {
                            guard let matroska, index < matroska.tracks.count else { throw Failure.unsupported }
                            try NativePCMSourceFormat.validateMatroska(matroska.tracks[index], kind: pcm.kind,
                                sampleRate: parameters.pointee.sample_rate,
                                channels: Int(parameters.pointee.ch_layout.nb_channels),
                                frameBytes: try pcm.frameBytes(for: parameters.pointee))
                        }
                        if parameters.pointee.codec_id == AV_CODEC_ID_VORBIS {
                            guard let matroska, index < matroska.tracks.count else { throw Failure.unsupported }
                            let coded = matroska.tracks[index]
                            guard coded.type == 2, coded.codecID == "A_VORBIS",
                                  parameters.pointee.extradata_size > 0, parameters.pointee.extradata_size <= 4 * 1_024 * 1_024,
                                  let bytes = parameters.pointee.extradata,
                                  coded.codecPrivate == Data(bytes: bytes, count: Int(parameters.pointee.extradata_size)) else { throw Failure.unsupported }
                            try NativeVorbisPacketClock.validateMatroska(coded.codecPrivate, sampleRate: parameters.pointee.sample_rate,
                                channels: parameters.pointee.ch_layout.nb_channels, delayNanoseconds: coded.codecDelayNanoseconds,
                                prerollNanoseconds: coded.seekPreRollNanoseconds, authoredChannels: coded.audioChannels)
                        }
                        if parameters.pointee.codec_id == AV_CODEC_ID_OPUS {
                            guard let matroska, index < matroska.tracks.count else { throw Failure.unsupported }
                            let coded = matroska.tracks[index]
                            guard coded.type == 2, coded.codecID == "A_OPUS" else { throw Failure.unsupported }
                            try NativeOpusConfiguration(coded.codecPrivate).validateMatroska(delayNanoseconds: coded.codecDelayNanoseconds,
                                prerollNanoseconds: coded.seekPreRollNanoseconds, channels: coded.audioChannels)
                        }
                        if parameters.pointee.codec_id == AV_CODEC_ID_ALAC {
                            guard let matroska, index < matroska.tracks.count,
                                  Int(parameters.pointee.extradata_size) == NativeALACConfiguration.demuxCookieLength,
                                  let bytes = parameters.pointee.extradata else { throw Failure.unsupported }
                            let coded = matroska.tracks[index]
                            let header = try NativeALACConfiguration(coded.codecPrivate)
                            guard header.matchesDemuxCookie(Data(bytes: bytes, count: Int(parameters.pointee.extradata_size))) else {
                                throw Failure.unsupported
                            }
                            try header.validateMatroska(coded,
                                sampleRate: parameters.pointee.sample_rate, channels: parameters.pointee.ch_layout.nb_channels)
                        }
                        if let mpeg = NativeMPEGAudioSourceFormat(codec: parameters.pointee.codec_id) {
                            guard let matroska, index < matroska.tracks.count else { throw Failure.unsupported }
                            let delay = try mpeg.validateMatroska(matroska.tracks[index],
                                sampleRate: parameters.pointee.sample_rate, channels: parameters.pointee.ch_layout.nb_channels)
                            guard delay == parameters.pointee.initial_padding else { throw Failure.unsupported }
                        }
                        convertedIndices.insert(stream.pointee.index)
                    }
                }
                let rate = videos[0].pointee.avg_frame_rate
                guard rate.num > 0, rate.den > 0 else { throw Failure.unsupportedVideoClock }
                let duration = Double(rate.den) / Double(rate.num)
                return duration
            }
            // Both packet-copy and conversion use this source clock. Reject an
            // impossible resume before generating segments or exposing an endpoint.
            let sourceDuration = matroska.map { $0.durationTicks * (Double($0.timestampScaleNanoseconds) / 1_000_000_000) }
                ?? iso?.duration ?? avi?.duration
            if let sourceDuration {
                try PlayerSourcePositionMismatch.validate(preparingSourceTime, duration: sourceDuration)
            }
            let producer = try Producer(input: input, convertedAudioTrackIndices: convertedIndices,
                indexedTimedTextTracks: iso?.timedText ?? [:], indexedAudioDescriptions: iso?.describedAudioTracks ?? [:],
                indexedChapterTracks: iso?.chapterTracks ?? [:],
                indexedAACProfiles: iso?.untrimmedAAC.mapValues(\.profile) ?? [:],
                matroskaTimedTrackCount: matroska?.tracks.count,
                matroskaCueCatalog: matroska,
                requiresHDR10Plus: mustPreserveHDR10Plus,
                bitmapSubtitleTracks: bitmapIndices,
                stagedAV1VideoIndex: stagedAV1VideoIndex,
                stagedVP8VideoIndex: stagedVP8VideoIndex,
                stagedVP9VideoIndex: stagedVP9VideoIndex, stagedAVCHigh10Index: stagedAVCHigh10Index,
                stagedLegacyVideo: stagedLegacyVideo)
            try job.install(producer: producer)
            var manifest: Producer.Manifest?, initializations: [Int32: Data] = [:]
            try producer.runWhile { event in
                switch event {
                case .manifest(let value): manifest = value
                case .initialization(let value): initializations[value.trackIndex] = value.bytes
                // Packet-derived Dolby headers arrive at the first fragment.
                // Earlier media stays private to this bounded bootstrap worker.
                case .fragment, .subtitle: break
                case .completed: throw Failure.invalidGeneration
                }
                return initializations.count != manifest?.tracks.filter { !$0.codec.isSubtitle && $0.codec != .vp8 }.count
            }
            guard let manifest else { throw Failure.invalidGeneration }
            let keepsHDR10Plus = manifest.tracks.contains(where: \.hasHDR10Plus)
            if keepsHDR10Plus {
                allowsVideoConversion = false
                supportsBitmapVideoRendition = false
            }
            var conversions: [Int32: NativeAudioRendition.Configuration] = [:]
            var tracks = manifest.tracks, offsets = manifest.trackOffsets, starts = manifest.trackDecodeStarts
            for index in convertedIndices.sorted() {
                let audio = try self.withReader(job) { audioReader in
                    try NativeAudioRendition.produce(input: NativeMediaInput(reader: audioReader, container: container), trackIndex: index,
                        interval: 0..<min(2, manifest.sourceDuration ?? 2), fragmentIndex: 1,
                        timestampShiftMicroseconds: manifest.timestampShiftMicroseconds, isCancelled: { job.isCancelled })
                }
                let value = audio.configuration
                conversions[index] = value; initializations[index] = audio.initialization
                tracks.append(Producer.Track(index: index, codec: .aac, timeBase: .init(numerator: 1, denominator: value.sampleRate),
                    language: value.language, title: value.title, isDefault: value.disposition & AV_DISPOSITION_DEFAULT != 0,
                    isForced: value.disposition & AV_DISPOSITION_FORCED != 0, channels: Int(value.channels),
                    sampleRate: Int(value.sampleRate), isAudioDescription: value.disposition & AV_DISPOSITION_VISUAL_IMPAIRED != 0))
                offsets[index] = audio.fragment.timing.decodeTime - audio.firstEncodedSourceSample
                starts[index] = audio.firstEncodedSourceSample
            }
            var videoConversion: NativeMediaVODPlan.VideoConversion?
            var bootstrapVideo: BootstrapVideo?
            if bitmap != nil || convertingVideo || stagedAV1VideoIndex != nil || stagedVP8VideoIndex != nil || stagedVP9VideoIndex != nil
                || stagedAVCHigh10Index != nil || stagedLegacyVideo != nil {
                guard !keepsHDR10Plus, bitmap != nil || allowsVideoConversion,
                      let sourceTrack = tracks.first(where: { [.hevc, .av1, .vp8, .vp9].contains($0.codec)
                          || $0.index == stagedAVCHigh10Index || $0.codec.legacyFormat != nil
                          || bitmap != nil && $0.codec == .h264 }) else { throw Failure.unsupported }
                let sourceInitialization = initializations[sourceTrack.index] ?? Data()
                guard !sourceInitialization.isEmpty || sourceTrack.vp8Signal != nil else { throw Failure.unsupported }
                let boundaries: [Double]
                if let iso {
                    _ = try iso.maximumFrameRate(track: sourceTrack.index)
                    boundaries = try iso.videoBoundaries(track: sourceTrack.index)
                } else if let catalog = matroska {
                    guard NativeMediaVODPlan.verifiedMaximumFrameRate(defaultDurationNanoseconds:
                        catalog.tracks[Int(sourceTrack.index)].defaultDurationNanoseconds, frameDuration: frameDuration) != nil else { throw Failure.unsupported }
                    let scale = Double(catalog.timestampScaleNanoseconds) / 1_000_000_000
                    let number = catalog.tracks[Int(sourceTrack.index)].number
                    boundaries = catalog.cues.filter { $0.trackNumber == number }.map { Double($0.start) * scale }
                        + [catalog.durationTicks * scale]
                } else if let avi { boundaries = avi.boundaries }
                else { throw Failure.unsupported }
                guard boundaries.count >= 2, boundaries.count <= 20_001, boundaries.first == 0,
                      boundaries.allSatisfy({ $0.isFinite && $0 >= 0 }),
                      zip(boundaries, boundaries.dropFirst()).allSatisfy({ $0 < $1 }),
                      preparingSourceTime.isFinite, preparingSourceTime >= 0,
                      preparingSourceTime <= boundaries.last! else { throw Failure.invalidGeneration }
                let sequence = min(boundaries.count - 2, boundaries.lastIndex(where: { $0 <= preparingSourceTime }) ?? 0)
                let interval = boundaries[sequence]..<boundaries[sequence + 1]
                let readAheadBytes = avi?.intervalReadAheadBytes(sequence: sequence)
                    ?? iso.map { NativeMediaVODPlan.isoReadAheadBytes($0, interval: interval) }
                    ?? 1_024 * 1_024
                let converted = try self.withReader(job) { videoReader in
                    self.lock.withLock { self.videoEncodingAttempts += 1 }
                    return try NativeVideoRendition.produce(input: NativeMediaInput.openingVOD(reader: videoReader,
                        container: container, matroska: matroska), trackIndex: sourceTrack.index,
                        interval: interval, fragmentIndex: Int32(sequence + 1), timestampShiftMicroseconds: manifest.timestampShiftMicroseconds,
                        timeline: iso?.videoTimeline(track: sourceTrack.index, interval: interval)
                            ?? avi?.videoTimeline(interval: interval), sequentialReadAheadBytes: readAheadBytes,
                        rawPictureBudget: self.videoFrameBudget, bitmapSource: bitmap,
                        isCancelled: { job.isCancelled })
                }
                videoConversion = .init(configuration: converted.configuration, sourceTrack: sourceTrack,
                                        sourceInitialization: sourceInitialization, bitmap: bitmap)
                bootstrapVideo = BootstrapVideo(sequence: sequence, result: converted)
                tracks = tracks.map { $0.index == sourceTrack.index
                    ? Producer.Track(index: $0.index, codec: converted.configuration.codec, timeBase: .init(numerator: 1, denominator: 90_000),
                        language: $0.language, title: $0.title, isDefault: $0.isDefault, isForced: $0.isForced) : $0 }
                starts[sourceTrack.index] = 0
                offsets[sourceTrack.index] = Int64((Double(manifest.timestampShiftMicroseconds) * 90_000 / 1_000_000).rounded(.up))
                initializations[sourceTrack.index] = converted.initialization
            }
            let complete = Producer.Manifest(sessionID: manifest.sessionID, tracks: tracks.sorted { $0.index < $1.index },
                sourceDuration: manifest.sourceDuration, requestedSourceTime: manifest.requestedSourceTime,
                decodeAnchorSourceTime: manifest.decodeAnchorSourceTime, timestampShiftMicroseconds: manifest.timestampShiftMicroseconds,
                trackOffsets: offsets, trackDecodeStarts: starts)
            if let iso {
                guard conversions.isEmpty else { throw Failure.unsupportedAudioClock }
                return (try NativeMediaVODPlan(iso: iso, manifest: complete, initializations: initializations,
                    frameDuration: frameDuration, videoConversion: videoConversion,
                    allowsVideoConversion: allowsVideoConversion, authoredChapters: authoredChapters), bootstrapVideo)
            }
            if let avi {
                return (try NativeMediaVODPlan(avi: avi, manifest: complete, initializations: initializations,
                    audioConversions: conversions, videoConversion: videoConversion), bootstrapVideo)
            }
            guard let matroska else { throw Failure.unsupported }
            return (try NativeMediaVODPlan(catalog: matroska, manifest: complete, initializations: initializations,
                frameDuration: frameDuration, audioConversions: conversions, videoConversion: videoConversion,
                allowsVideoConversion: allowsVideoConversion, authoredChapters: authoredChapters,
                bitmapTimeline: bitmapTimeline, supportsBitmapVideoRendition: supportsBitmapVideoRendition), bootstrapVideo)
        }
    }

    /// A piece with the sound it needs. A film's only soundtrack may end before its picture does. The playlist still
    /// names all its pieces, and without them the player stands still (F27): from its end on it gets silence. It has
    /// ended when the film's last piece has none of it. Sound that is back by then has a hole, and is refused as before.
    private func generatePiece(sequence: Int, interval: Range<TimeInterval>, plan: NativeMediaVODPlan, job: Job, requiredAudio: Set<Int32>,
                               includingVideo: Bool = true, includingConvertedAudio: Bool = false,
                               bootstrapVideo: NativeVideoRendition.Result? = nil) throws -> [Resource: Data] {
        func make(filling: Set<Int32> = []) throws -> [Resource: Data] {
            let group = try generate(sequence: sequence, interval: interval, plan: plan, job: job,
                                     requiredAudio: requiredAudio.subtracting(filling), fillingAudio: filling, includingVideo: includingVideo,
                                     includingConvertedAudio: includingConvertedAudio, bootstrapVideo: bootstrapVideo)
            guard filling.isDisjoint(with: requiredAudio) || filling.allSatisfy({ group[.segment(track: $0, sequence: sequence)] != nil })
            else { throw Failure.invalidGeneration }
            return group
        }
        guard let sound = plan.soundThatMayEnd?.index else { return try make() }
        if lock.withLock({ sequence >= silenceBegins }) { return try make(filling: [sound]) }
        do { return try make() } catch {
            // Not after a failed read or a cancelled job: those say nothing about the sound. Nor after sound that comes later
            // than this piece (`invalidTiming`): that is a hole.
            let lacksSound = (error as? Failure) == .invalidGeneration
                || (error as? Producer.Failure).map { [.downstream, .bufferLimit].contains($0) } == true
            guard requiredAudio.contains(sound), lacksSound, !job.isCancelled else { throw error }
            if lock.withLock({ onlySoundHasEnded == nil }) {
                let last = plan.boundaries.count - 2
                try retain(generate(sequence: last, interval: plan.interval(sequence: last), plan: plan, job: job, requiredAudio: [],
                                    includingVideo: plan.videoConversion == nil))
            }
            guard lock.withLock({ onlySoundHasEnded == true }) else { throw error }
            let group = try make(filling: [sound])
            lock.withLock { silenceBegins = min(silenceBegins, sequence) }
            PlaybackTrace.emit("native remux the only sound has ended: silence from sequence=\(sequence)")
            return group
        }
    }

    /// One group holds the picture and every copied soundtrack of a piece. The picture and `requiredAudio` have to
    /// be right. Another soundtrack that stops early, has a hole or starts late is left out, never delivered:
    /// the picture does not stop for a commentary nobody listens to. Asked for by itself, it is refused.
    private func generate(sequence: Int, interval: Range<TimeInterval>, plan: NativeMediaVODPlan, job: Job, requiredAudio: Set<Int32>,
                          fillingAudio: Set<Int32> = [], includingVideo: Bool = true, includingConvertedAudio: Bool = false,
                          bootstrapVideo: NativeVideoRendition.Result? = nil) throws -> [Resource: Data] {
        if bootstrapVideo != nil {
            guard includingVideo, plan.videoConversion != nil,
                  bootstrapVideo?.fragment.timing.sequenceNumber == UInt32(sequence + 1) else { throw Failure.invalidGeneration }
        }
        let optionalAudio = Set(plan.manifest.tracks.filter {
            $0.codec.isAudio && plan.audioConversions[$0.index] == nil && !requiredAudio.contains($0.index)
        }.map(\.index))
        let indexed = try Dictionary(uniqueKeysWithValues: optionalAudio.map { ($0, try plan.indexedSound(track: $0, sequence: sequence)) })
        let absentAudio = optionalAudio.filter { indexed[$0] == .some(false) && !fillingAudio.contains($0) }
        // The first piece that gets silence is searched for its sound as far as ever: it may only lie far behind its picture.
        let presentAudio = lock.withLock { optionalAudio.filter {
            indexed[$0] == .some(true) || farBehindAudio.contains($0) || fillingAudio.contains($0) && sequence < silenceBegins
        } }
        return try withReader(job) { reader in
            let input = try NativeMediaInput.openingVOD(reader: reader, container: plan.inputContainer, matroska: plan.matroskaCatalog)
            let producer = try Producer(input: input, seekingToSourceTime: interval.lowerBound,
                                        fragmentBoundaries: plan.boundaries, endingAtSourceTime: interval.upperBound,
                                        initialFragmentIndex: Int32(sequence + 1), convertedAudioTrackIndices: Set(plan.audioConversions.keys),
                                        optionalAudioTracks: optionalAudio, presentAudioTracks: presentAudio, absentAudioTracks: absentAudio,
                                        endedAudioTracks: fillingAudio,
                                        indexedTimedTextTracks: plan.indexedTimedText,
                                        indexedAudioDescriptions: plan.indexedAudioDescriptions,
                                        indexedChapterTracks: plan.indexedChapterTracks,
                                        indexedAACProfiles: plan.indexedAACProfiles,
                                        matroskaTimedTrackCount: plan.inputContainer == .matroska ? plan.manifest.tracks.count : nil,
                                        matroskaCueCatalog: plan.matroskaCatalog,
                                        requiresHDR10Plus: plan.manifest.tracks.contains(where: \.hasHDR10Plus),
                                        bitmapSubtitleTracks: Set(plan.bitmapSubtitleTracks.map(\.index)),
                                        sequentialReadAheadBytes: plan.sourceReadAheadBytes(sequence: sequence),
                                        stagedAV1VideoIndex: plan.videoConversion.flatMap { $0.sourceTrack.codec == .av1 ? $0.sourceTrack.index : nil },
                                        stagedVP8VideoIndex: plan.videoConversion.flatMap { $0.sourceTrack.codec == .vp8 ? $0.sourceTrack.index : nil },
                                        stagedVP9VideoIndex: plan.videoConversion.flatMap { $0.sourceTrack.codec == .vp9 ? $0.sourceTrack.index : nil },
                                        stagedAVCHigh10Index: plan.videoConversion.flatMap {
                                            $0.sourceTrack.codec == .h264 && $0.bitmap == nil ? $0.sourceTrack.index : nil
                                        },
                                        stagedLegacyVideo: plan.videoConversion.flatMap { conversion in
                                            conversion.sourceTrack.codec.legacyFormat.map { (conversion.sourceTrack.index, $0) }
                                        })
            try job.install(producer: producer)
            var remaining = Set(plan.manifest.tracks.filter { !$0.codec.isSubtitle && plan.audioConversions[$0.index] == nil
                && $0.index != plan.videoConversion?.sourceTrack.index }.map(\.index))
            var result: [Resource: Data] = [:], leftOut = absentAudio
            remaining.subtract(absentAudio)
            var generationValidated = false, sourceVideoValidated = plan.videoConversion == nil
            /// The soundtrack that was asked for cannot be made. What was made and checked beside it is kept.
            /// `lastGenerationUptime` stays: the player asks for refused sound again and again, and each time
            /// would put off the watch that ends a standstill.
            func keepTheRest() {
                guard !job.isCancelled, !remaining.contains(plan.videoIndex), result[.segment(track: plan.videoIndex, sequence: sequence)] != nil else { return }
                guard (try? retain(result)) != nil else { return }
                lock.withLock { generationCount += 1 }
            }
            var needsConversion = false
            do { try producer.runWhile { event in
                switch event {
                case .manifest(let value):
                    let expected = plan.manifest.tracks.filter { plan.audioConversions[$0.index] == nil }.map { track in
                        plan.videoConversion.flatMap { $0.sourceTrack.index == track.index ? $0.sourceTrack : nil } ?? track
                    }
                    guard value.tracks == expected,
                          value.timestampShiftMicroseconds == plan.manifest.timestampShiftMicroseconds,
                          abs(value.decodeAnchorSourceTime - interval.lowerBound) <= 0.001 else {
                        PlaybackTrace.emit("native remux manifest rejected sequence=\(sequence) inventoryMatches=\(value.tracks == expected) shiftMatches=\(value.timestampShiftMicroseconds == plan.manifest.timestampShiftMicroseconds) anchor=\(value.decodeAnchorSourceTime)")
                        throw Failure.invalidGeneration
                    }
                    generationValidated = true
                    // Manifest equality also checks VP8's demuxed geometry
                    // and colour; it doesn't have a private MP4 initializer.
                    if plan.videoConversion?.sourceTrack.vp8Signal != nil { sourceVideoValidated = true }
                case .initialization(let value):
                    let expected = plan.videoConversion.flatMap { $0.sourceTrack.index == value.trackIndex ? $0.sourceInitialization : nil }
                        ?? plan.initializations[value.trackIndex]
                    guard generationValidated, expected == value.bytes else {
                        PlaybackTrace.emit("native remux initialization rejected sequence=\(sequence) track=\(value.trackIndex)")
                        throw Failure.invalidGeneration
                    }
                    if value.trackIndex == plan.videoConversion?.sourceTrack.index { sourceVideoValidated = true }
                case .fragment(let value) where value.sequence == 0 && value.trackIndex != plan.videoConversion?.sourceTrack.index:
                    guard generationValidated, remaining.remove(value.trackIndex) != nil else { throw Failure.invalidGeneration }
                    do { try plan.validate(value, sequence: sequence, copiesOpenGOPs: copiesOpenGOPs) }
                    catch let error as NativeMediaVODPlan.Failure {
                        PlaybackTrace.emit("native remux fragment rejected sequence=\(sequence) track=\(value.trackIndex) reason=\(error) start=\(value.timing.decodeTime) duration=\(value.timing.duration)")
                        needsConversion = value.trackIndex == plan.videoIndex && plan.allowsVideoConversion
                            && (error == .unsupported || error == .invalidTiming)
                        if error == .invalidTiming, optionalAudio.contains(value.trackIndex) {
                            leftOut.insert(value.trackIndex)
                            return !remaining.isEmpty || !sourceVideoValidated
                        }
                        throw error
                    }
                    let available = maximumCacheBytes - result.values.reduce(0, { $0 + $1.count })
                    guard value.bytes.count <= available else { throw Failure.cacheLimit }
                    result[.segment(track: value.trackIndex, sequence: sequence)] = try plan.deliveryFragment(value, sequence: sequence, maximumBytes: available)
                default: break
                }
                return !remaining.isEmpty || !sourceVideoValidated
            } } catch {
                if needsConversion, !job.isCancelled { throw Failure.videoConversionRequired }
                keepTheRest()
                throw error
            }
            guard remaining.isSubset(of: optionalAudio), sourceVideoValidated else { keepTheRest(); throw Failure.invalidGeneration }
            leftOut.formUnion(remaining)
            lock.withLock {
                if sequence == plan.boundaries.count - 2, let sound = plan.soundThatMayEnd, fillingAudio.isEmpty {
                    onlySoundHasEnded = !producer.heardAudioTracks.contains(sound.index) && producer.silentUnit(for: sound) != nil
                }
                farBehindAudio.subtract(leftOut)
                // This piece was made before without the sound that was now asked for and found: it lies far behind
                // its picture. From here on it is waited for, so that the film is not read twice.
                if cache[.segment(track: plan.videoIndex, sequence: sequence)] != nil {
                    farBehindAudio.formUnion(requiredAudio.filter { result[.segment(track: $0, sequence: sequence)] != nil })
                }
            }
            if !leftOut.isEmpty {
                PlaybackTrace.emit("native remux sound left out sequence=\(sequence) tracks=\(leftOut.sorted())")
            }
            if includingVideo, let conversion = plan.videoConversion {
                let video: NativeVideoRendition.Result
                if let bootstrapVideo {
                    // This is the same privately encoded interval, not another
                    // movie's cache entry. Validate it against the final plan below.
                    video = bootstrapVideo
                } else {
                    video = try self.withReader(job) { videoReader in
                        self.lock.withLock { self.videoEncodingAttempts += 1 }
                        return try NativeVideoRendition.produce(input: NativeMediaInput.openingVOD(reader: videoReader,
                            container: container, matroska: plan.matroskaCatalog), trackIndex: plan.videoIndex,
                            interval: interval, fragmentIndex: Int32(sequence + 1), timestampShiftMicroseconds: plan.manifest.timestampShiftMicroseconds,
                            timeline: plan.videoTimeline(interval: interval),
                            sequentialReadAheadBytes: plan.sourceReadAheadBytes(sequence: sequence),
                            rawPictureBudget: self.videoFrameBudget, bitmapSource: conversion.bitmap,
                            isCancelled: { job.isCancelled })
                    }
                }
                guard video.configuration == conversion.configuration,
                      video.initialization == plan.initializations[plan.videoIndex] else { throw Failure.invalidGeneration }
                try plan.validate(video.fragment, sequence: sequence)
                guard video.fragment.bytes.count <= maximumCacheBytes - result.values.reduce(0, { $0 + $1.count }) else { throw Failure.cacheLimit }
                result[.segment(track: plan.videoIndex, sequence: sequence)] = video.fragment.bytes
            }
            // Only the actual startup interval is a complete private A/V
            // readiness proof. Later requests cannot be held up by decoding
            // languages the player did not request.
            if includingConvertedAudio {
                for (index, configuration) in plan.audioConversions.sorted(by: { $0.key < $1.key }) {
                    let bytes = try convertedAudio(configuration: configuration, sequence: sequence,
                                                   interval: interval, plan: plan, job: job)
                    guard bytes.count <= maximumCacheBytes - result.values.reduce(0, { $0 + $1.count }) else { throw Failure.cacheLimit }
                    result[.segment(track: index, sequence: sequence)] = bytes
                }
            }
            try job.check()
            lock.withLock {
                generationCount += 1
                // Audio alone must not extend a stalled picture's watchdog grace.
                if NativeVideoLookaheadPolicy.reportsVideoProgress(includingVideo: includingVideo,
                    speculative: job.priority?.isSpeculative == true, cancelled: job.isCancelled) {
                    lastGenerationUptime = ProcessInfo.processInfo.systemUptime
                }
            }
            PlaybackTrace.emit("native remux segment sequence=\(sequence) sourceStart=\(interval.lowerBound) sourceEnd=\(interval.upperBound) video=\(includingVideo) tracks=\(result.count) bytes=\(result.values.reduce(0, { $0 + $1.count }))")
            return result
        }
    }

    private func audioSegment(configuration: NativeAudioRendition.Configuration, sequence: Int,
                              plan: NativeMediaVODPlan, job: Job) throws -> Data {
        let resource = Resource.segment(track: configuration.index, sequence: sequence)
        if let bytes = cached(resource) { return bytes }
        let bytes = try convertedAudio(configuration: configuration, sequence: sequence,
                                       interval: plan.interval(sequence: sequence), plan: plan, job: job)
        try job.check()
        try retain([resource: bytes])
        lock.withLock { generationCount += 1 }
        return bytes
    }

    private func convertedAudio(configuration: NativeAudioRendition.Configuration, sequence: Int,
                                interval: Range<TimeInterval>, plan: NativeMediaVODPlan, job: Job) throws -> Data {
        let index = configuration.index
        let audio = try withReader(job) { reader in
            try NativeAudioRendition.produce(input: NativeMediaInput.openingVOD(reader: reader,
                container: container, matroska: plan.matroskaCatalog), trackIndex: index,
                interval: interval, fragmentIndex: Int32(sequence + 1),
                timestampShiftMicroseconds: plan.manifest.timestampShiftMicroseconds,
                anchor: configuration.clock, isCancelled: { job.isCancelled })
        }
        guard audio.configuration == configuration, audio.initialization == plan.initializations[index] else { throw Failure.invalidGeneration }
        try plan.validate(audio.fragment, sequence: sequence)
        return audio.fragment.bytes
    }

    private func cached(_ resource: Resource) -> Data? {
        lock.withLock { cachedLocked(resource) }
    }

    private func readyResponse(_ resource: Resource) throws -> Data? {
        try lock.withLock {
            guard !stopped else { throw Failure.stopped }
            // Startup may retain private preflight bytes before choosing its
            // final remux/encoded plan. Publish only after that decision.
            guard let readyPlan else { return nil }
            if let bytes = readyPlan.playlists[resource] { return bytes }
            if case .initialization(let track) = resource { return readyPlan.deliveryInitialization(track: track) }
            return cachedLocked(resource)
        }
    }

    private func cachedLocked(_ resource: Resource) -> Data? {
        guard !stopped else { return nil }
        guard let value = cache[resource] else { return nil }
        recency.removeAll { $0 == resource }; recency.append(resource)
        return value
    }

    private func retain(_ values: [Resource: Data]) throws {
        let bytes = values.values.reduce(0) { $0 + $1.count }
        guard bytes <= maximumCacheBytes else { throw Failure.cacheLimit }
        try lock.withLock {
            guard !stopped else { throw Failure.stopped }
            var total = cache.values.reduce(0) { $0 + $1.count }
            for key in values.keys { if let old = cache.removeValue(forKey: key) { total -= old.count }; recency.removeAll { $0 == key } }
            while total + bytes > maximumCacheBytes, !recency.isEmpty {
                if let removed = cache.removeValue(forKey: recency.removeFirst()) { total -= removed.count }
            }
            for (key, value) in values { cache[key] = value; recency.append(key) }
            retainedBytes = total + bytes
        }
    }
}
