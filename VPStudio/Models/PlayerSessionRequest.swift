import Foundation

/// A live launch contract, not an app-wide network setting. Only the launch
/// owner can choose it; an AVKit scene archive can't restore a source.
enum PlaybackSessionScope: Sendable, Equatable {
    case standard
    case downloadsOnly
    case serverHistory
    case cloudTransfer

    var allowsOnlineFeatures: Bool { self == .standard }
    var tracksLocalViewing: Bool { self == .standard || self == .downloadsOnly }

    func admits(_ stream: StreamInfo) -> Bool {
        switch self {
        case .standard: true
        case .downloadsOnly:
            (stream.streamURL.isFileURL && stream.debridService == "local")
                || (stream.sourceInput != nil && stream.recoveryContext == nil && PlayerStreamURLPolicy.isLaunchable(stream))
        case .serverHistory:
            stream.isTrustedConfiguredServerURL && stream.recoveryContext?.resolutionAuthority == .yawfStream
                && stream.recoveryContext?.reuseExistingTransferOnly == true
        case .cloudTransfer:
            stream.isTrustedDebridDirectURL && stream.recoveryContext == nil
                && (stream.debridService == DebridServiceType.torBox.rawValue || stream.debridService == DebridServiceType.realDebrid.rawValue)
        }
    }

    func artworkPath(_ path: String?) -> String? {
        allowsOnlineFeatures ? path : nil
    }

    func admits(_ episode: PlayerSessionRequest.NextEpisodeCandidate) -> Bool {
        allowsOnlineFeatures || (self == .downloadsOnly && episode.hasLocalDownload)
    }
}

/// An exact chapter selected from a managed file, not a filename-based hint.
/// Keep its proof through preparation without parsing the same file a third time.
struct PlayerDownloadedEpisodeChapter: Sendable {
    private struct FileVersion: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
        let modification: Date

        init?(_ url: URL) {
            guard url.isFileURL, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber, size.uint64Value > 0,
                  let modification = attributes[.modificationDate] as? Date else { return nil }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.modification = modification
        }
    }

    let interval: Range<TimeInterval>
    let episodeID: String
    private let stream: StreamInfo
    private let version: FileVersion

    static func verify(_ task: DownloadTask, stream: StreamInfo, episodeID: String,
                       coordinate: EpisodePlaybackCoordinate) async throws -> Self? {
        let file = stream.streamURL
        guard !episodeID.isEmpty, task.destinationURL == file, task.fileName == stream.fileName,
              let fingerprint = stream.localCheckpointFingerprint, DownloadPlaybackPolicy.fingerprint(for: task) == fingerprint,
              let version = FileVersion(file),
              let interval = try await DownloadPlaybackPolicy.combinedWatchInterval(in: task, for: coordinate),
              FileVersion(file) == version else { return nil }
        return .init(interval: interval, episodeID: episodeID, stream: stream, version: version)
    }

    func stillDescribes(_ source: StreamInfo) -> Bool {
        stream == source && stream.matchesPlaybackRequest(source)
            && stream.localCheckpointFingerprint == source.localCheckpointFingerprint
            && FileVersion(source.streamURL) == version
    }

    func position(in source: StreamInfo, resuming time: TimeInterval?) throws -> TimeInterval {
        let target = time ?? interval.lowerBound
        guard target.isFinite, interval.contains(target), stillDescribes(source) else {
            throw DownloadWatchPlaybackError.episodeChapterUnavailable
        }
        return target
    }

    func acceptsLanding(in source: StreamInfo, requested: TimeInterval, actual: TimeInterval, completed: Bool) -> Bool {
        completed && interval.contains(requested) && interval.contains(actual)
            && AVPlayerSeekRequest.acceptsLanding(actual: actual, target: requested) && stillDescribes(source)
    }
}

/// Titles a title page hands the player for its finished screen (journey J36).
struct PlayerMoreLikeThis: Sendable, Equatable {
    static let limit = 3
    /// The title page the player was started from; only it consumes a chosen title.
    let originTitleID: String
    let titles: [MediaPreview]

