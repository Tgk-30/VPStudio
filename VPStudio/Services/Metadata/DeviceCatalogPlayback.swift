import Foundation

struct DeviceCatalogDownload: Identifiable, Sendable {
    let task: DownloadTask
    let episode: Episode?

    var id: String { task.id }

    func matches(_ coordinate: EpisodePlaybackCoordinate) -> Bool {
        episode?.seasonNumber == coordinate.season && episode?.episodeNumber == coordinate.episode
    }

    func isSameCopy(as other: Self) -> Bool {
        id == other.id && task.mediaId == other.task.mediaId && task.mediaType == other.task.mediaType
            && task.episodeId == other.task.episodeId && task.fileName == other.task.fileName
            && task.destinationURL == other.task.destinationURL
            && task.expectedPlaybackBytes == other.task.expectedPlaybackBytes
            && episode?.seasonNumber == other.episode?.seasonNumber
            && episode?.episodeNumber == other.episode?.episodeNumber
    }
}

struct DeviceCatalogRequestedChapter: Identifiable, Equatable, Sendable {
    let file: DeviceCatalogDownload
    let coordinate: EpisodePlaybackCoordinate
    let interval: Range<TimeInterval>
    private let pin: NativeMediaFileReader.RepresentationPin

    var id: String { file.id }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.coordinate == rhs.coordinate && lhs.interval == rhs.interval && lhs.pin === rhs.pin
            && lhs.file.isSameCopy(as: rhs.file)
    }

    static func read(from file: DeviceCatalogDownload, for coordinate: EpisodePlaybackCoordinate) async throws -> Self? {
        guard let original = file.episode,
              let originalCoordinate = EpisodePlaybackCoordinate(season: original.seasonNumber, episode: original.episodeNumber),
              originalCoordinate.season == coordinate.season, originalCoordinate != coordinate,
              DownloadWatchCatalog.includesCombinedEpisode(originalCoordinate, in: file.task),
              DownloadWatchCatalog.includesCombinedEpisode(coordinate, in: file.task),
              let url = file.task.destinationURL, let reader = try? NativeMediaFileReader(url: url) else { return nil }
        let pin = reader.representationPin
        guard let interval = try await DownloadPlaybackPolicy.combinedWatchInterval(in: file.task, for: coordinate),
              pin.stillDescribes(url) else { return nil }
        return .init(file: file, coordinate: coordinate, interval: interval, pin: pin)
    }

    func stillDescribes(_ current: DeviceCatalogDownload) -> Bool {
        file.isSameCopy(as: current) && current.task.destinationURL.map(pin.stillDescribes) == true
    }
}

struct DeviceCatalogDownloadLibrary: Sendable {
    let files: [DeviceCatalogDownload]
    let resume: DownloadWatchResume?
    var requestedEpisode: EpisodePlaybackCoordinate? = nil
    var requestedSeason: Int? = nil
    var resumesByID: [String: DownloadWatchResume] = [:]
    var next: DownloadWatchPlayNext? = nil
    var positionsUnavailable = false
    var requestedChapters: [DeviceCatalogRequestedChapter] = []

    var requestedFiles: [DeviceCatalogDownload] {
        guard requestedEpisode != nil || requestedSeason != nil else { return files }
        return files.filter(matchesRequest)
    }

    var otherFiles: [DeviceCatalogDownload] {
        guard requestedEpisode != nil || requestedSeason != nil else { return [] }
        let shownAsChapters = Set(requestedChapters.map(\.id))
        return files.filter { !matchesRequest($0) && !shownAsChapters.contains($0.id) }
    }

    private func matchesRequest(_ file: DeviceCatalogDownload) -> Bool {
        if let requestedEpisode { return file.matches(requestedEpisode) }
        return requestedSeason.map { file.episode?.seasonNumber == $0 } ?? true
    }

    func playIntent(for file: DeviceCatalogDownload) -> DeviceCatalogPlaybackIntent {
        if let saved = resume(for: file) {
            return saved.isCombinedEpisode ? .checkedStartOver(saved) : .startOver
        }
        if positionsUnavailable || ((requestedEpisode != nil || requestedSeason != nil)
            && matchesRequest(file) && resumesByID[file.id] != nil) {
            // An explicit Start Over can open the requested file even if its
            // check failed or its most recent position belongs to another chapter.
            return .startOver
        }
        return .play
    }

