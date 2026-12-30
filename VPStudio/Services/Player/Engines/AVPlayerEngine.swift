import Foundation
import AVFoundation
import CoreVideo
import QuartzCore
#if DEBUG && targetEnvironment(simulator)
import CoreImage
#endif

@MainActor
final class AVPlayerInitialMediaSelection {
    private(set) var task: Task<Void, Never>?
    private var isFinished = false

    init(load: @escaping @MainActor () async -> Void) {
        task = Task { @MainActor [weak self] in
            await load()
            guard !Task.isCancelled else { return }
            self?.isFinished = true
        }
    }

    func wait(timeout: Duration) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + max(.zero, timeout)
        do {
            while true {
                try Task.checkCancellation()
                if isFinished { return true }
                guard clock.now < deadline else { task?.cancel(); return false }
                try await Task.sleep(for: min(.milliseconds(20), clock.now.duration(to: deadline)))
            }
        } catch {
            task?.cancel()
            throw error
        }
    }
}

/// A verified delivery failure, not an inference about the media codec.
/// Carries no remote URL, header values, or provider error text.
enum NativeStreamDeliveryIssue: LocalizedError, Equatable {
    case unverifiedFile, unusableRanges, fileChanged, interrupted, linkUnavailable

    init?(_ failure: NativeMediaHTTPRangeReader.Failure) {
        switch failure {
        case .linkUnavailable: self = .linkUnavailable
        case .missingValidator: self = .unverifiedFile
        case .unsupportedRange, .invalidRange, .invalidResponse, .responseTooLarge: self = .unusableRanges
        case .changedRepresentation: self = .fileChanged
        case .gatewayUnavailable, .truncatedResponse, .timedOut, .transport: self = .interrupted
        case .invalidSource, .invalidExecutor, .concurrentAccess, .invalidSeek,
             .blockedDestination, .redirected, .cancelled: return nil
        }
    }

    static func from(_ error: Error) -> Self? {
        if let issue = error as? Self { return issue }
        if let failure = error as? NativeMediaHTTPRangeReader.Failure { return .init(failure) }
        if case let .streamDelivery(issue)? = error as? NativeMediaInput.Failure { return issue }
        if case let .input(failure)? = error as? NativeMediaRemuxProducer.Failure { return from(failure) }
        return nil
    }

    static func soleFailure(in errors: [Error]) -> Self? {
        guard errors.count == 1 else { return nil }
        return errors.first as? Self
    }

    var message: String {
        switch self {
        case .unverifiedFile: return "Couldn’t verify a stable copy at this link. Try another source."
        case .unusableRanges: return "This server didn’t send usable parts of the video. Try another source."
        case .fileChanged: return "The video changed on the server. Retry or try another source."
        case .interrupted: return "Delivery stopped before the video could start. Retry or try another source."
        case .linkUnavailable: return "This video link is no longer available. Retry or try another source."
        }
    }

    var errorDescription: String? {
        let reason: String
        switch self {
        case .unverifiedFile: reason = "The server didn’t identify a stable file for the player to stream safely."
        case .unusableRanges: reason = "The player didn’t receive the requested parts of the video in a usable form."
        case .fileChanged: reason = "The server returned a different version of the file during preparation."
        case .interrupted: reason = "The connection to the video server stopped before the video was ready."
        case .linkUnavailable: reason = "The server refused this playback link. An authorized ready copy of the same file is required."
        }
        return reason + " No playback settings were changed."
    }
}

/// Failure of the native file bridge, not a recommendation to change engines.
/// Only classify circumstances that the typed reader or planner established.
enum NativeBridgePreparationIssue: LocalizedError, Equatable {
    case unsupportedFormat, unusableIndex, unreadableContainer, unsupportedTracks, incompatibleTiming
    case busy, sourceReadFailed, unableToPrepare

    init(_ error: Error) {
        switch error {
        case NativeAVICueCatalog.Failure.invalidIndex:
            self = .unusableIndex
        case NativeMatroskaCueCatalog.Failure.malformed:
            self = .unreadableContainer
        case NativeMediaVODPlan.Failure.unsupportedCodec, NativeMediaVODPlan.Failure.unsupportedInventory,
             NativeMediaRemuxProducer.Failure.unsupportedTracks:
            self = .unsupportedTracks
        case NativeMediaVODSession.Failure.unsupportedAudioClock, NativeMediaVODSession.Failure.unsupportedVideoClock,
             NativeMediaVODPlan.Failure.unsupportedClock, NativeMediaVODPlan.Failure.invalidTiming,
             NativeMediaRemuxProducer.Failure.invalidTiming:
            self = .incompatibleTiming
        case NativeMediaVODSession.Failure.busy:
            self = .busy
        case NativeMediaRemuxProducer.Failure.input(let cause):
            self = Self(cause)
        case is NativeMediaHTTPRangeReader.Failure, is NativeMediaFileReader.Failure,
             NativeMediaInput.Failure.input, NativeMediaInput.Failure.streamDelivery,
             NativeMediaInput.Failure.cancelled, NativeMediaInput.Failure.concurrentAccess,
             NativeMediaInput.Failure.invalidExecutor, NativeMediaRemuxProducer.Failure.cancelled,
             NativeMediaVODSession.Failure.stopped, is CancellationError:
            // The input adapter collapses some refused destinations and
            // changed files into .input. Do not reopen them in another reader.
            self = .sourceReadFailed
        default:
            // A generic FFmpeg or bridge error proves neither a bad file nor
            // that another playback engine can open it.
            self = .unableToPrepare
        }
    }

    var prefersAlternateSource: Bool {
        switch self {
        case .unsupportedFormat, .unusableIndex, .unreadableContainer, .unsupportedTracks, .incompatibleTiming:
            return true
        case .busy, .sourceReadFailed, .unableToPrepare:
            return false
        }
    }

    var message: String {
        switch self {
        case .unsupportedFormat: "This format isn’t ready for Apple's player."
        case .unusableIndex: "Couldn’t read this copy’s seek index."
        case .unreadableContainer: "Couldn’t read this copy’s file structure."
        case .unsupportedTracks: "Apple's player couldn’t use this copy’s tracks."
        case .incompatibleTiming: "Couldn’t keep this copy’s playback in sync."
        case .busy: "The player is busy. Wait a moment, then retry."
        case .sourceReadFailed: "Couldn’t read this copy. Try another source."
        case .unableToPrepare: "Couldn’t get this copy ready to play."
        }
    }

    var errorDescription: String? {
        let detail: String
        switch self {
        case .unsupportedFormat: detail = "This source’s format isn’t supported by the native file bridge."
        case .unusableIndex: detail = "The file’s seek index didn’t reliably identify where to read the video."
        case .unreadableContainer: detail = "The file structure couldn’t be verified for streaming and seeking."
        case .unsupportedTracks: detail = "The player couldn’t prepare the tracks in this copy for native playback."
        case .incompatibleTiming: detail = "The player couldn’t establish the timing needed for reliable playback and seeking."
        case .busy: detail = "The preparation step didn’t have an available slot. Retry without changing players."
        case .sourceReadFailed: detail = "The video source stopped responding or could no longer be verified."
        case .unableToPrepare: detail = "Apple's player couldn’t prepare this copy. Retry or choose another ready source."
        }
        return detail + " No playback settings were changed."
    }
}