    init?(originTitleID: String, titles: [MediaPreview]) {
        let shown = Array(titles.prefix(Self.limit))
        guard !shown.isEmpty else { return nil }
        self.originTitleID = originTitleID
        self.titles = shown
    }
}

/// A finished-screen poster the viewer chose: the player closes and the title page
/// it came from opens this title through its own More Like This route (journey J36).
struct PlayerRelatedTitleRoute: Equatable, Identifiable {
    let id = UUID()
    let originTitleID: String
    let title: MediaPreview
}

struct PlayerSessionRequest: Codable, Sendable, Identifiable, Hashable {
    private enum CodingKeys: String, CodingKey {
        case id
    }
    enum DownloadedStart: Sendable, Equatable {
        case beginning
        case resume(TimeInterval)
        case offerResume(time: TimeInterval, duration: TimeInterval, episodeInterval: Range<TimeInterval>? = nil)
    }
    struct NextEpisodeCandidate: Codable, Sendable, Equatable, Hashable {
        struct RetainedSeasonBoundary: Codable, Sendable, Equatable, Hashable {
            let predecessorID: String
            let predecessor: EpisodePlaybackCoordinate
            let catalogOpenerID: String
        }

        struct SavedFile: Codable, Sendable, Equatable, Hashable {
            struct CombinedSuccessor: Codable, Sendable, Equatable, Hashable {
                let predecessor: EpisodePlaybackCoordinate
                let interval: Range<TimeInterval>
            }

            let downloadID: String
            let fileName: String
            let bytes: Int64?
            let downloadedCopyFingerprint: String?
            // When a bookmark resolved an otherwise ambiguous download,
            // this offer must not later become a plain Play of that copy.
            let requiresResume: Bool?
            let combinedSuccessor: CombinedSuccessor?

            init(_ file: PlayerSavedEpisode, requiresResume: Bool? = nil, combinedSuccessor: CombinedSuccessor? = nil) {
                downloadID = file.id
                fileName = file.fileName
                bytes = file.bytes
                downloadedCopyFingerprint = file.downloadedCopyFingerprint
                self.requiresResume = requiresResume
                self.combinedSuccessor = combinedSuccessor
            }
        }

        var episodeId: String
        var seasonNumber: Int
        var episodeNumber: Int
        var title: String
        var details: PlayerEpisodeDetails?
        var savedFile: SavedFile?
        var requiresDownloadChoice: Bool? = nil
        var retainedSeasonBoundary: RetainedSeasonBoundary? = nil

        init(
            episodeId: String,
            seasonNumber: Int,
            episodeNumber: Int,
            title: String,
            details: PlayerEpisodeDetails? = nil,
            savedFile: SavedFile? = nil
        ) {
            self.episodeId = episodeId
            self.seasonNumber = seasonNumber
            self.episodeNumber = episodeNumber
            self.title = title
            self.details = details?.matching(episodeId)
            self.savedFile = savedFile
        }

        init(episode: Episode) {
            self.init(episodeId: episode.id, seasonNumber: episode.seasonNumber,
                      episodeNumber: episode.episodeNumber, title: episode.displayTitle,
                      details: PlayerEpisodeDetails(episode))
        }

        var needsDownloadChoice: Bool { requiresDownloadChoice == true }
        var hasLocalDownload: Bool { savedFile != nil || needsDownloadChoice }
        var nextActionTitle: String { needsDownloadChoice ? "Choose Version" : "Play Next" }
        var nextActionSymbol: String { needsDownloadChoice ? "rectangle.on.rectangle" : "forward.end.fill" }
        var downloadCoordinate: EpisodePlaybackCoordinate? {
            guard needsDownloadChoice else { return nil }
            return .init(season: seasonNumber, episode: episodeNumber)
        }

        var openingStatus: String {
            if savedFile?.requiresResume == true { return "Resuming download…" }
            if savedFile?.combinedSuccessor != nil { return "Opening next chapter…" }
            return savedFile == nil ? "Finding a source…" : "Opening download…"
        }
    }