    func resume(for file: DeviceCatalogDownload) -> DownloadWatchResume? {
        guard let saved = resumesByID[file.id], DownloadWatchCatalog.isSameCopy(file.task, saved.task) else { return nil }
        if let requestedEpisode, file.matches(requestedEpisode) {
            guard let episode = saved.episode, episode.seasonNumber == requestedEpisode.season,
                  episode.episodeNumber == requestedEpisode.episode else { return nil }
        }
        if let requestedSeason, file.episode?.seasonNumber == requestedSeason,
           saved.episode?.seasonNumber != requestedSeason { return nil }
        return saved
    }
}

/// In-memory browsing context only. Never contains download or playback authority.
struct DeviceCatalogListBookmark: Equatable, Sendable {
    let query: DeviceCatalogQuery
    let titles: [MediaItem]
    let originalTitleMatchIDs: Set<String>
    let next: DeviceCatalogCursor?
    let pageFailed: Bool
    let visibleTitleID: String?
}

struct DeviceCatalogPlaybackBookmark: Equatable {
    let query: DeviceCatalogQuery
    let title: MediaItem
    var list: DeviceCatalogListBookmark? = nil
}

struct DeviceCatalogPlaybackReturn {
    let bookmark: DeviceCatalogPlaybackBookmark
    let sessionID: UUID
    var closingCheckpoint: Task<Void, Never>?
}

enum DeviceCatalogPlaybackIntent: Equatable {
    case play, startOver, resume
    case checkedResume(DownloadWatchResume), checkedStartOver(DownloadWatchResume)
    case openChapter(DeviceCatalogRequestedChapter)

    var isResume: Bool {
        switch self {
        case .resume, .checkedResume: true
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .startOver, .checkedStartOver: "arrow.counterclockwise"
        default: "play.fill"
        }
    }

    var actionTitle: String {
        switch self {
        case .play: "Play"
        case .startOver, .checkedStartOver: "Start Over"
        case .resume, .checkedResume: "Resume"
        case .openChapter: "Play Episode"
        }
    }
}

enum DeviceCatalogPlaybackError: LocalizedError, Equatable {
    case fileUnavailable
    case checkpointUnavailable
    case positionsUnavailable
    case nextUnavailable
    case chapterUnavailable
    case episodeChanged
    case playerBusy
    case route(EmbeddedPlaybackAdmission)

    var errorDescription: String? {
        switch self {
        case .fileUnavailable: "That copy changed or is no longer available. Check your downloads again."
        case .checkpointUnavailable: "The saved position for this copy changed. Check the updated downloads."
        case .positionsUnavailable: "Couldn’t check saved positions. Check again or explicitly start the file over."
        case .nextUnavailable: "The next saved episode changed. Check the updated downloads."
        case .chapterUnavailable: "That chapter changed or can’t be verified. Check the updated downloads."
        case .episodeChanged: "That saved position belongs to another episode. Check the updated downloads."
        case .playerBusy: "Close the current video before opening another."
        case let .route(admission): admission.message
        }
    }
}

/// Read completed, title-scoped files without constructing the transfer manager.
struct DeviceCatalogPlayback: Sendable {
    let database: DatabaseManager
    let directory: URL