/// Evidence from AVFoundation itself, after the file or bridge was opened.
/// A timeout, black frame, malformed response or generic parse error is not
/// proof of an unsupported decoder. Never infer this from localized text.
enum NativeItemFormatIssue: LocalizedError, Equatable {
    case missingDecoder, unsupportedFormat, unrecognizedFormat

    init?(_ failure: NSError) {
        guard failure.domain == AVFoundationErrorDomain else { return nil }
        switch AVError.Code(rawValue: failure.code) {
        case .decoderNotFound: self = .missingDecoder
        case .formatUnsupported: self = .unsupportedFormat
        case .fileFormatNotRecognized: self = .unrecognizedFormat
        default: return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingDecoder: "Apple's player doesn’t have a decoder for this copy."
        case .unsupportedFormat: "Apple's player doesn’t support this copy’s format."
        case .unrecognizedFormat: "Apple's player couldn’t identify this copy’s video format."
        }
    }
}

/// Specialize recovery only when this is the one attempted route, not when
/// a desktop session tried multiple engines and has multiple failure reasons.
enum NativePlaybackStartupIssue: Equatable {
    case delivery(NativeStreamDeliveryIssue)
    case bridge(NativeBridgePreparationIssue)
    case itemFormat(NativeItemFormatIssue)
    case unsupportedRoute(PlayerPlaybackMode)

    init?(soleFailureIn errors: [Error]) {
        if let delivery = NativeStreamDeliveryIssue.soleFailure(in: errors) {
            self = .delivery(delivery)
        } else if errors.count == 1, let bridge = errors.first as? NativeBridgePreparationIssue {
            self = .bridge(bridge)
        } else if errors.count == 1, let format = errors.first as? NativeItemFormatIssue {
            self = .itemFormat(format)
        } else {
            return nil
        }
    }

    var message: String {
        switch self {
        case .delivery(let issue): issue.message
        case .bridge(let issue): issue.message
        case .itemFormat(let issue): issue.localizedDescription
        case .unsupportedRoute(let mode): "This copy can’t open in \(mode.title). Your default player hasn’t changed."
        }
    }

    var detail: String? {
        switch self {
        case .delivery(let issue): issue.errorDescription
        case .bridge(let issue): issue.errorDescription
        case .itemFormat: "Choose a different version of this video. No playback settings were changed."
        case .unsupportedRoute(let mode):
            mode == .apple
                ? "Choose another source to keep Apple Expanded View, or change the default player in Playback Settings. VPStudio Player doesn’t expand into Apple Environments."
                : "Choose another source or change the default player in Playback Settings."
        }
    }

    var prefersAlternateSource: Bool {
        switch self {
        case .bridge(let bridge): bridge.prefersAlternateSource
        case .itemFormat, .unsupportedRoute: true
        case .delivery: false
        }
    }

    var refusedRetryMode: PlayerPlaybackMode? {
        guard case .unsupportedRoute(let mode) = self else { return nil }
        return mode
    }
}

/// AVFoundation can do synchronous first-use work inside AVPlayerItem's
/// initializer. Use its nonisolated AVURLAsset/URL entry points before mounting
/// a player or touching any of the main-actor transport state.
@MainActor
enum AVPlayerItemPreparation {
    private static let primer = NativePlayerItemPrimer()

    @discardableResult
    static func warmUpForBrowsing(playbackMode: PlayerPlaybackMode) -> Task<Void, Never>? {
        guard playbackMode == .apple else { return nil }
        return beginPrimer(priority: .utility)
    }

    @discardableResult
    private static func beginPrimer(priority: TaskPriority) -> Task<Void, Never>? {
        primer.start(priority: priority) {
            // An empty composition has no URL, tracks, or playback owner.
            // It remains safe to finish after the requesting movie closes.
            _ = AVPlayerItem(asset: AVMutableComposition(),
                automaticallyLoadedAssetKeys: [AVPartialAsyncProperty<AVAsset>]())
        }
    }

    static func makeDirect(_ makeItem: @escaping @Sendable () -> AVPlayerItem) async throws -> AVPlayerItem {
        try await primer.waitUntilReady()
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return makeItem()
        }
        return try await withTaskCancellationHandler {
            let item = try await work.value
            primer.markInitialized()
            try Task.checkCancellation()
            return item
        } onCancel: { work.cancel() }
    }

    static func makeBridge(url: URL, session: NativeMediaVODSession) async throws -> NativeMediaVODPlayerItem {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            // The subclass still uses the main-actor designated initializer.
            // Share browsing work or prime without exposing a session URL.
            beginPrimer(priority: .userInitiated)
            try await primer.waitUntilReady()
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            return NativeMediaVODPlayerItem(asset: asset, session: session)
        } onCancel: { session.stop() }
    }
}

struct AVPlayerEngine: PlayerEngine {
    let kind: PlayerEngineKind = .avPlayer
    private let resolveStream: @Sendable (StreamInfo) async throws -> StreamInfo

    init(resolveStream: @escaping @Sendable (StreamInfo) async throws -> StreamInfo = PlaybackStreamURLResolver.resolve) {
        self.resolveStream = resolveStream
    }

    func canHandle(stream: StreamInfo) -> Bool {
        stream.sourceInput == nil && PlayerStreamURLPolicy.isLaunchable(stream)
    }

    @MainActor
    func prepare(stream: StreamInfo) async throws -> PreparedPlaybackSession {
        try await prepare(stream: stream, remuxMatroska: false)
    }

