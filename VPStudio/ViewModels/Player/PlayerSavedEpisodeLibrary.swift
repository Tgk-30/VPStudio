import Foundation

enum PlayerEpisodeWorkspace: String, CaseIterable, Identifiable {
    case catalog = "All Episodes"
    case downloads = "On This Device"

    var id: Self { self }

    static func initial(for stream: StreamInfo) -> Self {
        stream.streamURL.isFileURL && stream.debridService == "local" ? .downloads : .catalog
    }
}

/// Keep only the identity needed by the Downloads shelf, not a delivery URL.
enum PlayerSavedEpisodeSource: Equatable {
    case streaming
    case managedDownload(String)
    case unverified

    init(_ stream: StreamInfo) {
        if !stream.streamURL.isFileURL {
            self = .streaming
        } else if let fingerprint = stream.localCheckpointFingerprint {
            self = .managedDownload(fingerprint)
        } else {
            self = .unverified
        }
    }
}

enum PlayerSavedEpisodeEdition: Equatable {
    case otherEpisode
    case playingCut
    case playingEpisodeUnverified
    case alternateCut

    init(isPlayingEpisode: Bool, fingerprint: String?, source: PlayerSavedEpisodeSource) {
        guard isPlayingEpisode else { self = .otherEpisode; return }
        guard let fingerprint else { self = .playingEpisodeUnverified; return }
        switch source {
        case .managedDownload(let playing):
            self = playing == fingerprint ? .playingCut : .alternateCut
        case .streaming:
            self = .alternateCut
        case .unverified:
            self = .playingEpisodeUnverified
        }
    }

    var canSelect: Bool { self == .otherEpisode || self == .alternateCut }

    /// Recheck against the live source after opening the exact managed file.
    /// Two database identities must not reopen the same resolved file.
    static func allowsSwitch(to candidate: StreamInfo, from current: StreamInfo, isPlayingEpisode: Bool) -> Bool {
        if candidate.streamURL.isFileURL, current.streamURL.isFileURL,
           candidate.streamURL.standardizedFileURL == current.streamURL.standardizedFileURL { return false }
        return !candidate.matchesPlaybackRequest(current)
            && Self(isPlayingEpisode: isPlayingEpisode, fingerprint: candidate.localCheckpointFingerprint,
                    source: .init(current)).canSelect
    }
}

struct PlayerSavedEpisode: Sendable, Identifiable, Equatable {
    let id: String
    let episode: Episode
    let fileName: String
    let bytes: Int64?
    let downloadedCopyFingerprint: String?
    private let recordedRelease: DownloadPlaybackPolicy.RecordedRelease?

    init?(download: DownloadTask, cachedEpisodes: [String: Episode] = [:]) {
        guard download.status == .completed, download.mediaType == MediaType.series.rawValue,
              let episodeID = download.episodeId, !episodeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let exactKey = IMDbIdentifierPolicy.canonicalEpisodeID(from: episodeID)
            ?? episodeID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cached = cachedEpisodes[exactKey]
        let parsed = EpisodePlaybackCoordinate(episodeID: episodeID)
        let catalog = cached.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
        // Task coordinates can contradict a proven episode, not establish
        // one. This row will become the active episode in the live session.
        guard let coordinate = parsed ?? catalog, parsed == nil || catalog == nil || parsed == catalog,
              download.seasonNumber.map({ $0 == coordinate.season }) ?? true,
              download.episodeNumber.map({ $0 == coordinate.episode }) ?? true else { return nil }
        id = download.id
        episode = Episode(id: episodeID, mediaId: download.mediaId, seasonNumber: coordinate.season,
            episodeNumber: coordinate.episode,
            title: PlayerMetadataTextPolicy.text(cached?.title ?? download.episodeTitle, limit: 180),
            overview: cached?.overview, stillPath: cached?.stillPath, runtime: cached?.runtime)
        fileName = download.fileName
        bytes = download.expectedPlaybackBytes
        downloadedCopyFingerprint = DownloadPlaybackPolicy.fingerprint(for: download)
        recordedRelease = .init(download.recoveryContext)
    }