    var id: UUID
    var stream: StreamInfo
    var availableStreams: [StreamInfo]
    #if os(visionOS)
    // Live session only. Unresolved releases are not playable queue entries
    // and must never be encoded into scene restoration.
    var openingReserve: PlayerOpeningReserve?
    var resumeVersions: PlayerResumeVersions?
    #endif
    var mediaTitle: String
    var mediaId: String
    var imdbId: String?
    var tmdbId: Int?
    var posterPath: String?
    var backdropPath: String?
    var episodeId: String?
    var episodeDisplayTitle: String?
    var nextEpisode: NextEpisodeCandidate?
    // Live session only. A known episode can start without waiting for its
    // successor; this holds its coordinates until the catalog query settles.
    var pendingNextEpisodeLookup: EpisodePlaybackCoordinate?
    var mediaDetails: PlayerMediaDetails?
    var episodeDetails: PlayerEpisodeDetails?
    /// A Resume button already made the resume/start-over decision.
    var resumeOnOpen: Bool = false
    /// Live Resume handoff: this time was verified against the same history
    /// record that chose the source. It must not survive a source/episode change.
    var initialContinueWatchingResume: TimeInterval?
    /// A live decision to restart the same verified file, not to erase History.
    var initialContinueWatchingRestart = false
    /// A local-file row already chose a start position for the live item.
    var initialDownloadedStart: DownloadedStart?
    var initialDownloadedEpisodeChapter: PlayerDownloadedEpisodeChapter?
    /// Only for a live YAWF history launch; zero marks an explicit restart of a saved row.
    var initialServerResume: TimeInterval?
    var serverProgressCheckpoint: YAWFHistoryProgressCheckpoint?
    var historyPlaybackLink: YAWFHistoryPlaybackLink?
    var playingHistoryEpisode: YAWFPlayingHistoryEpisode?
    var playbackScope: PlaybackSessionScope = .standard
    /// Live session only, set by a title page: up to three of its already-loaded
    /// "More Like This" previews for the finished screen (journey J36). Never encoded,
    /// not part of equality (which is the id), nil from every other entry point.
    var moreLikeThis: PlayerMoreLikeThis?
    private(set) var isTransportRedactedRestoration: Bool = false

    init(
        id: UUID = UUID(),
        stream: StreamInfo,
        availableStreams: [StreamInfo] = [],
        mediaTitle: String,
        mediaId: String,
        imdbId: String? = nil,
        tmdbId: Int? = nil,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        episodeId: String? = nil,
        episodeDisplayTitle: String? = nil,
        nextEpisode: NextEpisodeCandidate? = nil,
        pendingNextEpisodeLookup: EpisodePlaybackCoordinate? = nil,
        mediaDetails: PlayerMediaDetails? = nil,
        episodeDetails: PlayerEpisodeDetails? = nil,
        resumeOnOpen: Bool = false
    ) {
        self.id = id
        self.stream = stream
        self.availableStreams = availableStreams
        self.mediaTitle = mediaTitle
        self.mediaId = mediaId
        self.imdbId = IMDbIdentifierPolicy.appScopedID(in: imdbId) ?? IMDbIdentifierPolicy.appScopedID(in: mediaId)
        self.tmdbId = tmdbId
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.episodeId = episodeId
        self.episodeDisplayTitle = episodeId == nil ? nil : PlayerEpisodeDisplayPolicy.normalized(episodeDisplayTitle)
        self.nextEpisode = nextEpisode
        self.pendingNextEpisodeLookup = nextEpisode == nil ? pendingNextEpisodeLookup : nil
        self.mediaDetails = mediaDetails
        self.episodeDetails = episodeDetails?.matching(episodeId)
        self.resumeOnOpen = resumeOnOpen
    }