    @MainActor
    func prepare(stream: StreamInfo, remuxMatroska: Bool, sourceTime: TimeInterval = 0,
                 makePlayer: @MainActor (AVPlayerItem) -> AVPlayer = { AVPlayer(playerItem: $0) },
                 adaptsProgressiveCaptionResume: Bool = false,
                 consumesBitmapSubtitles: Bool = false,
                 inspectsManagedISOHigh10: Bool = false,
                 configureStreamingQuality: (@MainActor (AVPlayerItem) async -> Void)? = nil,
                 episodeStart: PlayerAuthoredEpisodeStart? = nil) async throws -> PreparedPlaybackSession {
        // Native playback may use the local file bridge without changing the
        // selected engine. The system theater uses the same prepared item.
        guard stream.sourceInput == nil, PlayerStreamURLPolicy.isLaunchable(stream) else {
            throw PlayerEngineError.redactedInvalidStreamURL(stream.streamURL)
        }
        // A verified native multiview download must retain its coded eye
        // views. Don't send it through a single-picture compatibility adapter.
        let remuxMatroska = remuxMatroska && !stream.requiresVerifiedNative3D
        let adaptsProgressiveCaptionResume = adaptsProgressiveCaptionResume && !stream.requiresVerifiedNative3D
        // Keep the finished-file byte count across validated URL resolution.
        // It is a comparison, not authority to skip redirects or host checks.
        let expectedDebridFileLength = stream.issuedDebridFileLength
        let readyDebridAVI = expectedDebridFileLength != nil && NativeMediaVODSession.readyUntaggedAVILength(stream) != nil
            ? stream : nil
        // An exact ready file can start with the native reader's
        // bounded, validator-pinned range, not a separate trial connection.
        let startsWithReadyProgressiveRange = !remuxMatroska && adaptsProgressiveCaptionResume
            && NativeMediaVODSession.canAttemptProgressiveCaptionResume(stream, sourceTime: sourceTime)
            && NativeMediaVODSession.readyProgressiveRangeLength(stream) != nil
        var stream = if startsWithReadyProgressiveRange
            || (remuxMatroska && NativeMediaVODSession.readyNativeRangeLength(stream) != nil) {
            stream
        } else {
            try await resolveStream(stream)
        }
        guard stream.sourceInput == nil, PlayerStreamURLPolicy.isLaunchable(stream) else {
            throw PlayerEngineError.redactedInvalidStreamURL(stream.streamURL)
        }

        let localHigh10Pin: NativeMediaFileReader.RepresentationPin? = if inspectsManagedISOHigh10, !remuxMatroska,
                                                                          !stream.requiresVerifiedNative3D {
            try await NativeISOManagedHigh10Probe.inspect(stream)
        } else {
            nil
        }
        let item: AVPlayerItem
        let usesProgressiveCaptionAdapter: Bool
        if remuxMatroska || localHigh10Pin != nil {
            usesProgressiveCaptionAdapter = false
            // A normal redirect retires the old URL's capability. It does not
            // retire the expected media length for the same checked AVI.
            let resolvedReadyAVI = readyDebridAVI.map {
                !stream.streamURL.isFileURL && stream.fileName == $0.fileName && stream.sizeBytes == $0.sizeBytes
                    && stream.debridService == $0.debridService && stream.requestHeaders == $0.requestHeaders
                    && stream.codec == $0.codec && stream.hdr == $0.hdr && stream.recoveryContext == $0.recoveryContext
            } ?? false
            guard localHigh10Pin != nil || resolvedReadyAVI || NativeMediaVODSession.canAttempt(stream) else {
                throw NativeBridgePreparationIssue.unsupportedFormat
            }
            let session = try NativeMediaVODSession(stream: stream, consumesBitmapSubtitles: consumesBitmapSubtitles,
                                                    localRepresentationPin: localHigh10Pin,
                                                    expectedDebridFileLength: expectedDebridFileLength)
            do {
                let url = try await session.start(preparingSourceTime: sourceTime,
                                                  episodeStart: sourceTime == 0 ? episodeStart : nil)
                try Task.checkCancellation()
                item = try await AVPlayerItemPreparation.makeBridge(url: url, session: session)
                PlaybackTrace.emit("native remux playback session prepared")
            } catch {
                // Keep diagnostic cases, never provider messages, URLs or headers.
                let category: String
                switch error {
                case let value as NativeMediaHTTPRangeReader.Failure: category = "delivery.\(value)"
                case let value as NativeMediaVODSession.Failure: category = "session.\(value)"
                case let value as NativeMediaVODPlan.Failure: category = "plan.\(value)"
                case let value as NativeMatroskaCueCatalog.Failure: category = "catalog.\(value)"
                case let value as NativeFragmentMuxer.Failure: category = "muxer.\(value)"
                case let value as NativeMediaInput.Failure: category = "input.\(value)"
                case let value as NativeMediaRemuxProducer.Failure: category = "producer.\(value)"
                case let value as NativeRemuxTimestampBootstrap.Failure: category = "bootstrap.\(value)"
                case let value as NativeVideoRendition.Failure: category = "video.\(value)"
                case let value as NativeVideoHDRMetadata.Failure: category = "hdr.\(value)"
                case let value as NativeHEVCParameterSets.Failure: category = "parameters.\(value)"
                default: category = String(reflecting: type(of: error))
                }
                PlaybackTrace.emit("native remux preparation rejected reason=\(PlaybackTrace.words(category))")
                await session.shutdown()
                try Task.checkCancellation()
                if let mismatch = error as? PlayerSourcePositionMismatch { throw mismatch }
                if let delivery = NativeStreamDeliveryIssue.from(error) { throw delivery }
                throw NativeBridgePreparationIssue(error)
            }
        } else if adaptsProgressiveCaptionResume,
                  NativeMediaVODSession.canAttemptProgressiveCaptionResume(stream, sourceTime: sourceTime),
                  let adapted = try await prepareProgressiveCaptionResume(for: stream, at: sourceTime,
                        expectedDebridFileLength: expectedDebridFileLength) {
            item = adapted
            usesProgressiveCaptionAdapter = true
        } else {
            usesProgressiveCaptionAdapter = false
            if startsWithReadyProgressiveRange {
                // The optional bridge was not used. The direct AVAsset
                // still uses the ordinary destination/format preflight.
                stream = try await resolveStream(stream)
                guard stream.sourceInput == nil, PlayerStreamURLPolicy.isLaunchable(stream) else {
                    throw PlayerEngineError.redactedInvalidStreamURL(stream.streamURL)
                }
            }
            let url = stream.streamURL
            if let options = Self.assetOptions(for: stream) {
                let asset = AVURLAsset(url: url, options: options)
                item = try await AVPlayerItemPreparation.makeDirect { AVPlayerItem(asset: asset) }
            } else {
                item = try await AVPlayerItemPreparation.makeDirect { AVPlayerItem(url: url) }
            }
        }
        if Task.isCancelled {
            await (item as? NativeMediaVODPlayerItem)?.nativeMediaSession.shutdown()
            throw CancellationError()
        }
        guard stream.verifiedNative3DFileIsUnchanged else { throw DownloadWatchPlaybackError.copyChanged }
        guard stream.savedResumeFileIsUnchanged else {
            await (item as? NativeMediaVODPlayerItem)?.nativeMediaSession.shutdown()
            throw ContinueWatchingResumeError.savedDownloadUnavailable
        }
        let usesNativeBridge = item is NativeMediaVODPlayerItem
        // AVFoundation applies this preference only to HLS. A provider URL
        // need not have an extension, and our single-file bridge isn't adaptive.
        if !usesNativeBridge, !stream.streamURL.isFileURL, let configureStreamingQuality {
            await configureStreamingQuality(item)
            try Task.checkCancellation()
        }
        item.preferredForwardBufferDuration = Self.preferredForwardBufferDuration(for: stream, usesNativeBridge: usesNativeBridge)
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        let player = makePlayer(item)
        // Only directly played LOCAL files use stall-minimization off. A local
        // movie remuxed on demand still needs its HLS segment-generation buffer.
        // Any REMOTE stream — debrid progressive MP4/MKV over
        // HTTPS — must let AVPlayer build a buffer before starting; otherwise
        // playImmediately on a shallow buffer produces the constant pause/rebuffer
        // loop users see. High-demand streams always wait too.
        player.automaticallyWaitsToMinimizeStalling = Self.shouldMinimizeStalls(for: stream, remuxMatroska: usesNativeBridge)

        return PreparedPlaybackSession(
            engineKind: kind,
            streamURL: stream.streamURL,
            avPlayer: player,
            playbackSession: nil,
            playbackRequest: nil,
            usesProgressiveCaptionAdapter: usesProgressiveCaptionAdapter
        )
    }