    /// Only apply a known checkpoint to its release. Other explicitly
    /// selected copies remain playable, but start from the beginning.
    func playbackHistory(_ history: WatchHistory?, mediaID: String) -> WatchHistory? {
        guard let history, !history.isCompleted else { return history }
        if let saved = history.downloadedCopyFingerprint {
            return saved == downloadedCopyFingerprint ? history : nil
        }
        if history.savedDirectPlaybackContext != nil { return nil }
        // The caller reads history by the proven episode aliases in this
        // series. This proof isn't used to merge identities from download rows.
        let context = history.savedPlaybackContext(type: .series, mediaIDs: [mediaID, history.mediaId, episode.mediaId],
                                                  cachedEpisode: episode)
        guard history.recoveryContextJSON == nil || context != nil else { return nil }
        if let savedName = context?.resolvedFileName, savedName != fileName { return nil }
        if let savedSize = context?.resolvedFileSizeBytes, savedSize != bytes { return nil }
        if let recordedRelease, let savedRelease = DownloadPlaybackPolicy.RecordedRelease(context),
           recordedRelease != savedRelease { return nil }
        return history
    }
}

struct PlayerSavedEpisodeLibrary: Sendable {
    struct SeasonGroup: Identifiable, Sendable {
        let id: Int
        let files: [PlayerSavedEpisode]

        var title: String { id == 0 ? "Specials" : "Season \(id)" }
    }

    struct PreviousEpisodeGroup: Equatable, Sendable {
        let coordinate: EpisodePlaybackCoordinate
        let fileIDs: [String]

        var shortLabel: String { String(format: "S%02dE%02d", coordinate.season, coordinate.episode) }
    }

    struct NextEpisodeGroup: Equatable, Sendable {
        let coordinate: EpisodePlaybackCoordinate
        let title: String?
        let fileIDs: [String]

        var shortLabel: String { String(format: "S%02dE%02d", coordinate.season, coordinate.episode) }
    }

    let seasons: [SeasonGroup]
    let history: [String: WatchHistory]?
    let unplacedCount: Int

    init(files: [PlayerSavedEpisode], history: [String: WatchHistory]?, unplacedCount: Int = 0) {
        seasons = Dictionary(grouping: files, by: \.episode.seasonNumber).map { number, files in
            SeasonGroup(id: number, files: files.sorted {
                if $0.episode.episodeNumber != $1.episode.episodeNumber {
                    return $0.episode.episodeNumber < $1.episode.episodeNumber
                }
                if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
                return $0.id < $1.id
            })
        }.sorted { $0.id < $1.id }
        self.history = history
        self.unplacedCount = unplacedCount
    }

    private init(seasons: [SeasonGroup], history: [String: WatchHistory]?, unplacedCount: Int) {
        self.seasons = seasons
        self.history = history
        self.unplacedCount = unplacedCount
    }

    func replacingHistory(_ history: [String: WatchHistory]?) -> Self {
        .init(seasons: seasons, history: history, unplacedCount: unplacedCount)
    }

    /// Refine the already verified inventory, not the database or catalog.
    /// Keep every matching cut and its original download identity.
    func matchingSeasons(_ query: PlayerEpisodeFindQuery) -> [SeasonGroup] {
        guard query.isActive else { return seasons }
        return seasons.compactMap { season in
            let files = season.files.filter { query.includes($0.episode) }
            return files.isEmpty ? nil : SeasonGroup(id: season.id, files: files)
        }
    }

    func previousEpisode(from playing: EpisodePlaybackCoordinate?) -> PreviousEpisodeGroup? {
        // An offline file inventory cannot prove a previous season's finale.
        // Nor is the last earlier download proof of a consecutive episode.
        guard let playing, playing.episode > 1,
              let coordinate = EpisodePlaybackCoordinate(season: playing.season, episode: playing.episode - 1),
              let season = seasons.first(where: { $0.id == coordinate.season }) else { return nil }
        let fileIDs = season.files.filter { $0.episode.episodeNumber == coordinate.episode }.map(\.id)
        guard !fileIDs.isEmpty else { return nil }
        return PreviousEpisodeGroup(coordinate: coordinate, fileIDs: fileIDs)
    }