    /// Scene restoration persists only the opaque session identifier. Signed
    /// media URLs, fallback URLs, recovery IDs, request metadata, and viewing
    /// identity remain in the live AppState session and never enter SwiftUI's
    /// restoration archive.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        stream = StreamInfo(
            streamURL: URL(string: "https://invalid.invalid/")!,
            quality: .unknown,
            codec: .unknown,
            audio: .unknown,
            source: .unknown,
            hdr: .sdr,
            fileName: "unavailable",
            sizeBytes: nil,
            debridService: "restoration"
        )
        availableStreams = []
        mediaTitle = "Playback unavailable"
        mediaId = ""
        imdbId = nil
        tmdbId = nil
        posterPath = nil
        backdropPath = nil
        episodeId = nil
        episodeDisplayTitle = nil
        nextEpisode = nil
        pendingNextEpisodeLookup = nil
        mediaDetails = nil
        episodeDetails = nil
        isTransportRedactedRestoration = true
    }

    // Identity is keyed solely on the stable `id` (a UUID assigned once when the
    // session is opened and carried through `CodingKeys`). SwiftUI's
    // `WindowGroup(id:"player", for:)` serializes the value into the scene and
    // hands a *round-tripped* copy back to `dismissWindow(id:value:)`. Synthesized
    // Equatable/Hashable would compare every field — including `StreamInfo`'s
    // runtime-only `requestHeaders`, which is excluded from `CodingKeys` and so
    // comes back `nil` after the round-trip. That mismatch made `dismissWindow`
    // fail to find the window for KSPlayer-path streams (Stremio/direct), leaving a
    // dead player window open. Comparing only `id` makes the round-tripped value
    // match the in-memory request regardless of any non-encoded fields.
    static func == (lhs: PlayerSessionRequest, rhs: PlayerSessionRequest) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    func shouldResumeOnOpen(episodeID: String?) -> Bool {
        resumeOnOpen && episodeId == episodeID && !isTransportRedactedRestoration
    }

    func serverResume(for stream: StreamInfo, episodeID: String?) -> TimeInterval? {
        guard ownsServerHistoryPlayback(stream, episodeID: episodeID), let target = initialServerResume,
              target.isFinite, target > 0 else { return nil }
        return target
    }

    func serverFirstPlay(for stream: StreamInfo, episodeID: String?) -> YAWFPlayingHistoryEpisode? {
        guard initialServerResume == nil, serverProgressCheckpoint == nil,
              let current = playingHistoryEpisode, current.episode.id == episodeID, current.canSaveFirstProgress,
              ownsServerHistoryPlayback(stream, episodeID: episodeID) else { return nil }
        return current
    }

    func serverProgressStart(for stream: StreamInfo, episodeID: String?) -> TimeInterval? {
        if let resume = serverResume(for: stream, episodeID: episodeID) { return resume }
        // A same-file renewal consumes its link permit, not its authority to
        // save to the original row (or create the verified first-play row).
        if initialServerResume == 0, serverProgressCheckpoint != nil,
           ownsServerHistoryPlayback(stream, episodeID: episodeID) { return 0 }
        return serverFirstPlay(for: stream, episodeID: episodeID).map { _ in 0 }
    }

    private func ownsServerHistoryPlayback(_ stream: StreamInfo, episodeID: String?) -> Bool {
        playbackScope == .serverHistory && !isTransportRedactedRestoration && self.stream == stream
            && self.stream.matchesPlaybackRequest(stream) && playbackScope.admits(stream) && episodeId == episodeID
    }

    func renewableHistoryLink(for stream: StreamInfo, episodeID: String?) -> YAWFHistoryPlaybackLink? {
        // A ready-only successor can legitimately start at zero. The exact
        // scoped link, not the presence of a timestamp, authorizes renewal.
        guard ownsServerHistoryPlayback(stream, episodeID: episodeID),
              let historyPlaybackLink, historyPlaybackLink.permits(stream) else { return nil }
        return historyPlaybackLink
    }

    func adoptingRenewedHistoryStream(_ renewed: StreamInfo, replacing stale: StreamInfo,
                                      episodeID: String?) -> Self? {
        guard renewableHistoryLink(for: stale, episodeID: episodeID) != nil, playbackScope.admits(renewed),
              case .renewReadyLink(let context)? = PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0),
              PlayerStreamLinkRecovery.isSameReadyFile(at: renewed, replacing: stale, context: context) else { return nil }
        var request = self
        request.stream = renewed
        request.availableStreams = []
        request.historyPlaybackLink = nil
        return request
    }

    func continueWatchingResume(for stream: StreamInfo, episodeID: String?) -> TimeInterval? {
        guard playbackScope == .standard, shouldResumeOnOpen(episodeID: episodeID),
              !initialContinueWatchingRestart,
              self.stream == stream, self.stream.localCheckpointFingerprint == stream.localCheckpointFingerprint,
              let target = initialContinueWatchingResume,
              target.isFinite, target > 0 else { return nil }
        return target
    }

    func continueWatchingStartsOver(for stream: StreamInfo, episodeID: String?) -> Bool {
        initialContinueWatchingRestart && playbackScope == .standard && shouldResumeOnOpen(episodeID: episodeID)
            && self.stream == stream && self.stream.localCheckpointFingerprint == stream.localCheckpointFingerprint
    }

    func permitsCheckpointDuringContinueWatchingRestart(episodeID: String?, position: TimeInterval,
                                                        hasPlayed: Bool, authoredEpisodeStart: TimeInterval? = nil) -> Bool {
        guard initialContinueWatchingRestart, playbackScope == .standard,
              shouldResumeOnOpen(episodeID: episodeID) else { return true }
        // The same episode still owns this protection after a link renewal.
        // Do not lose the old usable Resume point on an early exit or retry.
        let minimum = episodeID == nil ? WatchProgressResumePolicy.minimumResumeSeconds
            : WatchProgressResumePolicy.minimumEpisodeResumeSeconds
        let start = authoredEpisodeStart ?? 0
        return hasPlayed && position.isFinite && start.isFinite && start >= 0 && position - start >= minimum
    }

    func downloadedStart(for stream: StreamInfo, episodeID: String?) -> DownloadedStart? {
        guard !isTransportRedactedRestoration, episodeId == episodeID,
              self.stream == stream, self.stream.localCheckpointFingerprint == stream.localCheckpointFingerprint,
              self.stream.sourceInput === stream.sourceInput else { return nil }
        if stream.sourceInput != nil {
            guard playbackScope == .downloadsOnly, playbackScope.admits(stream) else { return nil }
        } else {
            guard stream.streamURL.isFileURL, stream.debridService == "local" else { return nil }
        }
        switch initialDownloadedStart {
        case let .resume(time) where !time.isFinite || time <= 0:
            return .beginning
        case let .offerResume(time, duration, _) where !time.isFinite || !duration.isFinite || time <= 0 || time >= duration:
            return .beginning
        default:
            return initialDownloadedStart
        }
    }

    func downloadedEpisodeChapter(for stream: StreamInfo, episodeID: String?) -> PlayerDownloadedEpisodeChapter? {
        guard playbackScope == .downloadsOnly, let chapter = initialDownloadedEpisodeChapter, chapter.episodeID == episodeID,
              downloadedStart(for: stream, episodeID: episodeID) != nil else { return nil }
        return chapter
    }
}

enum PlayerEpisodeDisplayPolicy {
    static func normalized(_ title: String?) -> String? {
        guard let title else { return nil }
        let clean = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.isEmpty ? nil : clean
    }

    static func label(season: Int?, episode: Int?, title: String? = nil) -> String? {
        guard let season, let episode, (0...9_999).contains(season), (1...100_000).contains(episode) else { return nil }
        let number = "S\(String(format: "%02d", season))E\(String(format: "%02d", episode))"
        return normalized(title).map { "\(number) - \($0)" } ?? number
    }

    static func playbackTitle(seriesTitle: String, episodeDisplayTitle: String?) -> String {
        guard let episode = normalized(episodeDisplayTitle), episode != normalized(seriesTitle) else { return seriesTitle }
        return "\(seriesTitle) · \(episode)"
    }
}