    @MainActor
    private func prepareProgressiveCaptionResume(for stream: StreamInfo, at sourceTime: TimeInterval,
                                                 expectedDebridFileLength: Int64?) async throws -> AVPlayerItem? {
        let session = try NativeMediaVODSession(stream: stream, expectedDebridFileLength: expectedDebridFileLength)
        do {
            let url = try await withThrowingTaskGroup(of: URL.self) { group in
                group.addTask {
                    try await session.start(preparingSourceTime: sourceTime, requiresProgressiveCaptionInventory: true)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(3))
                    throw PlayerEngineError.startupTimeout(.avPlayer)
                }
                defer { group.cancelAll() }
                guard let url = try await group.next() else { throw CancellationError() }
                return url
            }
            try Task.checkCancellation()
            PlaybackTrace.emit("progressive caption resume using authored native HLS")
            return try await AVPlayerItemPreparation.makeBridge(url: url, session: session)
        } catch {
            // Drain the optional reader before opening the original origin
            // again. A slow, unsupported or uncaptained MP4 stays native.
            await session.shutdown()
            try Task.checkCancellation()
            if let mismatch = error as? PlayerSourcePositionMismatch { throw mismatch }
            if expectedDebridFileLength != nil || NativeMediaVODSession.readyProgressiveRangeLength(stream) != nil,
               NativeStreamDeliveryIssue.from(error) == .fileChanged {
                throw NativeStreamDeliveryIssue.fileChanged
            }
            let reason: String
            switch error {
            case let value as NativeMediaVODSession.Failure: reason = "session.\(value)"
            case let value as NativeMediaVODPlan.Failure: reason = "plan.\(value)"
            case let value as NativeISOSampleCatalog.Failure: reason = "iso.\(value)"
            case let value as NativeISOAssetSource.Failure: reason = "source.\(value)"
            default: reason = String(describing: type(of: error))
            }
            PlaybackTrace.emit("progressive caption resume keeping direct AVPlayer reason=\(reason)")
            return nil
        }
    }

    @MainActor
    static func validateInitialPosition(_ requested: TimeInterval?, for item: AVPlayerItem) throws {
        // The bridge already validated its authored source clock. HLS served
        // duration can include a mux shift and is not that clock.
        guard !(item is NativeMediaVODPlayerItem), item.duration.isNumeric else { return }
        try PlayerSourcePositionMismatch.validate(requested, duration: item.duration.seconds)
    }

    @MainActor
    static func validateEpisodeBookmark(_ bookmark: PlayerEpisodeBookmarkCheck?, for item: AVPlayerItem,
                                        loadedChapters: [VPPlayerEngine.ChapterInfo] = []) throws {
        guard let bookmark else { return }
        let bridged = item as? NativeMediaVODPlayerItem
        let duration = bridged?.nativeMediaSession.authoredSourceDuration ?? item.duration.seconds
        if let mismatch = bookmark.mismatch(chapters: bridged?.authoredChapters ?? loadedChapters, duration: duration) {
            throw mismatch
        }
    }

    @MainActor
    static func authoredEpisodeStart(_ start: PlayerAuthoredEpisodeStart?, for item: AVPlayerItem,
                                    loadedChapters: [VPPlayerEngine.ChapterInfo] = []) -> TimeInterval? {
        let bridge = item as? NativeMediaVODPlayerItem
        return start?.position(chapters: bridge?.authoredChapters ?? loadedChapters,
                               duration: bridge?.nativeMediaSession.authoredSourceDuration ?? item.duration.seconds)
    }

    @MainActor
    static func episodeBoundary(for item: AVPlayerItem, coordinate: EpisodePlaybackCoordinate?, fileName: String,
                                loadedChapters: [VPPlayerEngine.ChapterInfo]) -> PlayerNativeEpisodeBoundary? {
        guard let coordinate else { return nil }
        let bridge = item as? NativeMediaVODPlayerItem
        return .init(coordinate: coordinate, fileName: fileName, chapters: bridge?.authoredChapters ?? loadedChapters,
                     duration: bridge?.nativeMediaSession.authoredSourceDuration ?? item.duration.seconds)
    }

    private static let remoteBuffer: TimeInterval = 2.5
    private static let highDemandBuffer: TimeInterval = 3

    static func preferredForwardBufferDuration(for stream: StreamInfo, usesNativeBridge: Bool) -> TimeInterval {
        if isHighDemandStream(stream) { return highDemandBuffer }
        // Even local remuxes need time to generate the next segment.
        return stream.streamURL.isFileURL && !usesNativeBridge ? 1.5 : remoteBuffer
    }

    /// Only promote our standard remote target. Never shorten an existing
    /// buffer or override automatic/custom settings on an item replacement.
    static func bufferUpgrade(for size: CGSize, isLocal: Bool, current: TimeInterval) -> TimeInterval? {
        guard !isLocal, current == remoteBuffer, PlayerPictureBufferPolicy.isUltraHD(size) else { return nil }
        return highDemandBuffer
    }

    @MainActor
    static func discardPreparedSession(_ prepared: PreparedPlaybackSession) async {
        let player = prepared.avPlayer
        let owner = (player?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession
        owner?.stop()
        player?.pause(); player?.replaceCurrentItem(with: nil)
        await owner?.shutdown()
    }

    struct ExpandedLanding {
        fileprivate let item: AVPlayerItem
        let position: TimeInterval?
        fileprivate let episode: EpisodePlaybackCoordinate?
        fileprivate let chapters: [VPPlayerEngine.ChapterInfo]?

        func authoredChapterInventory(for item: AVPlayerItem, episode: EpisodePlaybackCoordinate?) -> [VPPlayerEngine.ChapterInfo]? {
            self.item === item && self.episode == episode ? chapters : nil
        }
    }

    /// Offscreen preflight. Do not start transport, reparent the view, or
    /// mistake AVPlayerItem readiness for a decoded presentation frame.
    @MainActor
    static func checkExpandedCandidate(_ prepared: PreparedPlaybackSession, stream: StreamInfo,
                                       resumeAt requested: TimeInterval?, episode: EpisodePlaybackCoordinate? = nil) async throws -> ExpandedLanding {
        guard let player = prepared.avPlayer, let item = player.currentItem else {
            throw NativeExpandedSourcePreparation.Failure.unavailable
        }
        player.volume = 0
        let deadline = ContinuousClock.now + .seconds(readinessTimeout(for: stream))
        while item.status == .unknown {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw NativeExpandedSourcePreparation.Failure.timedOut }
            try await Task.sleep(for: .milliseconds(75))
        }
        try Task.checkCancellation()
        guard player.currentItem === item, item.status == .readyToPlay else {
            throw NativeExpandedSourcePreparation.Failure.unavailable
        }
        let (position, chapters) = try await expandedDestinationPosition(requested, episode: episode, stream: stream,
            item: item, deadline: deadline)
        try Task.checkCancellation()
        guard player.currentItem === item else { throw NativeExpandedSourcePreparation.Failure.unavailable }
        let landing = ExpandedLanding(item: item, position: position, episode: episode, chapters: chapters)
        guard let position, position != 0 else { return landing }
        try validateExpandedStart(prepared, position: position)
        guard player.rate == 0 else { throw NativeExpandedSourcePreparation.Failure.resumeUnavailable }
        guard ContinuousClock.now < deadline else { throw NativeExpandedSourcePreparation.Failure.timedOut }

        // A detached HLS bridge can have a ready item and a prepared target
        // segment, but no video consumer to complete its seek. Supply a
        // short-lived output without changing the item or starting transport.
        let sink: AVPlayerItemVideoOutput?
        if item is NativeMediaVODPlayerItem, !item.outputs.contains(where: { $0 is AVPlayerItemVideoOutput }) {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
            sink = output
        } else {
            sink = nil
        }
        defer { if let sink { item.remove(sink) } }

        // In Expanded, a ready item may still fail to read the desired range.
        // Check the destination while detached and silent, using the same
        // deadline as readiness. Leave the later caption-aware startup intact.
        let seek = AVPlayerSeekRequest(player: player, to: position)
        try await NativeExpandedSourcePreparation.checkResumeLanding(at: position, waitForSeek: {
            await seek.wait(until: deadline)
        }, pausedTime: {
            guard player.currentItem === item else { return nil }
            return expandedPausedClock(for: player)
        })
        return landing
    }

    @MainActor
    static func validateExpandedEpisodeLanding(_ prepared: PreparedPlaybackSession) throws {
        guard let landing = prepared.expandedLanding, prepared.avPlayer?.currentItem === landing.item else {
            throw NativeExpandedSourcePreparation.Failure.unavailable
        }
        try validateExpandedStart(prepared, position: landing.position, pausedLandingAt: landing.position)
        if landing.position == 0, let player = prepared.avPlayer {
            try NativeExpandedSourcePreparation.validateResumeLanding(at: 0, pausedTime: expandedPausedClock(for: player))
        }
    }

    // Optional metadata is best effort. A later episode cannot be admitted
    // without proof, so share the existing preflight deadline with its seek.
    @MainActor
    static func expandedChapterProof(required: Bool, deadline: ContinuousClock.Instant,
                                     inventory: @escaping @MainActor @Sendable () async throws -> [VPPlayerEngine.ChapterInfo],
                                     duration: @escaping @MainActor @Sendable () -> TimeInterval) async throws
        -> ([VPPlayerEngine.ChapterInfo], TimeInterval) {
        let limit = required ? deadline : min(deadline, ContinuousClock.now + .milliseconds(600))
        return try await AutomaticPlaybackSourceBudget.resolveLink(until: limit) { @MainActor in
            let chapters = try await inventory()
            // An otherwise-ready item can still report indefinite duration.
            // Never decide ownership from the value before the chapter read.
            var seconds = duration()
            while required && !chapters.isEmpty && (!seconds.isFinite || seconds <= 0) {
                try await Task.sleep(for: .milliseconds(25))
                seconds = duration()
            }
            return (chapters, seconds)
        }
    }

    @MainActor
    private static func expandedDestinationPosition(_ requested: TimeInterval?, episode: EpisodePlaybackCoordinate?,
                                                    stream: StreamInfo, item: AVPlayerItem,
                                                    deadline: ContinuousClock.Instant) async throws
        -> (TimeInterval?, [VPPlayerEngine.ChapterInfo]?) {
        guard let episode, let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: stream.fileName,
            for: .init(season: episode.season, episode: episode.episode)) else { return (requested, nil) }
        let requiresAuthoredStart = placement.first != episode.episode
        guard requiresAuthoredStart || (requested ?? 0) > 0 else { return (requested, nil) }

        let bridge = item as? NativeMediaVODPlayerItem
        let duration: TimeInterval
        // A complete inventory can prove ownership. A display-only prefix
        // could hide a duplicate episode header later in the file.
        let chapters: [VPPlayerEngine.ChapterInfo]
        if let bridge {
            duration = bridge.nativeMediaSession.authoredSourceDuration ?? item.duration.seconds
            chapters = bridge.authoredChapters ?? []
        } else {
            do {
                (chapters, duration) = try await expandedChapterProof(required: requiresAuthoredStart, deadline: deadline,
                    inventory: { try await readExpandedChapterInventory(from: item.asset) },
                    duration: { item.duration.seconds })
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !requiresAuthoredStart else { throw NativeExpandedSourcePreparation.Failure.episodeStartUnavailable }
                return (requested, nil)
            }
        }
        let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: episode, fileName: stream.fileName,
            chapters: chapters, duration: duration)
        if requiresAuthoredStart, bounds?.start == nil {
            throw NativeExpandedSourcePreparation.Failure.episodeStartUnavailable
        }
        if let requested, requested != 0 {
            if let bounds, !bounds.contains(requested) {
                throw PlayerSourcePositionMismatch(requested: requested, duration: duration,
                    authoredEpisodeStart: bounds.chapter.startTime)
            }
            return (requested, chapters)
        }
        return (bounds?.start ?? requested, chapters)
    }

    @MainActor
    private static func readExpandedChapterInventory(from asset: AVAsset) async throws -> [VPPlayerEngine.ChapterInfo] {
        guard let locale = try await asset.load(.availableChapterLocales).first,
              !PlayerViewStatePolicy.nativeMetadataTextRequiresBounding(locale.identifier) else { return [] }
        let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: [locale.identifier])
        guard groups.count <= PlayerViewStatePolicy.maximumNativeChapterCount else { return [] }
        var chapters: [VPPlayerEngine.ChapterInfo] = []
        chapters.reserveCapacity(groups.count)
        for (index, group) in groups.enumerated() {
            try Task.checkCancellation()
            let start = group.timeRange.start.seconds
            let end = CMTimeRangeGetEnd(group.timeRange).seconds
            guard start.isFinite, end.isFinite, start >= 0, end >= start else { return [] }
            let title: String
            if let label = group.items.first {
                title = try await label.load(.stringValue) ?? ""
                guard !PlayerViewStatePolicy.nativeMetadataTextRequiresBounding(title) else { return [] }
            } else {
                title = ""
            }
            chapters.append(.init(id: index, title: title, startTime: start, endTime: end))
        }
        return chapters
    }

    @MainActor
    static func validateExpandedStart(_ prepared: PreparedPlaybackSession, position: TimeInterval?,
                                      pausedLandingAt: TimeInterval? = nil) throws {
        guard let player = prepared.avPlayer, let item = player.currentItem, item.status == .readyToPlay else {
            throw NativeExpandedSourcePreparation.Failure.unavailable
        }
        if let bridge = item as? NativeMediaVODPlayerItem {
            guard let duration = bridge.nativeMediaSession.authoredSourceDuration else {
                throw NativeExpandedSourcePreparation.Failure.unavailable
            }
            try PlayerSourcePositionMismatch.validate(position, duration: duration)
        } else {
            try validateInitialPosition(position, for: item)
        }
        if let pausedLandingAt, pausedLandingAt != 0 {
            try NativeExpandedSourcePreparation.validateResumeLanding(at: pausedLandingAt, pausedTime: expandedPausedClock(for: player))
        }
    }

    @MainActor
    private static func expandedPausedClock(for player: AVPlayer) -> TimeInterval? {
        guard player.currentItem?.status == .readyToPlay, player.rate == 0, player.timeControlStatus == .paused
        else { return nil }
        return player.currentTime().seconds
    }

    /// Stream-aware readiness budget, mirroring `KSPlayerEngine.timeout(for:)`.
    /// The first decoded video frame (which the readiness gate requires) can lag
    /// several seconds behind `rate > 0` for large HEVC/AV1 remuxes on real
    /// hardware; a fixed 12s budget times those out even though playback is about
    /// to start. High-demand and big-container streams get the same extra head
    /// room KSPlayer already gets.
    static func readinessTimeout(for stream: StreamInfo) -> TimeInterval {
        if isHighDemandStream(stream) { return 24 }
        // Debrid delivery URLs are commonly extensionless. The original release
        // filename remains the authoritative container hint in that case.
        let ext = (stream.fileName as NSString).pathExtension.lowercased()
        if ["mkv", "ts", "m2ts", "avi", "wmv", "flv", "webm"].contains(ext) { return 18 }
        // Remote streams now build a buffer before starting (stall-minimization
        // on), so give them more than the 12s a local file needs.
        return stream.streamURL.isFileURL ? 12 : 18
    }

    static func shouldMinimizeStalls(for stream: StreamInfo, remuxMatroska: Bool) -> Bool {
        remuxMatroska || !stream.streamURL.isFileURL || isHighDemandStream(stream)
    }

    /// Streams whose codec/bitrate make them meaningfully more stall-prone than
    /// standard 1080p H.264, warranting a deeper buffer and stall-minimization.
    static func isHighDemandStream(_ stream: StreamInfo) -> Bool {
        let urlExtension = stream.streamURL.pathExtension.lowercased()
        let fileExtension = (stream.fileName as NSString).pathExtension.lowercased()
        if urlExtension == "m3u8" || fileExtension == "m3u8" { return true }
        if stream.hasUltraHDHint { return true }
        if stream.codec == .av1 || stream.codec == .vp9 { return true }
        if stream.hdr == .dolbyVision || stream.hdr == .hdr10Plus { return true }
        if stream.audio == .atmos || stream.audio == .trueHD || stream.audio == .dtsHDMA { return true }
        return stream.fileName.lowercased().contains("remux")
    }

    static func assetOptions(for stream: StreamInfo) -> [String: Any]? {
        if stream.requiresVerifiedNative3D {
            return [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)]
        }
        guard let headers = StreamInfo.normalizedRequestHeaders(stream.requestHeaders) else {
            return nil
        }

        return ["AVURLAssetHTTPHeaderFieldsKey": headers]
    }

    /// A mounted AVPlayerLayer/AVPlayerView reporting `readyForDisplay` is the
    /// authoritative first-frame signal. It is scoped to the current player by
    /// the surface callback, so playback-rate and track metadata races must not
    /// override a frame that the actual presentation surface can display.
    static func videoStartSucceeded(isMountedSurfaceReady: Bool) -> Bool {
        isMountedSurfaceReady
    }

    enum VideoStartupReadinessAction: Equatable {
        case ready
        case wait
        case failAudioOnly
        case failBlackVideo
        case failNoDecodedFrame
    }

    static let audioOnlyVideoFailoverDelay: TimeInterval = 1.2
    static let blackVideoFailoverDelay: TimeInterval = 2.4
    static let noFirstFrameProgressFailoverDelay: TimeInterval = 5.0

    /// Whether the short "no first frame" failover timer should accrue while the
    /// mounted surface has not yet displayed a frame.
    ///
    /// A remote stream that is legitimately filling its network buffer —
    /// `waitingToPlayAtSpecifiedRate` for a stall-minimizing reason, before the
    /// buffer is likely to keep up — is NOT a decoder failure and must not count
    /// toward the 5s deadline; otherwise a slow-first-byte CDN stream fails over
    /// (or reaches "Cannot Open") prematurely, before its real 18/24s readiness
    /// budget. Arm the timer only once the clock actually progresses (real
    /// playback) or the buffer is already likely to keep up (so a still-missing
    /// frame is a genuine render failure rather than network wait). The overall
    /// `waitUntilReady` timeout still bounds a truly dead stream, so failover
    /// remains reachable.
    static func shouldArmNoFirstFrameTimer(
        isPlaying: Bool,
        isWaitingToPlayAtSpecifiedRate: Bool,
        isWaitingForNetworkBuffering: Bool,
        isPlaybackLikelyToKeepUp: Bool
    ) -> Bool {
        if isPlaying { return true }
        guard isWaitingToPlayAtSpecifiedRate else { return false }
        if isWaitingForNetworkBuffering, !isPlaybackLikelyToKeepUp {
            return false
        }
        return true
    }

    /// `true` when AVPlayer is waiting specifically because it is building a
    /// network buffer (`toMinimizeStalls` / `evaluatingBufferingRate`) rather than
    /// for a non-buffering reason.
    static func isNetworkBufferingWaitReason(_ reason: AVPlayer.WaitingReason?) -> Bool {
        guard let reason else { return false }
        return reason == .toMinimizeStalls || reason == .evaluatingBufferingRate
    }

    static func videoStartupReadinessAction(
        hasVideoTracks: Bool,
        isMountedSurfaceReady: Bool,
        isPlaying: Bool,
        videoMissingPlaybackElapsed: TimeInterval,
        readyNoFrameElapsed: TimeInterval = 0,
        audioOnlyFailureDelay: TimeInterval = audioOnlyVideoFailoverDelay,
        blackVideoFailureDelay: TimeInterval = blackVideoFailoverDelay,
        noFirstFrameProgressFailureDelay: TimeInterval = noFirstFrameProgressFailoverDelay
    ) -> VideoStartupReadinessAction {
        if videoStartSucceeded(isMountedSurfaceReady: isMountedSurfaceReady) {
            return .ready
        }
        guard isPlaying else {
            if !isMountedSurfaceReady,
               readyNoFrameElapsed >= noFirstFrameProgressFailureDelay {
                return .failNoDecodedFrame
            }
            return .wait
        }
        if !hasVideoTracks {
            return videoMissingPlaybackElapsed >= audioOnlyFailureDelay ? .failAudioOnly : .wait
        }
        return videoMissingPlaybackElapsed >= blackVideoFailureDelay ? .failBlackVideo : .wait
    }

    /// An optional post-start decoded-frame probe. Startup never depends on this
    /// output: some AVFoundation pipelines render through AVPlayerLayer without
    /// making pixel buffers available here. Callers must arm any stall recovery
    /// only after this particular monitor has produced a frame.
    @MainActor
    final class DecodedFrameMonitor {
        private weak var item: AVPlayerItem?
        private let output: AVPlayerItemVideoOutput
        private var clockEvidence = NativeVideoProbeClockEvidence()

        init(item: AVPlayerItem) {
            self.item = item
            output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
        }

        @MainActor deinit {
            detach()
        }

        func pollForNewDecodedFrame() -> Bool {
            guard item != nil else { return false }
            let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            guard output.hasNewPixelBuffer(forItemTime: itemTime) else {
                return false
            }
            return output.copyPixelBuffer(
                forItemTime: itemTime,
                itemTimeForDisplay: nil
            ) != nil
        }

        func monitorsCurrentItem(of player: AVPlayer) -> Bool {
            guard let item else { return false }
            return player.currentItem === item
        }

        /// Sample the existing video output; no new reader or seek is needed.
        func resumeArtwork(at time: CMTime, bounds: PlayerEpisodeChapterBounds?) -> CVReadOnlyPixelBuffer? {
            guard item != nil, time.seconds.isFinite, time.seconds >= 0 else { return nil }
            var displayed = CMTime.invalid
            guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayed),
                  FrameCaptureService.acceptsRenderedResumeTime(displayed.seconds, requested: time.seconds,
                    bounds: bounds) else { return nil }
            return CVReadOnlyPixelBuffer(unsafeBuffer: buffer)
        }

        func observeNativeTransportProgress(player: AVPlayer, acceptsWindowState: Bool) -> Bool {
            clockEvidence.observe(
                transportIsPlaying: acceptsWindowState && monitorsCurrentItem(of: player)
                    && item?.status == .readyToPlay && player.timeControlStatus == .playing,
                mediaTime: player.currentTime().seconds,
                uptime: ProcessInfo.processInfo.systemUptime,
                rate: player.rate
            )
        }

        func detach() {
            guard let item, item.outputs.contains(where: { $0 === output }) else {
                self.item = nil
                return
            }
            item.remove(output)
            self.item = nil
        }

        #if DEBUG && targetEnvironment(simulator)
        /// QA only: sample the *existing* output, without adding a BGRA output
        /// that could change the decoder/render path being investigated.
        func diagnosticFrame(at time: CMTime) -> (jpeg: Data, displayTime: Double, format: UInt32)? {
            guard item != nil else { return nil }
            var displayed = CMTime.invalid
            guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayed) else { return nil }
            let image = CIImage(cvPixelBuffer: buffer)
            guard let cg = CIContext().createCGImage(image, from: image.extent),
                  let jpeg = FrameCaptureService.encodeJPEG(cg) else { return nil }
            return (jpeg, displayed.seconds, CVPixelBufferGetPixelFormatType(buffer))
        }
        #endif
    }

    @MainActor
    static func makeDecodedFrameMonitor(for player: AVPlayer) -> DecodedFrameMonitor? {
        guard let item = player.currentItem else { return nil }
        return DecodedFrameMonitor(item: item)
    }

    @MainActor
    static func itemHasVideoTracks(_ item: AVPlayerItem) -> Bool {
        item.tracks.contains { track in
            track.assetTrack?.mediaType == .video
        }
    }

    @MainActor
    static func waitUntilItemReady(player: AVPlayer, timeout: TimeInterval) async throws {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout > 0 else {
            throw PlayerEngineError.initializationFailed(.avPlayer, "Invalid item readiness timeout.")
        }
        guard let item = player.currentItem else {
            throw PlayerEngineError.initializationFailed(.avPlayer, "Missing AVPlayerItem.")
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        while true {
            try Task.checkCancellation()
            guard player.currentItem === item else {
                throw PlayerEngineError.initializationFailed(.avPlayer, "The playback item changed during startup.")
            }
            if item.status == .failed || item.error != nil {
                throw startupFailure(for: item)
            }
            if item.status == .readyToPlay { return }
            guard clock.now < deadline else {
                throw PlayerEngineError.initializationFailed(.avPlayer, "The playback item did not become ready in time.")
            }
            try await Task.sleep(for: min(.milliseconds(50), clock.now.duration(to: deadline)))
        }
    }

    @MainActor
    static func waitUntilReady(
        player: AVPlayer,
        isMountedSurfaceReady: @escaping @MainActor () -> Bool,
        timeout: TimeInterval = 12,
        pollInterval: Duration = .milliseconds(150),
        onState: ((PlayerPlaybackState, String?) -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout > 0, pollInterval > .zero else {
            throw PlayerEngineError.initializationFailed(.avPlayer, "Invalid readiness timeout.")
        }

        guard let item = player.currentItem else {
            throw PlayerEngineError.initializationFailed(.avPlayer, "Missing AVPlayerItem.")
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var videoMissingPlaybackStartedAt: ContinuousClock.Instant?
        var readyNoFrameStartedAt: ContinuousClock.Instant?

        func checkCurrentItem() throws {
            try Task.checkCancellation()
            guard player.currentItem === item else {
                throw PlayerEngineError.initializationFailed(.avPlayer, "The playback item changed during startup.")
            }
        }

        func elapsed(since start: ContinuousClock.Instant, at end: ContinuousClock.Instant) -> TimeInterval {
            let value = start.duration(to: end).components
            return Double(value.seconds) + Double(value.attoseconds) / 1_000_000_000_000_000_000
        }

        while clock.now < deadline {
            try checkCurrentItem()
            let now = clock.now
            if item.status == .failed || item.error != nil {
                throw startupFailure(for: item)
            }
            if videoStartSucceeded(isMountedSurfaceReady: isMountedSurfaceReady()) {
                onState?(.playing, "AVPlayer surface displayed its first frame.")
                return
            }

            switch item.status {
            case .failed:
                throw startupFailure(for: item)

            case .readyToPlay:
                let isPlaying = player.rate > 0 || player.timeControlStatus == .playing
                // Network buffering (`toMinimizeStalls`/`evaluatingBufferingRate`)
                // is not a decoder failure — don't accrue the no-frame timer while
                // the CDN is still delivering the first bytes (FIX: slow-first-byte
                // streams were failing over after 5s, before their readiness budget).
                let isPlaybackRequested = shouldArmNoFirstFrameTimer(
                    isPlaying: isPlaying,
                    isWaitingToPlayAtSpecifiedRate:
                        player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                    isWaitingForNetworkBuffering:
                        isNetworkBufferingWaitReason(player.reasonForWaitingToPlay),
                    isPlaybackLikelyToKeepUp: item.isPlaybackLikelyToKeepUp
                )
                let hasVideoTracks = itemHasVideoTracks(item)
                if isPlaying,
                   !isMountedSurfaceReady() {
                    videoMissingPlaybackStartedAt = videoMissingPlaybackStartedAt ?? now
                } else {
                    videoMissingPlaybackStartedAt = nil
                }
                let videoMissingElapsed = videoMissingPlaybackStartedAt.map {
                    elapsed(since: $0, at: now)
                } ?? 0
                if isPlaybackRequested,
                   !isMountedSurfaceReady() {
                    readyNoFrameStartedAt = readyNoFrameStartedAt ?? now
                } else {
                    readyNoFrameStartedAt = nil
                }
                let readyNoFrameElapsed = readyNoFrameStartedAt.map {
                    elapsed(since: $0, at: now)
                } ?? 0

                switch videoStartupReadinessAction(
                    hasVideoTracks: hasVideoTracks,
                    isMountedSurfaceReady: isMountedSurfaceReady(),
                    isPlaying: isPlaying,
                    videoMissingPlaybackElapsed: videoMissingElapsed,
                    readyNoFrameElapsed: readyNoFrameElapsed
                ) {
                case .ready:
                    onState?(.playing, "AVPlayer is rendering.")
                    return

                case .failAudioOnly:
                    throw PlayerEngineError.initializationFailed(
                        .avPlayer,
                        "Stream started as audio-only (no video track); falling back to compatibility engine."
                    )

                case .failBlackVideo:
                    throw PlayerEngineError.initializationFailed(
                        .avPlayer,
                        "AVPlayer started audio but its mounted surface never displayed video; falling back to compatibility engine."
                    )

                case .failNoDecodedFrame:
                    throw PlayerEngineError.initializationFailed(
                        .avPlayer,
                        "AVPlayer's mounted surface never displayed a video frame; falling back to compatibility engine."
                    )

                case .wait:
                    break
                }

                if isPlaying {
                    // Playing but no video frame yet. If the item has no video
                    // tracks at all, this is a true audio-only/black-screen start:
                    if !hasVideoTracks {
                        onState?(.buffering, "Waiting for video — may fall back to compatibility engine.")
                    } else {
                        onState?(.buffering, "AVPlayer is rendering audio; waiting for first video frame.")
                    }
                } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate || item.isPlaybackBufferEmpty {
                    onState?(.buffering, "AVPlayer is buffering.")
                } else {
                    onState?(.buffering, "AVPlayer is ready; waiting for first frame.")
                }

            case .unknown:
                onState?(.preparing, "Loading stream metadata.")

            @unknown default:
                onState?(.buffering, "Waiting for AVPlayer readiness.")
            }

            try await Task.sleep(for: min(pollInterval, max(.zero, clock.now.duration(to: deadline))))
        }

        try checkCurrentItem()
        // Deadline reached. Distinguish an audio-only/black-screen start (AVPlayer
        // is playing sound but never produced video) from a plain startup timeout
        // so the caller fails over to KSPlayer in both cases.
        if videoStartSucceeded(isMountedSurfaceReady: isMountedSurfaceReady()) {
            onState?(.playing, "AVPlayer surface displayed its first frame.")
            return
        }
        if let videoMissingPlaybackStartedAt {
            let elapsed = elapsed(since: videoMissingPlaybackStartedAt, at: clock.now)
            let hasVideoTracks = itemHasVideoTracks(item)
            let action = videoStartupReadinessAction(
                hasVideoTracks: hasVideoTracks,
                isMountedSurfaceReady: isMountedSurfaceReady(),
                isPlaying: true,
                videoMissingPlaybackElapsed: elapsed,
                audioOnlyFailureDelay: min(audioOnlyVideoFailoverDelay, timeout),
                blackVideoFailureDelay: min(blackVideoFailoverDelay, timeout)
            )
            switch action {
            case .failAudioOnly:
                throw PlayerEngineError.initializationFailed(
                    .avPlayer,
                    "Stream started as audio-only (no video track); falling back to compatibility engine."
                )
            case .failBlackVideo:
                throw PlayerEngineError.initializationFailed(
                    .avPlayer,
                    "AVPlayer started audio but its mounted surface never displayed video; falling back to compatibility engine."
                )
            case .failNoDecodedFrame:
                throw PlayerEngineError.initializationFailed(
                    .avPlayer,
                    "AVPlayer's mounted surface never displayed a video frame; falling back to compatibility engine."
                )
            case .ready, .wait:
                break
            }
        }

        if let readyNoFrameStartedAt {
            let elapsed = elapsed(since: readyNoFrameStartedAt, at: clock.now)
            let hasVideoTracks = itemHasVideoTracks(item)
            let action = videoStartupReadinessAction(
                hasVideoTracks: hasVideoTracks,
                isMountedSurfaceReady: isMountedSurfaceReady(),
                isPlaying: player.rate > 0 || player.timeControlStatus == .playing,
                videoMissingPlaybackElapsed: 0,
                readyNoFrameElapsed: elapsed,
                noFirstFrameProgressFailureDelay: min(noFirstFrameProgressFailoverDelay, timeout)
            )
            if action == .failNoDecodedFrame {
                throw PlayerEngineError.initializationFailed(
                    .avPlayer,
                    "AVPlayer's mounted surface never displayed a video frame; falling back to compatibility engine."
                )
            }
        }

        throw PlayerEngineError.startupTimeout(.avPlayer)
    }

    static func startupFailure(for item: AVPlayerItem) -> Error {
        let event = item.errorLog()?.events.last
        return startupFailure(statusCode: event?.errorStatusCode ?? 0, comment: event?.errorComment,
                              itemError: item.error, statusDomain: event?.errorDomain)
    }

    static func startupFailure(statusCode: Int, comment: String?, itemError: Error?, statusDomain: String? = nil) -> Error {
        #if os(visionOS)
        if let failure = itemError as NSError?, let issue = NativeItemFormatIssue(failure) {
            if PlayerStartupFailurePolicy.permitsFormatRecovery(failure, statusCode: statusCode,
                                                                statusDomain: statusDomain, comment: comment) {
                return issue
            }
            if statusCode == 0, let denial = PlayerStartupFailurePolicy.deniedLinkStatus(in: failure) {
                return PlayerEngineError.initializationFailed(.avPlayer,
                    failureDescription(statusCode: denial, comment: nil, itemError: nil))
            }
        }
        #endif
        return PlayerEngineError.initializationFailed(.avPlayer,
            failureDescription(statusCode: statusCode, comment: comment, itemError: itemError))
    }

    static func failureDescription(statusCode: Int, comment: String?, itemError: Error?) -> String {
        let trimmedComment = comment?.trimmingCharacters(in: .whitespacesAndNewlines)

        if statusCode > 0, let trimmedComment, !trimmedComment.isEmpty {
            return "HTTP \(statusCode): \(IndexerLogSanitizer.redactedMessage(trimmedComment))"
        }

        if statusCode > 0 {
            return "HTTP \(statusCode) while loading stream."
        }

        if let trimmedComment, !trimmedComment.isEmpty {
            return IndexerLogSanitizer.redactedMessage(trimmedComment)
        }

        if let itemError = itemError {
            return IndexerLogSanitizer.redactedErrorMessage(itemError)
        }

        return "Unknown AVPlayer item error"
    }
}