    func nextEpisode(from playing: EpisodePlaybackCoordinate?, playingID: String?,
                     verifiedNext: PlayerSessionRequest.NextEpisodeCandidate?) -> NextEpisodeGroup? {
        guard let playing, playing.season > 0 else { return nil }
        func group(at coordinate: EpisodePlaybackCoordinate, matchingID: String? = nil) -> NextEpisodeGroup? {
            let files = seasons.first { $0.id == coordinate.season }?.files.filter {
                $0.episode.episodeNumber == coordinate.episode
            } ?? []
            guard !files.isEmpty,
                  matchingID.map({ expected in files.contains { Self.episodeIdentity($0.episode.id) == expected } }) ?? true
            else { return nil }
            return .init(coordinate: coordinate, title: files.compactMap(\.episode.title).first, fileIDs: files.map(\.id))
        }
        if playing.episode < 10_000,
           let adjacent = EpisodePlaybackCoordinate(season: playing.season, episode: playing.episode + 1),
           let local = group(at: adjacent) { return local }

        // A saved premiere is not proof that the playing season is over.
        // Reuse the existing offline successor proof, scoped to the exact
        // playing episode. Never skip over a missing episode or premiere.
        guard playing.season < 999, let proof = verifiedNext?.retainedSeasonBoundary,
              let next = verifiedNext, next.hasLocalDownload, let playingID,
              proof.predecessor == playing, Self.episodeIdentity(proof.predecessorID) == Self.episodeIdentity(playingID),
              next.seasonNumber == playing.season + 1, next.episodeNumber == 1,
              let opener = EpisodePlaybackCoordinate(season: next.seasonNumber, episode: 1),
              !(seasons.first { $0.id == playing.season }?.files.contains {
                  $0.episode.episodeNumber > playing.episode
              } ?? false) else { return nil }
        return group(at: opener, matchingID: Self.episodeIdentity(next.episodeId))
    }

    private static func episodeIdentity(_ id: String) -> String {
        IMDbIdentifierPolicy.canonicalEpisodeID(from: id) ?? id.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matchingEpisodeCount(in seasons: [SeasonGroup]) -> Int {
        seasons.reduce(0) { $0 + Set($1.files.map(\.episode.episodeNumber)).count }
    }
}

/// A guide jump reveals rows. It never authorizes opening one of their files.
struct PlayerSavedEpisodeShelfNavigation {
    enum Anchor: Hashable {
        case file(String)
        case previous(EpisodePlaybackCoordinate)
        case next(EpisodePlaybackCoordinate)
    }

    enum Target: Equatable {
        case playing(String)
        case previous(PlayerSavedEpisodeLibrary.PreviousEpisodeGroup)
        case next(PlayerSavedEpisodeLibrary.NextEpisodeGroup)

        var anchor: Anchor {
            switch self {
            case .playing(let id): .file(id)
            case .previous(let group): .previous(group.coordinate)
            case .next(let group): .next(group.coordinate)
            }
        }
    }

    struct Targets: Equatable {
        let playing: String?
        let previous: PlayerSavedEpisodeLibrary.PreviousEpisodeGroup?
        var next: PlayerSavedEpisodeLibrary.NextEpisodeGroup? = nil

        func accepts(_ target: Target) -> Bool {
            switch target {
            case .playing(let id): playing == id
            case .previous(let group): previous == group
            case .next(let group): next == group
            }
        }
    }

    struct Command: Equatable {
        let id = UUID()
        let target: Target
    }

    private var pending: Command?
    private(set) var revealedPrevious: PlayerSavedEpisodeLibrary.PreviousEpisodeGroup?
    private(set) var revealedNext: PlayerSavedEpisodeLibrary.NextEpisodeGroup?

    mutating func reveal(_ target: Target, in targets: Targets) {
        guard targets.accepts(target) else { return }
        if case .previous(let group) = target { revealedPrevious = group }
        if case .next(let group) = target { revealedNext = group }
        pending = Command(target: target)
    }

    func command(in targets: Targets) -> Command? {
        guard let pending, targets.accepts(pending.target) else { return nil }
        return pending
    }

    mutating func retireUnavailable(in targets: Targets) {
        if let pending, !targets.accepts(pending.target) { cancel() }
        if let revealedPrevious, targets.previous != revealedPrevious { self.revealedPrevious = nil }
        if let revealedNext, targets.next != revealedNext { self.revealedNext = nil }
    }

    mutating func cancel() { pending = nil }