    func files(for title: MediaItem, downloadID: String? = nil) async throws -> [DeviceCatalogDownload] {
        let rows = try await database.playableTitleDownloads(mediaID: title.id, type: title.type, directory: directory,
            downloadID: downloadID)
        let episodes = title.type == .series
            ? try await database.cachedEpisodesForSeriesDownloads(mediaID: title.id, episodeIDs: rows.compactMap(\.episodeId))
            : [:]
        try Task.checkCancellation()
        return rows.compactMap { task in
            if title.type == .movie { return DeviceCatalogDownload(task: task, episode: nil) }
            // A stamped file name or an unrelated catalog row cannot prove
            // which episode will receive watch progress.
            guard let saved = PlayerSavedEpisode(download: task, cachedEpisodes: episodes) else { return nil }
            return DeviceCatalogDownload(task: task, episode: saved.episode)
        }.sorted { lhs, rhs in
            if let l = lhs.episode, let r = rhs.episode {
                if l.seasonNumber != r.seasonNumber { return l.seasonNumber < r.seasonNumber }
                if l.episodeNumber != r.episodeNumber { return l.episodeNumber < r.episodeNumber }
            }
            let order = lhs.task.fileName.localizedStandardCompare(rhs.task.fileName)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    func revalidate(_ file: DeviceCatalogDownload, for title: MediaItem) async throws -> DeviceCatalogDownload {
        guard let current = try await files(for: title, downloadID: file.id).first,
              file.isSameCopy(as: current) else { throw DeviceCatalogPlaybackError.fileUnavailable }
        return current
    }
}

extension AppState {
    var canRestoreDeviceCatalog: Bool {
        selectedTab == .search && activePlayerSession == nil && !isPlayerSessionClosing(nil) && !isResettingAllData
    }

    func consumeDeviceCatalogPlaybackReturn() -> DeviceCatalogPlaybackReturn? {
        guard canRestoreDeviceCatalog else { return nil }
        defer { deviceCatalogPlaybackReturn = nil }
        return deviceCatalogPlaybackReturn
    }

    func attachDeviceCatalogClosingCheckpoint(sessionID: UUID?, task: Task<Void, Never>?) {
        guard let sessionID, deviceCatalogPlaybackReturn?.sessionID == sessionID else { return }
        deviceCatalogPlaybackReturn?.closingCheckpoint = task
    }

    func deviceCatalogDownloads(for title: MediaItem,
                                returning route: DeviceCatalogPlaybackReturn? = nil,
                                requestedEpisode: EpisodePlaybackCoordinate? = nil,
                                requestedSeason: Int? = nil) async throws -> DeviceCatalogDownloadLibrary {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        // Reopen the sheet with the browser, but don't put a stale Resume
        // button on its saved title while that player's final write is pending.
        if let route, route.bookmark.title.id == title.id, route.bookmark.title.type == title.type {
            await route.closingCheckpoint?.value
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        }
        let playback = DeviceCatalogPlayback(database: database, directory: managedDownloadsDirectory)
        let files = try await playback.files(for: title)
        let episode = title.type == .series ? requestedEpisode : nil
        let season = title.type == .series && episode == nil ? requestedSeason : nil
        var chapters: [DeviceCatalogRequestedChapter] = []
        if let episode {
            for file in files {
                try Task.checkCancellation()
                guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
                if let chapter = try await DeviceCatalogRequestedChapter.read(from: file, for: episode) {
                    chapters.append(chapter)
                }
            }
        }
        let snapshot = try? await downloadWatchPlaybackSnapshot(in: files.map(\.task))
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let resumes = snapshot?.resumesByID ?? [:]
        let requestedIDs: Set<String>?
        if let episode {
            requestedIDs = Set(files.lazy.filter { $0.matches(episode) }.map(\.id))
        } else if let season {
            requestedIDs = Set(files.lazy.filter { $0.episode?.seasonNumber == season }.map(\.id))
        } else {
            requestedIDs = nil
        }
        let candidates = resumes.values.filter { saved in
            guard let requestedIDs else { return true }
            guard requestedIDs.contains(saved.task.id) else { return false }
            if let episode {
                return saved.episode?.seasonNumber == episode.season && saved.episode?.episodeNumber == episode.episode
            }
            return saved.episode?.seasonNumber == season
        }
        let resume = candidates.sorted {
            if $0.checkpoint.watchedAt != $1.checkpoint.watchedAt { return $0.checkpoint.watchedAt > $1.checkpoint.watchedAt }
            return $0.task.id < $1.task.id
        }.first
        let next = episode == nil && title.type == .series
            ? snapshot?.nextBySeries.values.filter { season == nil || $0.episode.seasonNumber == season }.max {
                ($0.completion.watchedAt, $0.task.id) < ($1.completion.watchedAt, $1.task.id)
            } : nil
        // Do not treat a failed history read as proof there is no progress.
        return .init(files: files, resume: resume, requestedEpisode: episode, requestedSeason: season, resumesByID: resumes,
            next: next, positionsUnavailable: snapshot == nil && !files.isEmpty,
            requestedChapters: chapters.filter { $0.stillDescribes($0.file) })
    }

    func prepareDeviceCatalogPlayback(
        _ file: DeviceCatalogDownload, title: MediaItem, intent: DeviceCatalogPlaybackIntent,
        requestedEpisode: EpisodePlaybackCoordinate? = nil,
        historyCommitFence: ResumeHistoryCommitFence? = nil,
        ownsSelection: () -> Bool = { true }
    ) async throws -> PlayerSessionRequest {
        let generation = dataMutationGeneration
        func validateOwnership() throws {
            try Task.checkCancellation()
            guard !isResettingAllData, generation == dataMutationGeneration, ownsSelection() else {
                throw CancellationError()
            }
            guard activePlayerSession == nil, !isPlayerSessionClosing(nil) else { throw DeviceCatalogPlaybackError.playerBusy }
        }
        try validateOwnership()
        let playback = DeviceCatalogPlayback(database: database, directory: managedDownloadsDirectory)
        let current = try await playback.revalidate(file, for: title)
        let action: DownloadWatchFileAction
        switch intent {
        case .startOver: action = .startOver
        case .play: action = .play
        case .checkedResume(let shown): action = .resume(shown)
        case .checkedStartOver(let shown): action = .startOverEpisode(shown)
        case .openChapter(let shown):
            guard title.type == .series, requestedEpisode == shown.coordinate, shown.stillDescribes(current) else {
                throw DeviceCatalogPlaybackError.chapterUnavailable
            }
            action = .openEpisode(shown.coordinate)
        case .resume:
            guard let resume = try await downloadWatchResume(in: [current.task]) else {
                throw DeviceCatalogPlaybackError.checkpointUnavailable
            }
            action = .resume(resume)
        }
        try validateOwnership()
        let request: PlayerSessionRequest
        do {
            request = try await prepareDownloadWatchPlayback(current.task, action: action, ownsSelection: ownsSelection,
                historyCommitFence: historyCommitFence)
        } catch let error as DownloadWatchPlaybackError {
            throw DeviceCatalogPlaybackError(downloadError: error)
        }
        try validateOwnership()
        if case .openChapter(let shown) = intent {
            guard request.pendingNextEpisodeLookup == shown.coordinate,
                  request.downloadedEpisodeChapter(for: request.stream, episodeID: request.episodeId)?.interval == shown.interval,
                  shown.stillDescribes(current) else { throw DeviceCatalogPlaybackError.chapterUnavailable }
        }
        if let requestedEpisode, current.matches(requestedEpisode), request.pendingNextEpisodeLookup != requestedEpisode {
            throw DeviceCatalogPlaybackError.episodeChanged
        }
        return withDeviceCatalogTitle(title, on: request)
    }

    func prepareDeviceCatalogNext(_ next: DownloadWatchPlayNext, title: MediaItem,
                                  historyCommitFence: ResumeHistoryCommitFence? = nil,
                                  ownsSelection: () -> Bool) async throws -> PlayerSessionRequest {
        let generation = dataMutationGeneration
        func ownsAttempt() -> Bool {
            !Task.isCancelled && ownsSelection() && generation == dataMutationGeneration && !isResettingAllData
        }
        guard ownsAttempt() else { throw CancellationError() }
        guard title.type == .series,
              let matching = try await DeviceCatalogPlayback(database: database, directory: managedDownloadsDirectory)
                .files(for: title, downloadID: next.task.id).first,
              DownloadWatchCatalog.isSameCopy(next.task, matching.task) else { throw DeviceCatalogPlaybackError.nextUnavailable }
        guard ownsAttempt() else { throw CancellationError() }
        do {
            guard try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false),
                  let request = try await prepareDownloadWatchNext(next, ownsSelection: ownsAttempt,
                    historyCommitFence: historyCommitFence) else { throw DeviceCatalogPlaybackError.nextUnavailable }
            guard ownsAttempt() else { throw CancellationError() }
            return withDeviceCatalogTitle(title, on: request)
        } catch let error as DownloadWatchPlaybackError {
            throw DeviceCatalogPlaybackError(downloadError: error)
        }
    }

    private func withDeviceCatalogTitle(_ title: MediaItem, on request: PlayerSessionRequest) -> PlayerSessionRequest {
        var decorated = request
        decorated.mediaTitle = title.title
        decorated.posterPath = title.posterPath ?? request.posterPath
        decorated.backdropPath = title.backdropPath
        decorated.tmdbId = title.tmdbId
        decorated.imdbId = request.imdbId ?? IMDbIdentifierPolicy.appScopedID(in: title.id)
        decorated.mediaDetails = PlayerMediaDetails(media: title, preview: .init(id: title.id, type: title.type,
            title: title.title, year: title.year, posterPath: title.posterPath, backdropPath: title.backdropPath,
            imdbRating: title.imdbRating, tmdbId: title.tmdbId))
        return decorated
    }
}

private extension DeviceCatalogPlaybackError {
    init(downloadError: DownloadWatchPlaybackError) {
        switch downloadError {
        case .copyChanged: self = .fileUnavailable
        case .episodeChapterUnavailable: self = .chapterUnavailable
        case .checkpointChanged: self = .checkpointUnavailable
        case .checkpointUnavailable: self = .positionsUnavailable
        case .playerBusy: self = .playerBusy
        case .route(let admission): self = .route(admission)
        }
    }
}