    mutating func consume(_ command: Command) -> Bool {
        guard pending == command else { return false }
        cancel()
        return true
    }
}

@MainActor @Observable
final class PlayerSavedEpisodesModel {
    struct Scope: Equatable {
        let mediaID: String
        let coordinate: EpisodePlaybackCoordinate?
        let dataGeneration: UInt64
        let includesProgress: Bool

        func sharesFiles(with other: Self) -> Bool {
            mediaID == other.mediaID && coordinate == other.coordinate && dataGeneration == other.dataGeneration
        }
    }

    enum Progress: Equatable { case checking, confirmed, unavailable }

    struct Content {
        let library: PlayerSavedEpisodeLibrary
        let progress: Progress

        func displayedHistory(for file: PlayerSavedEpisode, mediaID: String) -> WatchHistory? {
            file.playbackHistory(library.history?[file.episode.id], mediaID: mediaID)
        }

        func resumableHistory(for file: PlayerSavedEpisode, mediaID: String) -> WatchHistory? {
            guard progress == .confirmed, let history = displayedHistory(for: file, mediaID: mediaID),
                  WatchProgressResumePolicy.resumeTime(for: history) != nil else { return nil }
            return history
        }
    }

    private var activeScope: Scope?
    private var visible: Content?
    private var filesUnavailable = false
    @ObservationIgnored private var requestID: UUID?

    func content(for scope: Scope) -> Content? {
        guard let activeScope, activeScope.sharesFiles(with: scope), let visible else { return nil }
        // Never expose an earlier mode's positions before the new task runs.
        if activeScope.includesProgress != scope.includesProgress {
            return Content(library: visible.library.replacingHistory([:]),
                           progress: scope.includesProgress ? .checking : .confirmed)
        }
        return visible
    }

    func didFail(for scope: Scope) -> Bool { activeScope == scope && filesUnavailable }

    func invalidateIfScopeChanged(to scope: Scope) {
        guard activeScope != scope else { return }
        cancel()
        visible = content(for: scope)
        activeScope = scope
        filesUnavailable = false
    }

    func cancel() { requestID = nil }

    func load(for scope: Scope, read: (_ publishFiles: (PlayerSavedEpisodeLibrary) -> Void) async throws -> PlayerSavedEpisodeLibrary)
    async -> Content? {
        guard !Task.isCancelled else { return nil }
        invalidateIfScopeChanged(to: scope)
        let id = UUID()
        requestID = id
        filesUnavailable = false
        func ownsRead() -> Bool { requestID == id && !Task.isCancelled }
        let priorHistory = scope.includesProgress ? visible?.library.history : nil
        func checking(_ files: PlayerSavedEpisodeLibrary) -> Content {
            Content(library: files.replacingHistory(priorHistory ?? [:]),
                    progress: scope.includesProgress && !files.seasons.isEmpty ? .checking : .confirmed)
        }
        if let visible { self.visible = checking(visible.library) }
        do {
            let result = try await read { files in
                guard ownsRead() else { return }
                visible = checking(files)
            }
            guard ownsRead() else { return nil }
            let current = Content(library: scope.includesProgress ? result.replacingHistory(result.history ?? priorHistory)
                                        : result.replacingHistory([:]),
                                  progress: scope.includesProgress && result.history == nil ? .unavailable : .confirmed)
            visible = current
            return current
        } catch is CancellationError {
            return nil
        } catch {
            guard ownsRead() else { return nil }
            visible = nil
            filesUnavailable = true
            return nil
        }
    }
}

enum PlayerSavedEpisodeError: LocalizedError {
    case fileUnavailable
    case fileUnavailableInDownloadsOnly
    case checkpointCopyUnavailable
    case currentVersion

    var errorDescription: String? {
        switch self {
        case .fileUnavailable:
            "That episode file is no longer available. Refresh Downloads or switch to All Episodes to look for a stream."
        case .fileUnavailableInDownloadsOnly:
            "That episode isn’t available on this device. Choose another download to keep watching."
        case .checkpointCopyUnavailable:
            "This saved position belongs to a different download or has changed. Choose Start Over or refresh Downloads."
        case .currentVersion:
            "This file is already playing, or it can’t be distinguished from the version playing now."
        }
    }
}
