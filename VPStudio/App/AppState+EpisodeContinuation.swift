import Foundation

extension AppState {
    func playerEpisodeCatalog(mediaId: String, imdbId: String?, tmdbId: Int?, title: String?, year: Int? = nil) async throws -> PlayerEpisodeCatalog {
        let configuration = try await settingsManager.getMetadataProviderConfiguration()
        guard configuration.isConfigured,
              let lookupID = Self.metadataEpisodeLookupID(
                mediaId: mediaId, previewId: imdbId, mediaTitle: title, mediaYear: year, tmdbId: tmdbId,
                allowsTMDbIdentifier: configuration.hasTMDb
              ) else { throw PlayerEpisodeContinuationError.metadataUnavailable }
        let metadata = createMetadataService(configuration: configuration)
        var aliases: Set<String> = [mediaId, lookupID]
        if let imdb = IMDbIdentifierPolicy.appScopedID(in: mediaId) ?? IMDbIdentifierPolicy.appScopedID(in: imdbId) {
            aliases.formUnion([imdb, "imdb-\(imdb)", "omdb-\(imdb)", "series-imdb-\(imdb)"])
            if let canonical = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdb, type: .series) { aliases.insert(canonical) }
        }
        if let tmdb = tmdbId ?? MetadataProviderIdentifierPolicy.tmdbID(from: mediaId), tmdb > 0 {
            aliases.formUnion(["series-tmdb-\(tmdb)", "tmdb-\(tmdb)"])
        }
        return PlayerEpisodeCatalog(
            episodes: { try await metadata.getEpisodes(id: lookupID, type: .series, season: $0) },
            seasons: { try await metadata.getSeasons(id: lookupID, type: .series) },
            seriesAliases: aliases
        )
    }

    func playerCatalogEpisodePlaybackStates(mediaID: String, episodes: [Episode]) async throws -> [String: WatchHistory] {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        let episodeIDs = episodes.map(\.id)
        try await playbackCheckpointQueue.settleSubmittedEpisodeWrites(mediaID: mediaID, episodeIDs: episodeIDs,
            catalogEpisodes: episodes, in: database)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let history = try await database.fetchEpisodePlaybackStates(mediaId: mediaID, episodeIDs: episodeIDs, catalogEpisodes: episodes)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        return history
    }

    func playerSavedEpisodes(mediaID: String, includesProgress: Bool,
                             coordinate: EpisodePlaybackCoordinate? = nil,
                             onFilesReady: (PlayerSavedEpisodeLibrary) -> Void = { _ in }) async throws -> PlayerSavedEpisodeLibrary {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        let rows = try await database.playableSeriesDownloads(mediaID: mediaID, directory: managedDownloadsDirectory,
                                                              coordinate: coordinate)
        let cache = try await database.cachedEpisodesForSeriesDownloads(mediaID: mediaID,
            episodeIDs: rows.compactMap(\.episodeId))
        let files = rows.compactMap { PlayerSavedEpisode(download: $0, cachedEpisodes: cache) }.filter {
            coordinate == nil || ($0.episode.seasonNumber == coordinate?.season
                && $0.episode.episodeNumber == coordinate?.episode)
        }
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let inventory = PlayerSavedEpisodeLibrary(files: files, history: [:], unplacedCount: rows.count - files.count)
        onFilesReady(inventory)
        guard includesProgress, !files.isEmpty else { return inventory }
        let history = try? await playerCatalogEpisodePlaybackStates(mediaID: mediaID, episodes: files.map(\.episode))
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let visibleHistory = history?.filter { _, row in
            coordinate == nil || row.isCompleted || row.downloadedCopyFingerprint != nil
        }
        return inventory.replacingHistory(visibleHistory)
    }

    func openPlayerSavedEpisode(_ selection: PlayerSavedEpisode, mediaID: String,
                                resuming shown: WatchHistory? = nil,
                                presentation: PlayerEpisodeContinuationPresentation = .windowed) async throws -> PlayerSavedEpisodePlayback {
        guard presentation != .transitioning else { throw CancellationError() }
        let generation = dataMutationGeneration
        let stream = try await openPlayerSavedEpisode(.init(selection), mediaID: mediaID, episodeID: selection.episode.id,
            season: selection.episode.seasonNumber, episode: selection.episode.episodeNumber)
        let admitted = try await validateContinuationRoute(stream, generation: generation, isDownloaded: true,
            presentation: presentation)
        if let shown {
            let latest = try await PlaybackResumeCheckpointLookup.history(in: database, mediaID: mediaID,
                episodeID: selection.episode.id, catalogEpisode: selection.episode, afterSubmittedWrites: playbackCheckpointQueue)
            guard let time = WatchProgressResumePolicy.resumeTime(for: shown), time > 0,
                  selection.playbackHistory(shown, mediaID: mediaID) == shown,
                  latest == shown, shown.matchesPlaybackCopy(admitted),
                  try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false) else {
                throw PlayerSavedEpisodeError.checkpointCopyUnavailable
            }
            // A retained row can predate corrected release evidence on disk.
            // Reopen the same managed copy before returning an online bookmark.
            if shown.downloadedCopyFingerprint == nil, shown.recoveryContextJSON != nil {
                let verified = try await openPlayerSavedEpisode(.init(selection), mediaID: mediaID,
                    episodeID: selection.episode.id, season: selection.episode.seasonNumber,
                    episode: selection.episode.episodeNumber, validatingResume: shown)
                guard verified.streamURL == admitted.streamURL else { throw PlayerSavedEpisodeError.checkpointCopyUnavailable }
            }
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
            return PlayerSavedEpisodePlayback(stream: admitted, resume: PlayerEpisodeResumeHandoff(
                episodeID: selection.episode.id, stream: admitted, time: time))
        }
        return PlayerSavedEpisodePlayback(stream: admitted, resume: nil)
    }

    func playerSessionForDownload(_ task: DownloadTask) async throws -> PlayerSessionRequest? {
        guard task.mediaType == MediaType.series.rawValue, let episodeID = task.episodeId else {
            return DownloadPlaybackPolicy.sessionRequest(for: task)
        }
        let generation = dataMutationGeneration
        let cache = try? await database.cachedEpisodesForSeriesDownloads(mediaID: task.mediaId, episodeIDs: [episodeID])
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        return DownloadPlaybackPolicy.sessionRequest(for: task, cachedEpisodes: cache ?? [:])
    }

    func playerSavedMovieVersions(mediaID: String, current: StreamInfo,
                                  ownsSelection: () -> Bool = { true }) async throws -> [PlayerSavedMovieVersion] {
        let generation = dataMutationGeneration
        guard !Task.isCancelled, ownsSelection(), !isResettingAllData,
              current.managedDownloadID != nil, PlaybackSessionScope.downloadsOnly.admits(current)
        else { throw CancellationError() }
        let rows = try await database.playableTitleDownloads(mediaID: mediaID, type: .movie, directory: managedDownloadsDirectory)
        guard !Task.isCancelled, ownsSelection(), generation == dataMutationGeneration, !isResettingAllData
        else { throw CancellationError() }
        return rows.compactMap { PlayerSavedMovieVersion($0, excluding: current) }.sorted {
            ($0.task.fileName, $0.id) < ($1.task.fileName, $1.id)
        }
    }

    func confirmPlayerSavedMovieVersion(_ version: PlayerSavedMovieVersion, mediaID: String,
                                        mode: PlayerPlaybackMode, requiresAppleExpanded: Bool,
                                        ownsSelection: () -> Bool) async throws {
        try await confirmPlayerSavedMovieVersion(version, mediaID: mediaID, mode: mode,
            requiresAppleExpanded: requiresAppleExpanded, retainsExpandedPlayer: false, ownsSelection: ownsSelection)
    }

    /// An existing Expanded presentation already owns AVPlayer. The saved
    /// engine applies to the next new session, not this in-place source change.
    func replaceExpandedSavedMovieVersion<Resource>(_ version: PlayerSavedMovieVersion, mediaID: String,
        ownsSelection: () -> Bool, prepare: (TimeInterval) async throws -> Resource,
        commit: (Resource) throws -> Void, discard: (Resource) async -> Void) async throws {
        let generation = dataMutationGeneration
        func ownsAttempt() -> Bool {
            !Task.isCancelled && ownsSelection() && generation == dataMutationGeneration && !isResettingAllData
        }
        try await confirmPlayerSavedMovieVersion(version, mediaID: mediaID, mode: .apple,
            requiresAppleExpanded: true, retainsExpandedPlayer: true, ownsSelection: ownsAttempt)
        try await NativeExpandedSourcePreparation.replace(ownsSelection: ownsAttempt, prepare: {
            // This is another cut of the movie, not a retry or a continuation.
            try await prepare(0)
        }, revalidate: { _ in
            try await revalidatePlayerSavedMovieVersion(version, mediaID: mediaID, ownsSelection: ownsAttempt)
        }, commit: commit, discard: discard)
    }

    private func confirmPlayerSavedMovieVersion(_ version: PlayerSavedMovieVersion, mediaID: String,
        mode: PlayerPlaybackMode, requiresAppleExpanded: Bool, retainsExpandedPlayer: Bool,
        ownsSelection: () -> Bool) async throws {
        let generation = dataMutationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && ownsSelection() && generation == dataMutationGeneration && !isResettingAllData
        }
        try await revalidatePlayerSavedMovieVersion(version, mediaID: mediaID, ownsSelection: isCurrent)
        guard !requiresAppleExpanded || mode == .apple && PlayerEngineSelector().admitsAppleExpanded(version.stream)
        else { throw PlayerEpisodeContinuationError.sourceUnavailableInExpandedView }
        let result = await EmbeddedPlaybackAdmission.confirm(stream: version.stream, ownsLaunch: isCurrent, requiredMode: mode,
            fallback: requiresAppleExpanded || retainsExpandedPlayer ? .disabled : .saved()) {
            if retainsExpandedPlayer { return .apple }
            return PlayerPlaybackMode.resolved(try await self.settingsManager.getString(key: SettingsKeys.playerPlaybackMode))
        }
        guard isCurrent() else { throw CancellationError() }
        guard result != .superseded else { throw PlayerSavedMovieVersion.Failure.engineChanged }
        guard result == .allowed else { throw PlayerSavedMovieVersion.Failure.notPlayable(result) }
        if !retainsExpandedPlayer {
            let currentMode: PlayerPlaybackMode
            do {
                currentMode = try await PlayerPlaybackSettingsRead.value {
                    PlayerPlaybackMode.resolved(try await self.settingsManager.getString(key: SettingsKeys.playerPlaybackMode))
                }
            } catch {
                guard isCurrent() else { throw CancellationError() }
                throw PlayerSavedMovieVersion.Failure.notPlayable(.settingsUnavailable)
            }
            guard isCurrent() else { throw CancellationError() }
            guard currentMode == mode else { throw PlayerSavedMovieVersion.Failure.engineChanged }
        }
        try await revalidatePlayerSavedMovieVersion(version, mediaID: mediaID, ownsSelection: isCurrent)
    }

    private func revalidatePlayerSavedMovieVersion(_ version: PlayerSavedMovieVersion, mediaID: String,
        ownsSelection: () -> Bool) async throws {
        guard !Task.isCancelled, ownsSelection() else { throw CancellationError() }
        let rows = try await database.playableTitleDownloads(mediaID: mediaID, type: .movie,
            directory: managedDownloadsDirectory, downloadID: version.id)
        guard !Task.isCancelled, ownsSelection() else { throw CancellationError() }
        guard let task = rows.first, version.stillDescribes(task) else { throw PlayerSavedMovieVersion.Failure.copyChanged }
    }

    /// Build the shelf from the ready library, not an arbitrary window of
    /// global History. All queries and file checks stay on-device.
    func downloadWatchResume(in tasks: [DownloadTask]) async throws -> DownloadWatchResume? {
        let snapshot = try await downloadWatchSelection(in: tasks, includesNext: false, includesFileResumes: false)
        guard case .resume(let item)? = snapshot.suggestion else { return nil }
        return item
    }

    func downloadWatchSuggestion(in tasks: [DownloadTask]) async throws -> DownloadWatchSuggestion? {
        try await downloadWatchSelection(in: tasks, includesNext: true, includesFileResumes: false).suggestion
    }

    func downloadWatchPlaybackSnapshot(in tasks: [DownloadTask]) async throws -> DownloadWatchPlaybackSnapshot {
        try await downloadWatchSelection(in: tasks, includesNext: true, includesFileResumes: true)
    }

    private func downloadWatchSelection(in tasks: [DownloadTask], includesNext: Bool,
                                        includesFileResumes: Bool) async throws -> DownloadWatchPlaybackSnapshot {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData,
              try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false) else { return .init() }
        struct Candidate {
            enum Selection {
                case resume(DownloadTask, MediaType, Episode?, TimeInterval)
                case playNext(mediaID: String, episode: Episode)
            }
            let history: WatchHistory
            let selection: Selection

            var sortID: String {
                switch selection {
                case .resume(let task, _, _, _): task.id
                case .playNext(let mediaID, _): mediaID
                }
            }
        }
        struct ResumeLookup: Hashable {
            let mediaID: String
            let episodeID: String?
            let checkpointID: String
        }
        let ready = tasks.filter(DownloadWatchCatalog.isReady)
        let readyByID = Dictionary(ready.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var candidates: [Candidate] = []
        let byTitle = Dictionary(grouping: ready, by: \.mediaId)
        for (mediaID, tasks) in byTitle {
            try Task.checkCancellation()
            let seriesTasks = tasks.filter { $0.mediaType == MediaType.series.rawValue }
            if includesNext, !seriesTasks.isEmpty, let target = try await database.fetchDownloadedPlayNextTarget(mediaID: mediaID) {
                candidates.append(Candidate(history: target.history, selection: .playNext(mediaID: mediaID, episode: target.episode)))
            }
            let ids = seriesTasks.compactMap(\.episodeId)
            let cache = try await database.cachedEpisodesForSeriesDownloads(mediaID: mediaID, episodeIDs: ids)
            let verified = seriesTasks.compactMap { PlayerSavedEpisode(download: $0, cachedEpisodes: cache) }
            let episodes = Dictionary(verified.map { ($0.id, $0.episode) }, uniquingKeysWith: { first, _ in first })
            let histories = try await database.fetchEpisodePlaybackStates(mediaId: mediaID,
                episodeIDs: verified.map(\.episode.id))
            let bundles = Set(verified.compactMap { file -> String? in
                guard EpisodeTokenMatcher.combinedEpisodePlacement(in: file.fileName,
                    for: .init(season: file.episode.seasonNumber, episode: file.episode.episodeNumber)) != nil
                else { return nil }
                return file.downloadedCopyFingerprint
            })
            let sameFile = try await database.latestDownloadedEpisodeActivity(mediaID: mediaID, fingerprints: bundles)
            let cachedShared = try await database.cachedEpisodesForWatchHistory(Array(sameFile.values), includeCoordinateIDs: true)
            let scopedShared = sameFile.compactMapValues { history -> Episode? in
                guard let id = history.episodeId else { return nil }
                if let episode = cachedShared[history.id] { return episode }
                guard let coordinate = EpisodePlaybackCoordinate(episodeID: id) else { return nil }
                return Episode(id: id, mediaId: history.mediaId, seasonNumber: coordinate.season, episodeNumber: coordinate.episode)
            }
            let sharedCurrent = try await database.fetchEpisodePlaybackStates(mediaId: mediaID,
                episodeIDs: scopedShared.values.map(\.id), catalogEpisodes: Array(scopedShared.values))
            let movie = tasks.contains { $0.mediaType == MediaType.movie.rawValue && $0.episodeId == nil }
                ? try await database.fetchMoviePlaybackCheckpoint(mediaID: mediaID) : nil
            for task in tasks {
                guard let type = MediaType(rawValue: task.mediaType) else { continue }
                let episode = episodes[task.id]
                let history = type == .series
                    ? episode.flatMap { histories[$0.id] } : (task.episodeId == nil ? movie : nil)
                if !sameFile.isEmpty, let episode, let key = DownloadPlaybackPolicy.fingerprint(for: task),
                   let shared = sameFile[key], let later = scopedShared[key],
                   later.seasonNumber == episode.seasonNumber, later.episodeNumber != episode.episodeNumber,
                   EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                       for: .init(season: later.seasonNumber, episode: later.episodeNumber)) != nil,
                   history.map({ ($0.watchedAt, $0.id) <= (shared.watchedAt, shared.id) }) ?? true {
                    if sharedCurrent[later.id] == shared, let time = WatchProgressResumePolicy.resumeTime(for: shared) {
                        candidates.append(Candidate(history: shared, selection: .resume(task, type, later, time)))
                    }
                    // A newer completion or a superseded shared position
                    // is not permission to Resume the earlier episode.
                    continue
                }
                guard let history, let time = WatchProgressResumePolicy.resumeTime(for: history),
                      time > 0 else { continue }
                candidates.append(Candidate(history: history, selection: .resume(task, type, episode, time)))
            }
        }
        var snapshot = DownloadWatchPlaybackSnapshot()
        var settledSeries: Set<String> = []
        var copiesByCheckpoint: [ResumeLookup: DownloadTask?] = [:]
        for candidate in candidates.sorted(by: {
            if $0.history.watchedAt != $1.history.watchedAt { return $0.history.watchedAt > $1.history.watchedAt }
            return $0.sortID < $1.sortID
        }) {
            try Task.checkCancellation()
            let history = candidate.history
            let suggestion: DownloadWatchSuggestion
            switch candidate.selection {
            case .playNext(let mediaID, let episode):
                guard snapshot.suggestion == nil || (includesFileResumes && !settledSeries.contains(mediaID)),
                      let item = try await downloadedWatchNext(mediaID: mediaID, completion: history, episode: episode),
                      readyByID[item.task.id] == item.task else { continue }
                suggestion = .playNext(item)
                if includesFileResumes, settledSeries.insert(item.task.mediaId).inserted {
                    snapshot.nextBySeries[item.task.mediaId] = item
                }
            case .resume(let task, let type, let episode, let time):
                let fingerprint = history.downloadedCopyFingerprint
                guard fingerprint != nil || history.savedDirectPlaybackContext == nil else { continue }
                let context = fingerprint == nil ? history.savedPlaybackContext(type: type,
                    mediaIDs: [task.mediaId, history.mediaId], cachedEpisode: episode) : nil
                guard fingerprint != nil || history.recoveryContextJSON == nil || context != nil else { continue }
                let episodeID = episode?.id ?? task.episodeId
                let lookup = ResumeLookup(mediaID: task.mediaId, episodeID: episodeID, checkpointID: history.id)
                let readyCopy: DownloadTask?
                if let checked = copiesByCheckpoint[lookup] {
                    readyCopy = checked
                } else if let episode, episode.id != task.episodeId {
                    if let bookmark = DownloadPlaybackPolicy.CombinedEpisodeResume(history, fingerprint: fingerprint) {
                        readyCopy = try await database.combinedDownloadForResume(mediaID: task.mediaId, episodeID: episode.id,
                            catalogEpisode: episode, directory: managedDownloadsDirectory, bookmark: bookmark)?.copy
                    } else {
                        readyCopy = nil
                    }
                    copiesByCheckpoint.updateValue(readyCopy, forKey: lookup)
                } else {
                    // Consult every installed edition, not only the copies in the active search.
                    readyCopy = try await database.localDownloadForResume(mediaID: task.mediaId, mediaType: type,
                        episodeID: episodeID, cachedEpisode: episode, directory: managedDownloadsDirectory,
                        savedFileName: context?.resolvedFileName, savedFileSize: context?.resolvedFileSizeBytes,
                        savedCopyFingerprint: fingerprint,
                        savedReleaseHash: context.flatMap { DebridHashValidator.normalizedInfoHash($0.infoHash) })
                    copiesByCheckpoint.updateValue(readyCopy, forKey: lookup)
                }
                guard let readyCopy, DownloadWatchCatalog.isSameCopy(task, readyCopy) else { continue }
                let item = DownloadWatchResume(task: task, title: task.mediaTitle.isEmpty ? history.title : task.mediaTitle,
                    episode: episode, time: time, duration: history.duration,
                    savedFrame: DownloadWatchArtwork.savedFrame(for: history), checkpoint: history)
                suggestion = .resume(item)
                if includesFileResumes {
                    snapshot.resumesByID[task.id] = item
                    if episode != nil { settledSeries.insert(task.mediaId) }
                }
            }
            if snapshot.suggestion == nil { snapshot.suggestion = suggestion }
            if !includesFileResumes { break }
        }
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        guard snapshot.suggestion != nil else { return snapshot }
        guard try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false),
              generation == dataMutationGeneration, !isResettingAllData else { return .init() }
        try Task.checkCancellation()
        return snapshot
    }

    /// A browser history update may arrive after the SQLite snapshot but
    /// before its result is used. Retry only the final local read, not
    /// source admission or chapter indexing.
    private func readDownloadWatchCommit<Value: Sendable>(_ fence: ResumeHistoryCommitFence?,
        read: @MainActor () async throws -> Value) async throws -> Value {
        func readSnapshot() async throws -> Value {
            let result = try await read()
            if let afterFinalResumeCheckpointRead { await afterFinalResumeCheckpointRead() }
            return result
        }
        guard let fence else { return try await readSnapshot() }
        do {
            return try await fence.readForCommit(readSnapshot)
        } catch ResumeHistoryCommitFence.Failure.changing {
            throw DownloadWatchPlaybackError.checkpointUnavailable
        }
    }

    func prepareDownloadWatchPlayback(_ task: DownloadTask, action: DownloadWatchFileAction,
                                      ownsSelection: () -> Bool = { true },
                                      historyCommitFence: ResumeHistoryCommitFence? = nil) async throws -> PlayerSessionRequest {
        let generation = dataMutationGeneration
        func validateOwnership() throws {
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData, ownsSelection() else {
                throw CancellationError()
            }
            guard activePlayerSession == nil, !isPlayerSessionClosing(nil) else {
                throw DownloadWatchPlaybackError.playerBusy
            }
        }
        func readCopy() async throws -> DownloadTask {
            guard let row = try await database.fetchDownloadTask(id: task.id),
                  let current = DownloadPlaybackPolicy.validatedCopy(row, in: managedDownloadsDirectory),
                  DownloadWatchCatalog.isSameCopy(task, current) else { throw DownloadWatchPlaybackError.copyChanged }
            return current
        }
        func readSavedPosition<Value>(_ read: @MainActor () async throws -> Value) async throws -> Value {
            let value: Value
            do {
                value = try await read()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try validateOwnership()
                throw DownloadWatchPlaybackError.checkpointUnavailable
            }
            try validateOwnership()
            return value
        }
        func readSearchedChapter(_ coordinate: EpisodePlaybackCoordinate, in copy: DownloadTask) async throws
            -> Range<TimeInterval> {
            guard DownloadWatchCatalog.includesCombinedEpisode(coordinate, in: copy),
                  let interval = try await DownloadPlaybackPolicy.combinedWatchInterval(in: copy, for: coordinate) else {
                try validateOwnership()
                throw DownloadWatchPlaybackError.episodeChapterUnavailable
            }
            try validateOwnership()
            return interval
        }
        func searchedEpisode(_ coordinate: EpisodePlaybackCoordinate, in copy: DownloadTask,
                             original: PlayerEpisodeDetails?) async throws -> Episode {
            let rows = try await database.fetchEpisodes(mediaId: copy.mediaId, season: coordinate.season)
            if let row = rows.first(where: {
                $0.episodeNumber == coordinate.episode
                    && (EpisodePlaybackCoordinate(episodeID: $0.id).map { $0 == coordinate } ?? true)
            }) { return row }
            if let original, original.playbackCoordinate == coordinate,
               var episode = original.catalogEpisode(mediaID: copy.mediaId) {
                episode.title = copy.episodeTitle
                return episode
            }
            return ManualEpisodeFallbackPolicy.episode(mediaID: copy.mediaId, coordinate: coordinate)
        }

        try validateOwnership()
        let current = try await readCopy()
        guard var request = try await playerSessionForDownload(current),
              PlayerStreamURLPolicy.isLaunchable(request.stream) else { throw DownloadWatchPlaybackError.copyChanged }
        try validateOwnership()
        let searchedInterval: Range<TimeInterval>?
        if case .openEpisode(let coordinate) = action {
            searchedInterval = try await readSearchedChapter(coordinate, in: current)
        } else {
            searchedInterval = nil
        }
        let admission = await confirmEmbeddedPlayback(request.stream, ownsLaunch: ownsSelection)
        try validateOwnership()
        guard admission != .superseded else { throw CancellationError() }
        guard admission == .allowed else { throw DownloadWatchPlaybackError.route(admission) }
        func currentResume(for copy: DownloadTask) async throws -> DownloadWatchResume? {
            try await readSavedPosition {
                let episode = current.episodeId.flatMap {
                    request.episodeDetails?.matching($0)?.catalogEpisode(mediaID: current.mediaId)
                }
                if let episode, EpisodeTokenMatcher.combinedEpisodePlacement(in: copy.fileName,
                    for: .init(season: episode.seasonNumber, episode: episode.episodeNumber)) != nil {
                    try await playbackCheckpointQueue.settleSubmittedSeriesWrites(mediaID: current.mediaId, in: database)
                } else {
                    try await playbackCheckpointQueue.settleSubmittedWrites(
                        for: .init(mediaID: current.mediaId, episodeID: current.episodeId),
                        catalogEpisode: episode, in: database)
                }
                try validateOwnership()
                return try await downloadWatchResume(in: [copy])
            }
        }
        let preparedResume: DownloadWatchResume?
        switch action {
        case .openEpisode:
            preparedResume = nil
        case .startOver:
            preparedResume = nil
            request.initialDownloadedStart = .beginning
        case .play:
            // If the shelf is still loading, only offer a current checkpoint
            // proven for this file, never the generic title/episode prompt.
            let resume = try await currentResume(for: current)
            preparedResume = resume
            request.initialDownloadedStart = resume?.offeredStart ?? .beginning
        case .resume(let shown):
            let resume = try await currentResume(for: current)
            guard let checked = resume, shown.matches(checked) else {
                throw DownloadWatchPlaybackError.checkpointChanged
            }
            preparedResume = checked
            request.initialDownloadedStart = .resume(checked.time)
        case .startOverEpisode(let shown):
            guard shown.isCombinedEpisode, let checked = try await currentResume(for: current),
                  shown.matches(checked) else { throw DownloadWatchPlaybackError.checkpointChanged }
            preparedResume = checked
            request.initialDownloadedStart = .beginning
        }
        if let beforeFinalResumeCopyRead { await beforeFinalResumeCopyRead() }
        try validateOwnership()
        let confirmedCopy = try await readCopy()
        try validateOwnership()
        switch action {
        case .startOver:
            break
        case .openEpisode(let coordinate):
            guard let searchedInterval else { throw DownloadWatchPlaybackError.episodeChapterUnavailable }
            let episode = try await readSavedPosition {
                try await searchedEpisode(coordinate, in: confirmedCopy, original: request.episodeDetails)
            }
            guard let chapter = try await PlayerDownloadedEpisodeChapter.verify(confirmedCopy, stream: request.stream,
                episodeID: episode.id, coordinate: coordinate), chapter.interval == searchedInterval else {
                try validateOwnership()
                throw DownloadWatchPlaybackError.episodeChapterUnavailable
            }
            try validateOwnership()
            _ = try await readCopy()
            let history: WatchHistory? = try await readDownloadWatchCommit(historyCommitFence) {
                try await readSavedPosition {
                    guard try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false) else { return nil }
                    try await playbackCheckpointQueue.settleSubmittedWrites(
                        for: .init(mediaID: confirmedCopy.mediaId, episodeID: episode.id), catalogEpisode: episode, in: database)
                    try validateOwnership()
                    return try await database.fetchEpisodePlaybackStates(mediaId: confirmedCopy.mediaId,
                        episodeIDs: [episode.id], catalogEpisodes: [episode])[episode.id]
                }
            }
            try validateOwnership()
            guard chapter.stillDescribes(request.stream) else { throw DownloadWatchPlaybackError.episodeChapterUnavailable }
            request.episodeId = episode.id
            request.episodeDisplayTitle = episode.displayTitle
            request.episodeDetails = PlayerEpisodeDetails(episode)
            request.pendingNextEpisodeLookup = coordinate
            request.initialDownloadedEpisodeChapter = chapter
            if let history, let fingerprint = request.stream.localCheckpointFingerprint,
               history.downloadedCopyFingerprint == fingerprint,
               let saved = history.episodeInterval,
               abs(saved.lowerBound - searchedInterval.lowerBound) < 0.005,
               abs(saved.upperBound - searchedInterval.upperBound) < 0.05,
               let time = WatchProgressResumePolicy.resumeTime(for: history), searchedInterval.contains(time) {
                request.initialDownloadedStart = .offerResume(time: time, duration: history.duration, episodeInterval: searchedInterval)
            } else {
                request.initialDownloadedStart = .beginning
            }
        case .play, .resume, .startOverEpisode:
            let latest = try await readDownloadWatchCommit(historyCommitFence) { try await currentResume(for: confirmedCopy) }
            try validateOwnership()
            if let preparedResume {
                // Check the eligible copy again even when its path hasn't changed.
                guard let latest, preparedResume.matches(latest) else {
                    throw DownloadWatchPlaybackError.checkpointChanged
                }
            } else if let latest {
                // Play didn't commit to restarting. A position can arrive
                // while we're verifying this exact file; let the viewer decide.
                request.initialDownloadedStart = latest.offeredStart
            }
            if let latest, latest.isCombinedEpisode, let episode = latest.episode {
                request.episodeId = episode.id
                request.episodeDisplayTitle = episode.displayTitle
                request.episodeDetails = PlayerEpisodeDetails(episode)
                request.pendingNextEpisodeLookup = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
            }
        }
        guard DownloadPlaybackPolicy.validatedCopy(confirmedCopy, in: managedDownloadsDirectory) != nil else {
            throw DownloadWatchPlaybackError.copyChanged
        }
        request.playbackScope = .downloadsOnly
        return request
    }

    private func downloadedWatchNext(mediaID: String, completion: WatchHistory, episode: Episode) async throws -> DownloadWatchPlayNext? {
        guard let selection = try await database.fetchDownloadedPlayNextSelection(mediaID: mediaID,
            directory: managedDownloadsDirectory), selection.history == completion, selection.episode == episode else { return nil }
        return .init(task: selection.copy, title: selection.copy.mediaTitle.isEmpty ? completion.title : selection.copy.mediaTitle,
                     episode: episode, completion: completion, combinedInterval: selection.combinedInterval)
    }

    /// Discover can use the same verified downloaded successor without
    /// opening Details or asking a metadata provider to resolve it again.
    /// A genuinely missing local copy leaves the ready-source route intact.
    func prepareDiscoverDownloadedNext(_ selection: DiscoverPlayNextSelection,
                                       ownsSelection: @MainActor () -> Bool) async throws -> PlayerSessionRequest? {
        let generation = dataMutationGeneration
        @MainActor func ownsAttempt() -> Bool {
            !Task.isCancelled && generation == dataMutationGeneration && !isResettingAllData
                && activePlayerSession == nil && !isPlayerSessionClosing(nil) && ownsSelection()
        }
        @MainActor func currentEpisode() async throws -> Episode {
            guard ownsAttempt() else { throw CancellationError() }
            let saved = try await database.fetchDownloadedPlayNextTarget(mediaID: selection.mediaID)
            guard ownsAttempt() else { throw CancellationError() }
            guard let saved, selection.matchesDownloadedTarget(history: saved.history, episode: saved.episode) else {
                throw DownloadWatchPlaybackError.checkpointChanged
            }
            return saved.episode
        }

        let episode = try await currentEpisode()
        let copy = try await downloadedWatchNext(mediaID: selection.mediaID, completion: selection.completion, episode: episode)
        guard ownsAttempt() else { throw CancellationError() }
        if let copy, var request = try await playerSessionForDownloadedNext(copy, admit: { stream in
            await self.confirmEmbeddedPlayback(stream, ownsLaunch: ownsAttempt) == .allowed
        }) {
            guard ownsAttempt() else { throw CancellationError() }
            request.playbackScope = .standard
            return request
        }
        _ = try await currentEpisode()
        return nil
    }

    /// A displayed action is a snapshot. Never launch a different edition,
    /// silently rewind a newly-started episode, or fall back to an online source.
    func playerSessionForDownloadedNext(_ item: DownloadWatchPlayNext,
                                        historyCommitFence: ResumeHistoryCommitFence? = nil,
                                        admit: @MainActor (StreamInfo) async -> Bool = { _ in true }) async throws -> PlayerSessionRequest? {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData,
              let current = try await database.fetchDownloadedPlayNextSelection(mediaID: item.task.mediaId,
                  directory: managedDownloadsDirectory),
              current.history == item.completion, item.matchesEpisode(current.episode),
              current.copy == item.task, current.combinedInterval == item.combinedInterval else { return nil }
        guard let episodeID = current.combinedInterval == nil ? current.copy.episodeId : current.episode.id else { return nil }
        var fileEpisode = current.episode
        fileEpisode.id = episodeID
        fileEpisode.mediaId = current.copy.mediaId
        let key = IMDbIdentifierPolicy.canonicalEpisodeID(from: episodeID) ?? episodeID
        let cached = current.combinedInterval == nil ? [key: fileEpisode] : [:]
        guard let coordinate = EpisodePlaybackCoordinate(season: fileEpisode.seasonNumber, episode: fileEpisode.episodeNumber),
              var request = DownloadPlaybackPolicy.sessionRequest(for: current.copy, cachedEpisodes: cached) else { return nil }
        if current.combinedInterval != nil {
            // Same managed file, different chapter. Start Over still means
            // the authored start of the selected episode, not file zero.
            request.episodeId = episodeID
            request.episodeDisplayTitle = fileEpisode.displayTitle
            request.episodeDetails = PlayerEpisodeDetails(fileEpisode)
            request.pendingNextEpisodeLookup = coordinate
        }
        guard request.pendingNextEpisodeLookup == coordinate,
              request.episodeId == episodeID,
              PlayerStreamURLPolicy.isLaunchable(request.stream) else { return nil }
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        guard await admit(request.stream) else { return nil }
        let verified = try await readDownloadWatchCommit(historyCommitFence) {
            try await database.fetchDownloadedPlayNextSelection(mediaID: item.task.mediaId, directory: managedDownloadsDirectory)
        }
        guard let final = verified,
              final.history == current.history, item.matchesEpisode(final.episode),
              final.copy == current.copy, final.combinedInterval == current.combinedInterval,
              DownloadPlaybackPolicy.validatedCopy(final.copy, in: managedDownloadsDirectory) != nil else { return nil }
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        request.initialDownloadedStart = .beginning
        request.playbackScope = .downloadsOnly
        return request
    }

    func prepareDownloadWatchNext(_ item: DownloadWatchPlayNext,
                                  ownsSelection: () -> Bool,
                                  historyCommitFence: ResumeHistoryCommitFence? = nil) async throws -> PlayerSessionRequest? {
        let generation = dataMutationGeneration
        func ownsAttempt() -> Bool {
            !Task.isCancelled && generation == dataMutationGeneration && !isResettingAllData && ownsSelection()
        }
        func validateOwnership() throws {
            guard ownsAttempt() else { throw CancellationError() }
            guard activePlayerSession == nil, !isPlayerSessionClosing(nil) else {
                throw DownloadWatchPlaybackError.playerBusy
            }
        }
        try validateOwnership()
        var admission = EmbeddedPlaybackAdmission.allowed
        let request = try await playerSessionForDownloadedNext(item, historyCommitFence: historyCommitFence, admit: { stream in
            admission = await self.confirmEmbeddedPlayback(stream, ownsLaunch: ownsAttempt)
            return admission == .allowed
        })
        try validateOwnership()
        guard admission != .superseded else { throw CancellationError() }
        guard admission == .allowed else { throw DownloadWatchPlaybackError.route(admission) }
        return request
    }

    private func openPlayerSavedEpisode(_ selection: PlayerSessionRequest.NextEpisodeCandidate.SavedFile,
                                        mediaID: String, episodeID: String, season: Int, episode: Int,
                                        validatingResume: WatchHistory? = nil) async throws -> StreamInfo {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        let rows = try await database.playableSeriesDownloads(mediaID: mediaID, directory: managedDownloadsDirectory,
            downloadID: selection.downloadID)
        let cache = try await database.cachedEpisodesForSeriesDownloads(mediaID: mediaID,
            episodeIDs: rows.compactMap(\.episodeId))
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        guard let task = rows.first, let current = PlayerSavedEpisode(download: task, cachedEpisodes: cache),
              current.fileName == selection.fileName, current.bytes == selection.bytes,
              selection.downloadedCopyFingerprint.map({ $0 == current.downloadedCopyFingerprint }) ?? true,
              let request = DownloadPlaybackPolicy.sessionRequest(for: task),
              PlayerStreamURLPolicy.isLaunchable(request.stream) else { throw PlayerSavedEpisodeError.fileUnavailable }
        if let combined = selection.combinedSuccessor {
            guard let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode),
                  let fingerprint = selection.downloadedCopyFingerprint, fingerprint == request.stream.localCheckpointFingerprint,
                  current.episode.seasonNumber == season,
                  EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                    for: .init(season: season, episode: current.episode.episodeNumber)) != nil,
                  let actual = try await DownloadPlaybackPolicy.combinedSuccessorInterval(in: task,
                    from: combined.predecessor, to: coordinate),
                  actual == combined.interval else { throw PlayerSavedEpisodeError.fileUnavailable }
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
            if let validatingResume {
                guard let position = WatchProgressResumePolicy.resumeTime(for: validatingResume), actual.contains(position),
                      current.playbackHistory(validatingResume, mediaID: mediaID) == validatingResume else {
                    throw PlayerSavedEpisodeError.checkpointCopyUnavailable
                }
            }
            return request.stream
        }
        guard current.episode.id == episodeID, current.episode.seasonNumber == season,
              current.episode.episodeNumber == episode else { throw PlayerSavedEpisodeError.fileUnavailable }
        if let validatingResume, current.playbackHistory(validatingResume, mediaID: mediaID) != validatingResume {
            throw PlayerSavedEpisodeError.checkpointCopyUnavailable
        }
        return request.stream
    }

    /// Both automatic advance and a direct Play Next use a saved unfinished
    /// position when one exists. The episode browser's explicit Start Over
    /// and source selections still use continuePlayerEpisode directly.
    func continueQueuedPlayerEpisode(
        next: PlayerSessionRequest.NextEpisodeCandidate,
        mediaId: String, imdbId: String?, tmdbId: Int?, title: String,
        scope: PlaybackSessionScope,
        presentation: PlayerEpisodeContinuationPresentation = .windowed,
        onOpeningChoices: ((PlayerEpisodeOpeningChoices) -> Void)? = nil
    ) async throws -> (stream: StreamInfo, resume: PlayerEpisodeResumeHandoff?) {
        guard !next.needsDownloadChoice else { throw PlayerEpisodeContinuationError.downloadEditionChoiceRequired }
        try Task.checkCancellation()
        let generation = dataMutationGeneration
        guard !isResettingAllData, presentation != .transitioning else { throw CancellationError() }
        let catalogEpisode = continuationCatalogEpisode(next, mediaID: mediaId)
        func resumableCheckpoint() async throws -> WatchHistory? {
            guard scope.tracksLocalViewing else { return nil }
            do {
                guard try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false)
                else { return nil }
                let history = try await PlaybackResumeCheckpointLookup.history(in: database, mediaID: mediaId,
                    episodeID: next.episodeId, catalogEpisode: catalogEpisode, afterSubmittedWrites: playbackCheckpointQueue)
                try Task.checkCancellation()
                guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
                return WatchProgressResumePolicy.resumeTime(for: history) == nil ? nil : history
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ContinueWatchingResumeError.historyUnavailable
            }
        }
        let checkpoint = try await resumableCheckpoint()
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        var selection = next
        if let checkpoint, let offered = next.savedFile, offered.requiresResume != true {
            // The queued file is a default, not an explicit edition choice.
            // If another cut is the saved one, let the exact-copy resolver
            // find it instead of applying a timestamp to the queued file.
            if let fingerprint = checkpoint.downloadedCopyFingerprint {
                if offered.downloadedCopyFingerprint != fingerprint { selection.savedFile = nil }
            }
        }
        var openingChoices: PlayerEpisodeOpeningChoices?
        let stream = try await continuePlayerEpisode(next: selection, mediaId: mediaId, imdbId: imdbId,
            tmdbId: tmdbId, title: title, resumeHistory: checkpoint, scope: scope, presentation: presentation,
            onOpeningChoices: onOpeningChoices == nil ? nil : { openingChoices = $0 })
        if let time = WatchProgressResumePolicy.resumeTime(for: checkpoint) {
            // continuePlayerEpisode checked that the captured checkpoint is
            // current after resolving the matching copy.
            return (stream, PlayerEpisodeResumeHandoff(episodeID: next.episodeId, stream: stream, time: time))
        }
        // Don't silently start over if a position arrived during source
        // resolution (for example, a pending history sync just settled).
        guard try await resumableCheckpoint() == nil else { throw ContinueWatchingResumeError.checkpointChanged }
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        if let openingChoices { onOpeningChoices?(openingChoices) }
        return (stream, nil)
    }

    func resolveCatalogPlayerEpisode(
        next: PlayerSessionRequest.NextEpisodeCandidate,
        mediaId: String, imdbId: String?, tmdbId: Int?, title: String,
        shownHistory: WatchHistory?, choice: PlayerResumeChoice,
        scope: PlaybackSessionScope, presentation: PlayerEpisodeContinuationPresentation,
        onOpeningChoices: ((PlayerEpisodeOpeningChoices) -> Void)? = nil
    ) async throws -> (stream: StreamInfo, resume: PlayerEpisodeResumeHandoff?) {
        let time = choice == .resume ? WatchProgressResumePolicy.resumeTime(for: shownHistory) : nil
        let stream = try await continuePlayerEpisode(next: next, mediaId: mediaId, imdbId: imdbId, tmdbId: tmdbId,
            title: title, resumeHistory: time == nil ? nil : shownHistory,
            requiresNoResumeCheckpoint: choice == .resume && time == nil, scope: scope, presentation: presentation,
            onOpeningChoices: shownHistory == nil ? onOpeningChoices : nil)
        return (stream, time.map { PlayerEpisodeResumeHandoff(episodeID: next.episodeId, stream: stream, time: $0) })
    }

    /// The manual source has already been admitted by the player. Resolve its
    /// start while the outgoing episode still owns the window and decoder.
    func confirmManualEpisodeResume(episode: Episode, mediaID: String, stream: StreamInfo,
        choice: PlayerResumeChoice, scope: PlaybackSessionScope, includesProgress: Bool,
        requiresSavedPosition: Bool = false, ownsSelection: () -> Bool) async throws -> PlayerEpisodeResumeHandoff? {
        let generation = dataMutationGeneration
        func requireOwnership() throws {
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData, ownsSelection() else {
                throw CancellationError()
            }
        }
        func unavailablePosition() throws -> PlayerEpisodeResumeHandoff? {
            if requiresSavedPosition { throw PlayerEpisodeContinuationError.resumePositionUnavailable }
            return nil
        }
        try requireOwnership()
        guard choice == .resume else { return nil }
        guard scope.tracksLocalViewing, includesProgress else { return try unavailablePosition() }

        let history: WatchHistory?
        do {
            let guest = try await settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false)
            try requireOwnership()
            history = guest ? nil : try await PlaybackResumeCheckpointLookup.history(in: database, mediaID: mediaID,
                     episodeID: episode.id, catalogEpisode: episode, afterSubmittedWrites: playbackCheckpointQueue)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try requireOwnership()
            throw ContinueWatchingResumeError.historyUnavailable
        }
        try requireOwnership()
        guard let history, let time = WatchProgressResumePolicy.resumeTime(for: history)
        else { return try unavailablePosition() }
        guard Self.matchesManualEpisodeResumeCopy(history: history, stream: stream, mediaID: mediaID, episode: episode) else {
            throw PlayerEpisodeContinuationError.resumeNeedsMatchingVersion
        }
        return .init(episodeID: episode.id, stream: stream, time: time)
    }

    private static func matchesManualEpisodeResumeCopy(history: WatchHistory, stream: StreamInfo,
                                                      mediaID: String, episode: Episode) -> Bool {
        if history.downloadedCopyFingerprint != nil { return history.matchesPlaybackCopy(stream) }
        // A legacy position-only checkpoint has no file identity constraint.
        guard history.recoveryContextJSON != nil else { return true }
        guard let saved = history.savedPlaybackContext(type: .series, mediaIDs: [mediaID, history.mediaId], cachedEpisode: episode)
        else { return false }
        if saved.directResumeDigest != nil { return history.matchesPlaybackCopy(stream) }
        guard let hash = DebridHashValidator.normalizedInfoHash(saved.infoHash),
              !stream.streamURL.isFileURL, let selected = stream.recoveryContext,
              selected.effectiveResolutionAuthority == saved.effectiveResolutionAuthority,
              DebridHashValidator.normalizedInfoHash(selected.infoHash) == hash,
              selected.seasonNumber == episode.seasonNumber, selected.episodeNumber == episode.episodeNumber,
              let fileName = saved.resolvedFileName, stream.fileName == fileName,
              saved.resolvedFileSizeBytes.map({ stream.sizeBytes == $0 }) ?? true else { return false }
        return saved.effectiveResolutionAuthority != .yawfStream || stream.isTrustedConfiguredServerURL
    }

    private func continuationCatalogEpisode(_ next: PlayerSessionRequest.NextEpisodeCandidate, mediaID: String) -> Episode? {
        guard let episode = next.details?.matching(next.episodeId)?.catalogEpisode(mediaID: mediaID),
              episode.seasonNumber == next.seasonNumber, episode.episodeNumber == next.episodeNumber else { return nil }
        return episode
    }

    func continuePlayerEpisode(
        next: PlayerSessionRequest.NextEpisodeCandidate,
        mediaId: String, imdbId: String?, tmdbId: Int?, title: String,
        resumeHistory: WatchHistory? = nil,
        requiresNoResumeCheckpoint: Bool = false,
        scope: PlaybackSessionScope = .standard,
        presentation: PlayerEpisodeContinuationPresentation = .windowed,
        onOpeningChoices: ((PlayerEpisodeOpeningChoices) -> Void)? = nil
    ) async throws -> StreamInfo {
        let generation = dataMutationGeneration
        let openingSessionID = activePlayerSession.flatMap { session in
            session.mediaId == mediaId && session.playbackScope == .standard ? session.id : nil
        }
        try Task.checkCancellation()
        guard !isResettingAllData, presentation != .transitioning else { throw CancellationError() }
        guard !next.needsDownloadChoice else { throw PlayerEpisodeContinuationError.downloadEditionChoiceRequired }
        if let file = next.savedFile, file.requiresResume == true {
            guard let fingerprint = file.downloadedCopyFingerprint,
                  resumeHistory?.downloadedCopyFingerprint == fingerprint else {
                throw ContinueWatchingResumeError.checkpointChanged
            }
        }
        let catalogEpisode = continuationCatalogEpisode(next, mediaID: mediaId)
        func requireCurrentSeasonBoundary() async throws {
            guard let proof = next.retainedSeasonBoundary else { return }
            guard scope == .downloadsOnly else { throw PlayerEpisodeContinuationError.retainedSeasonBoundaryChanged }
            let retained = try await database.retainedDownloadedSeasonBoundary(mediaID: mediaId,
                episodeID: proof.predecessorID, from: proof.predecessor)
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
            guard retained?.proof == proof,
                  retained?.opener.seasonNumber == next.seasonNumber, retained?.opener.episodeNumber == next.episodeNumber
            else { throw PlayerEpisodeContinuationError.retainedSeasonBoundaryChanged }
        }
        func requireCurrentResume() async throws {
            guard resumeHistory != nil || requiresNoResumeCheckpoint else { return }
            try Task.checkCancellation()
            guard scope.tracksLocalViewing,
                  try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false) else {
                if resumeHistory != nil { throw ContinueWatchingResumeError.checkpointChanged }
                try Task.checkCancellation()
                guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
                return
            }
            if let shown = resumeHistory {
                guard let coordinate = EpisodePlaybackCoordinate(season: next.seasonNumber, episode: next.episodeNumber),
                      shown.episodeId.flatMap(EpisodePlaybackCoordinate.init(episodeID:)).map({ $0 == coordinate }) ?? true,
                      WatchProgressResumePolicy.resumeTime(for: shown) != nil else {
                    throw ContinueWatchingResumeError.checkpointChanged
                }
            }
            let latest: WatchHistory?
            do {
                latest = try await PlaybackResumeCheckpointLookup.history(in: database,
                    mediaID: mediaId, episodeID: next.episodeId, catalogEpisode: catalogEpisode,
                    afterSubmittedWrites: playbackCheckpointQueue)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ContinueWatchingResumeError.historyUnavailable
            }
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
            guard let shown = resumeHistory else {
                // A Play button is not Restart. Do not admit an arbitrary
                // ready cut if the episode now has a resumable saved copy.
                guard WatchProgressResumePolicy.resumeTime(for: latest) == nil else {
                    throw ContinueWatchingResumeError.checkpointChanged
                }
                return
            }
            guard let latest, latest.id == shown.id, latest.mediaId == shown.mediaId,
                  latest.episodeId == shown.episodeId, latest.recoveryContextJSON == shown.recoveryContextJSON,
                  latest.downloadedCopyFingerprint == shown.downloadedCopyFingerprint,
                  latest.episodeInterval == shown.episodeInterval,
                  WatchProgressResumePolicy.resumeTime(for: latest) == WatchProgressResumePolicy.resumeTime(for: shown) else {
                throw ContinueWatchingResumeError.checkpointChanged
            }
        }
        func finish(_ candidate: StreamInfo, downloaded: Bool) async throws -> StreamInfo {
            let stream = try await validateContinuationRoute(candidate, generation: generation, isDownloaded: downloaded,
                presentation: presentation)
            try await requireCurrentSeasonBoundary()
            try await requireCurrentResume()
            return stream
        }
        try await requireCurrentSeasonBoundary()
        try await requireCurrentResume()
        let fingerprint = resumeHistory?.downloadedCopyFingerprint
        let savedContext: StreamRecoveryContext? = fingerprint == nil ? resumeHistory.flatMap { history in
            history.savedPlaybackContext(type: .series, mediaIDs: [mediaId, history.mediaId], cachedEpisode: catalogEpisode)
        } : nil
        // A saved source is a constraint, not a hint to choose a different
        // edition. Older position-only records still use ordinary discovery.
        if fingerprint == nil, resumeHistory?.recoveryContextJSON != nil {
            guard let savedContext, savedContext.resolvedFileName != nil || savedContext.directResumeDigest != nil,
                  savedContext.seasonNumber == next.seasonNumber, savedContext.episodeNumber == next.episodeNumber else {
                throw PlayerEpisodeContinuationError.savedResumeSourceUnavailable
            }
        }
        // A queued download is not release evidence for an online checkpoint.
        // Use the same local-copy lookup as Resume so it checks the saved
        // release and ambiguity across all eligible downloads first.
        if let file = next.savedFile, savedContext == nil {
            // A candidate advertised as downloaded never falls through to an
            // indexer or swaps to a different cut if that file disappears.
            do {
                let stream = try await openPlayerSavedEpisode(file, mediaID: mediaId, episodeID: next.episodeId,
                    season: next.seasonNumber, episode: next.episodeNumber,
                    validatingResume: file.combinedSuccessor == nil ? nil : resumeHistory)
                if let fingerprint, stream.localCheckpointFingerprint != fingerprint {
                    throw PlayerSavedEpisodeError.checkpointCopyUnavailable
                }
                return try await finish(stream, downloaded: true)
            } catch is PlayerSavedEpisodeError where fingerprint != nil {
                throw PlayerSavedEpisodeError.checkpointCopyUnavailable
            } catch is PlayerSavedEpisodeError where !scope.allowsOnlineFeatures {
                throw PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly
            }
        }
        let local = try await resolveDownloadedPlayback(mediaID: mediaId, type: .series,
            episodeID: next.episodeId, catalogEpisode: catalogEpisode, savedContext: savedContext,
            savedCopyFingerprint: fingerprint, savedHistory: resumeHistory)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        if let local {
            return try await finish(local.stream, downloaded: true)
        }
        if fingerprint != nil { throw PlayerSavedEpisodeError.checkpointCopyUnavailable }
        guard scope.allowsOnlineFeatures else { throw PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly }
        if let savedContext {
            let query = PlaybackSourceQuery(imdbID: IMDbIdentifierPolicy.appScopedID(in: imdbId)
                ?? IMDbIdentifierPolicy.appScopedID(in: mediaId),
                type: .series, season: next.seasonNumber, episode: next.episodeNumber, title: title, year: nil,
                episodeAirYear: catalogEpisode == nil ? nil : next.details?.airYear)
            let stream: StreamInfo
            do {
                stream = try await AutomaticPlaybackSourceBudget.resolveLink(
                    until: ContinuousClock.now + AutomaticPlaybackSourceBudget.readyLink
                ) {
                    try await self.resolveSavedHistoryStream(from: savedContext, directQuery: query)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch PlayerEpisodeContinuationError.readyLinkTimedOut {
                try await requireCurrentResume()
                throw ContinueWatchingResumeError.readyLinkTimedOut
            } catch {
                try await requireCurrentResume()
                throw PlayerEpisodeContinuationError.savedResumeSourceUnavailable
            }
            return try await finish(stream, downloaded: false)
        }

        let preferences = try await PlayerSourcePreferences.load(settings: settingsManager)
        let mode = try await episodeContinuationPlaybackMode(presentation: presentation)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let settings = settingsManager
        let readSourceFilters: @Sendable () async throws -> SourceFilterOptions = {
            try await SourceFilterOptions.load(settings: settings)
        }
        let keepAlternatives = openingSessionID != nil && onOpeningChoices != nil && presentation == .windowed
            && scope == .standard && mode == .apple && resumeHistory == nil && !next.hasLocalDownload
        func finishDiscoveredStream(_ selection: PlayerEpisodeContinuation.Selection) async throws -> StreamInfo {
            let stream = try await finish(selection.stream, downloaded: false)
            // The route and checkpoint verification may suspend after the
            // ready link was admitted. Recheck the actual file at return.
            let filters = try await readSourceFilters()
            try Task.checkCancellation()
            guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
            guard SourceFilterPolicy.shouldKeepResolved(stream, options: filters) else { throw SourceFilterError.excluded }
            if keepAlternatives, let openingSessionID, activePlayerSession?.id == openingSessionID,
               !isPlayerSessionClosing(openingSessionID), !selection.unissued.isEmpty {
                onOpeningChoices?(.init(sessionID: openingSessionID, generation: generation, episode: next,
                                        selection: selection, filters: filters))
            }
            return stream
        }
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = FunctionalSimulatorQA.episodeContinuation() {
            let selection = try await fixture.resolveSelection(next: next, preferences: preferences, playbackMode: mode,
                requiresAppleExpanded: presentation.retainsAVPlayer, keepAlternatives: keepAlternatives)
            return try await finishDiscoveredStream(selection)
        }
        #endif
        let cached = try? await database.fetchMediaItemResolvingAliases(id: mediaId)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let typedIMDb = IMDbIdentifierPolicy.appScopedID(in: imdbId) ?? IMDbIdentifierPolicy.appScopedID(in: mediaId)
        let scopedCatalog = cached.flatMap { item -> MediaItem? in
            guard item.type == .series,
                  tmdbId == nil || item.tmdbId == nil || item.tmdbId == tmdbId else { return nil }
            if let typedIMDb, IMDbIdentifierPolicy.appScopedID(in: item.id) != typedIMDb { return nil }
            return item
        }
        let search = PlayerEpisodeSourceSearch(local: indexerManager, server: yawfStreamClient)
        let debrid = debridManager
        let resolver = PlayerEpisodeSourceResolver(local: debrid, server: yawfStreamClient)
        let route = ReadyPlaybackModePolicy.forEpisodeContinuation(mode: mode, requiresAppleExpanded: presentation.retainsAVPlayer)
        @Sendable func resolveReadySource(_ source: TorrentResult, episode: PlayerEpisodeContinuation.Candidate,
                                          confirmedProvider: DebridServiceType? = nil) async throws -> StreamInfo {
            let filters = try await readSourceFilters()
            guard SourceFilterPolicy.shouldKeep(source, options: filters) else { throw SourceFilterError.excluded }
            // The release chosen for the next episode may say "3D" where its file doesn't.
            return try await resolver.resolve(source, episode: episode, mediaId: mediaId, route: route,
                filters: filters, confirmedBackupProvider: confirmedProvider)
                .claiming3D(from: source.title, catalogueTitle: title)
        }
        let continuation = PlayerEpisodeContinuation(
            discover: { episode, onBatch in
                try await search.search(episode, mediaId: mediaId, imdbId: imdbId, title: title,
                    year: scopedCatalog?.year, catalogOriginalTitle: scopedCatalog?.catalogOriginalTitle, onBatch: onBatch)
            },
            discoverCache: { hashes, onCachedBatch in
                try await debrid.checkCacheAcrossServices(hashes: hashes, onCachedBatch: onCachedBatch)
            },
            resolveSource: { source, episode in
                try await resolveReadySource(source, episode: episode)
            },
            resolveCachedBackup: { source, episode, provider in
                try await resolveReadySource(source, episode: episode, confirmedProvider: provider)
            }
        )
        let selection = try await continuation.resolveSelection(next: next, preferences: preferences, playbackMode: mode,
            requiresAppleExpanded: presentation.retainsAVPlayer, keepAlternatives: keepAlternatives,
            readSourceFilters: readSourceFilters)
        // Settings can change while the provider is resolving. Do not replace
        // the current episode with a file the newly saved mode cannot open.
        return try await finishDiscoveredStream(selection)
    }

    private func episodeContinuationPlaybackMode(presentation: PlayerEpisodeContinuationPresentation) async throws -> PlayerPlaybackMode? {
        if let retained = presentation.retainedPlaybackMode { return retained }
        #if os(visionOS)
        return try await PlayerPlaybackSettingsRead.value {
            PlayerPlaybackMode.resolved(try await self.settingsManager.getString(key: SettingsKeys.playerPlaybackMode))
        }
        #else
        return nil
        #endif
    }

    private func validateContinuationRoute(_ stream: StreamInfo, generation: UInt64,
                                           isDownloaded: Bool, presentation: PlayerEpisodeContinuationPresentation) async throws -> StreamInfo {
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == dataMutationGeneration && !isResettingAllData
        }
        // Use the same proof as opening a downloaded title. For an AVI with
        // no codec hint, the filename alone does not establish a usable index.
        let admission: EmbeddedPlaybackAdmission
        if presentation.retainsAVPlayer {
            admission = await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: isCurrent, fallback: .disabled) { .apple }
        } else {
            admission = await confirmEmbeddedPlayback(stream, ownsLaunch: isCurrent)
        }
        guard isCurrent() else { throw CancellationError() }
        switch admission {
        case .allowed:
            try presentation.validateSource(stream)
            return stream
        case .unsupported(let mode):
            throw isDownloaded ? PlayerEpisodeContinuationError.downloadedSourceForPlaybackMode(mode)
                : PlayerEpisodeContinuationError.noReadySourceForPlaybackMode(mode)
        case .sourceChanged:
            throw DownloadWatchPlaybackError.copyChanged
        case .settingsUnavailable:
            throw PlayerEpisodeContinuationError.playbackSettingsUnavailable
        case .offline:
            throw NetworkModeBlockedError()
        case .superseded:
            throw CancellationError()
        }
    }

    func successorForPlayingEpisode(_ coordinate: EpisodePlaybackCoordinate,
        mediaId: String, imdbId: String?, tmdbId: Int?, title: String, year: Int?,
        fromDownload: Bool = false, playingDownload: StreamInfo? = nil,
        scope: PlaybackSessionScope = .standard, playingEpisodeID: String? = nil
    ) async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
        guard scope.tracksLocalViewing else { return nil }
        // A file proves only the immediate neighbor within the same season;
        // a season boundary must come from the catalog.
        if fromDownload || !scope.allowsOnlineFeatures, coordinate.season > 0, coordinate.episode < 10_000,
           let target = EpisodePlaybackCoordinate(season: coordinate.season, episode: coordinate.episode + 1) {
            if let playingDownload, let next = try await successorInPlayingDownload(playingDownload, mediaID: mediaId,
                from: coordinate, target: target) { return next }
            if let next = try await downloadedEpisode(at: target, mediaID: mediaId,
                allowsSavedChoice: scope.tracksLocalViewing) { return next }
        }
        guard scope.allowsOnlineFeatures else {
            guard scope == .downloadsOnly, let playingEpisodeID else { return nil }
            return try await retainedSeasonOpenerOnDevice(from: coordinate, episodeID: playingEpisodeID, mediaID: mediaId)
        }
        #if DEBUG && targetEnvironment(simulator)
        try await FunctionalSimulatorQA.controlPlayingEpisodeSuccessorLookup(coordinate)
        #endif
        let catalog = try await playerEpisodeCatalog(mediaId: mediaId, imdbId: imdbId, tmdbId: tmdbId,
            title: title, year: year)
        guard let next = try await catalog.successor(season: coordinate.season, episode: coordinate.episode) else { return nil }
        try Task.checkCancellation()
        return fromDownload ? try await preferSavedCopy(for: next, mediaID: mediaId) : next
    }

    private func retainedSeasonOpenerOnDevice(from coordinate: EpisodePlaybackCoordinate, episodeID: String, mediaID: String)
        async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        guard let retained = try await database.retainedDownloadedSeasonBoundary(mediaID: mediaID,
            episodeID: episodeID, from: coordinate),
              let target = EpisodePlaybackCoordinate(season: retained.opener.seasonNumber, episode: retained.opener.episodeNumber),
              let local = try await downloadedEpisode(at: target, mediaID: mediaID, allowsSavedChoice: true)
        else { return nil }
        let confirmed = try await database.retainedDownloadedSeasonBoundary(mediaID: mediaID, episodeID: episodeID, from: coordinate)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        guard confirmed?.proof == retained.proof else { return nil }
        // Preserve the local copy's exact identity if the two provider IDs
        // differ. The boundary proves an episode, not a particular edition.
        var candidate = local.episodeId == retained.opener.id ? .init(episode: retained.opener) : local
        candidate.savedFile = local.savedFile
        candidate.requiresDownloadChoice = local.requiresDownloadChoice
        candidate.retainedSeasonBoundary = retained.proof
        return candidate
    }

    private func successorInPlayingDownload(_ stream: StreamInfo, mediaID: String,
        from: EpisodePlaybackCoordinate, target: EpisodePlaybackCoordinate) async throws
        -> PlayerSessionRequest.NextEpisodeCandidate? {
        guard let fingerprint = stream.localCheckpointFingerprint,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: stream.fileName,
                for: .init(season: from.season, episode: from.episode))?.following == target.episode else { return nil }
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        let rows = try await database.playableSeriesDownloads(mediaID: mediaID, directory: managedDownloadsDirectory,
            fileName: stream.fileName)
        guard let copy = rows.first(where: {
            $0.destinationURL?.standardizedFileURL == stream.streamURL.standardizedFileURL
                && DownloadPlaybackPolicy.fingerprint(for: $0) == fingerprint
        }), let originalEpisodeID = copy.episodeId else { return nil }
        let cache = try await database.cachedEpisodesForSeriesDownloads(mediaID: mediaID, episodeIDs: [originalEpisodeID])
        guard let file = PlayerSavedEpisode(download: copy, cachedEpisodes: cache),
              file.episode.seasonNumber == from.season,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: file.fileName,
                for: .init(season: from.season, episode: file.episode.episodeNumber)) != nil,
              let interval = try await DownloadPlaybackPolicy.combinedSuccessorInterval(in: copy, from: from, to: target)
        else { return nil }
        let episodes = try await database.fetchEpisodes(mediaId: mediaID, season: target.season)
        let targetEpisode = episodes.first {
            $0.episodeNumber == target.episode
                && (EpisodePlaybackCoordinate(episodeID: $0.id).map { $0 == target } ?? true)
        } ?? ManualEpisodeFallbackPolicy.episode(mediaID: mediaID, coordinate: target)
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        var candidate = PlayerSessionRequest.NextEpisodeCandidate(episode: targetEpisode)
        candidate.savedFile = .init(file, combinedSuccessor: .init(predecessor: from, interval: interval))
        return candidate
    }

    func preferSavedCopy(for next: PlayerSessionRequest.NextEpisodeCandidate,
                         mediaID: String) async throws -> PlayerSessionRequest.NextEpisodeCandidate {
        guard let target = EpisodePlaybackCoordinate(season: next.seasonNumber, episode: next.episodeNumber),
              let downloaded = try await downloadedEpisode(at: target, mediaID: mediaID,
                                                            allowsSavedChoice: true) else { return next }
        // Preserve catalog artwork/title when it describes this exact episode
        // ID. Otherwise use the verified local copy's coordinate and identity.
        guard next.episodeId == downloaded.episodeId else { return downloaded }
        var retained = next
        retained.savedFile = downloaded.savedFile
        retained.requiresDownloadChoice = downloaded.requiresDownloadChoice
        return retained
    }

    private func downloadedEpisode(at target: EpisodePlaybackCoordinate,
                                   mediaID: String, allowsSavedChoice: Bool) async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
        let generation = dataMutationGeneration
        try Task.checkCancellation()
        guard !isResettingAllData else { throw CancellationError() }
        let rows = try await database.playableSeriesDownloads(mediaID: mediaID, directory: managedDownloadsDirectory,
            coordinate: target)
        let cache = try await database.cachedEpisodesForSeriesDownloads(mediaID: mediaID, episodeIDs: rows.compactMap(\.episodeId))
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        let files = rows.compactMap { row -> PlayerSavedEpisode? in
            guard let file = PlayerSavedEpisode(download: row, cachedEpisodes: cache),
                  file.episode.seasonNumber == target.season, file.episode.episodeNumber == target.episode else { return nil }
            return file
        }
        guard let first = files.first else { return nil }
        if files.count == 1 {
            var candidate = PlayerSessionRequest.NextEpisodeCandidate(episode: first.episode)
            candidate.savedFile = .init(first)
            return candidate
        }

        // A position by itself cannot break the tie between two cuts. If
        // progress is unavailable, the local editions are still selectable.
        var matched: PlayerSavedEpisode?
        if allowsSavedChoice,
           (try? await settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false)) == false {
            let episodes = files.map(\.episode)
            let checkpoints = try? await database.fetchEpisodePlaybackStates(mediaId: mediaID,
                episodeIDs: episodes.map(\.id), catalogEpisodes: episodes)
            let bookmarked = files.filter { file in
                guard let fingerprint = file.downloadedCopyFingerprint, let history = checkpoints?[file.episode.id],
                      history.downloadedCopyFingerprint == fingerprint else { return false }
                return WatchProgressResumePolicy.resumeTime(for: history) != nil
            }
            if bookmarked.count == 1,
               (try? await settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false)) == false {
                matched = bookmarked.first
            }
        }
        try Task.checkCancellation()
        guard generation == dataMutationGeneration, !isResettingAllData else { throw CancellationError() }
        var candidate = PlayerSessionRequest.NextEpisodeCandidate(episode: (matched ?? first).episode)
        if let matched {
            candidate.savedFile = .init(matched, requiresResume: true)
        } else {
            candidate.requiresDownloadChoice = true
        }
        return candidate
    }

    /// Keep scene recreation on the continued episode without changing its opaque identity.
    func retainContinuedPlayerEpisode(
        sessionID: UUID, episode: PlayerSessionRequest.NextEpisodeCandidate, stream: StreamInfo,
        resume: PlayerEpisodeResumeHandoff? = nil, openingChoices: PlayerEpisodeOpeningChoices? = nil
    ) -> Bool {
        guard var session = activePlayerSession, session.id == sessionID,
              !isPlayerSessionClosing(sessionID), !session.isTransportRedactedRestoration,
              session.playbackScope.admits(stream) else { return false }
        session.stream = stream
        session.availableStreams = [stream]
        session.episodeId = episode.episodeId
        session.episodeDisplayTitle = PlayerEpisodeDisplayPolicy.normalized(episode.title)
        session.resumeOnOpen = false
        session.initialDownloadedStart = nil
        session.initialContinueWatchingResume = nil
        if let time = resume?.position(for: stream, episodeID: episode.episodeId) {
            if session.playbackScope == .standard {
                session.initialContinueWatchingResume = time
                session.resumeOnOpen = true
            } else if session.playbackScope == .downloadsOnly {
                session.initialDownloadedStart = .resume(time)
            }
        }
        session.episodeDetails = episode.details?.matching(episode.episodeId)
        session.nextEpisode = nil
        session.pendingNextEpisodeLookup = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
        #if os(visionOS)
        session.openingReserve?.retire()
        session.resumeVersions?.retire()
        session.resumeVersions = nil
        session.openingReserve = resume == nil ? openingChoices?.reserve(for: session, generation: dataMutationGeneration) : nil
        #endif
        activePlayerSession = session
        playerSessionContentRevision &+= 1
        return true
    }

    func retainPlayerEpisodeSuccessor(sessionID: UUID, episodeID: String,
        requested: EpisodePlaybackCoordinate, successor: PlayerSessionRequest.NextEpisodeCandidate?
    ) -> Bool {
        guard var session = activePlayerSession, session.id == sessionID, session.episodeId == episodeID,
              !isPlayerSessionClosing(sessionID), !session.isTransportRedactedRestoration,
              session.pendingNextEpisodeLookup == requested,
              successor.map(session.playbackScope.admits) ?? true else { return false }
        session.pendingNextEpisodeLookup = nil
        session.nextEpisode = successor
        activePlayerSession = session
        return true
    }

    func finishedDownloadCoordinate(sessionID: UUID, episodeID: String, stream: StreamInfo) -> EpisodePlaybackCoordinate? {
        guard let session = activePlayerSession, session.id == sessionID, session.episodeId == episodeID,
              session.playbackScope == .downloadsOnly, session.playbackScope.admits(stream),
              session.stream == stream, !isPlayerSessionClosing(sessionID), !isResettingAllData,
              !session.isTransportRedactedRestoration else { return nil }
        let parsed = EpisodePlaybackCoordinate(episodeID: episodeID)
        let detail = session.episodeDetails?.matching(episodeID)?.playbackCoordinate
        if let parsed, let detail, parsed != detail { return nil }
        return detail ?? parsed
    }

    /// Checking an ended episode can publish a new offer, never choose a cut or start playback.
    func recheckFinishedDownloadSuccessor(sessionID: UUID, episodeID: String, stream: StreamInfo,
                                          ownsCheck: () -> Bool) async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
        let generation = dataMutationGeneration
        guard let coordinate = finishedDownloadCoordinate(sessionID: sessionID, episodeID: episodeID, stream: stream),
              let session = activePlayerSession else { throw CancellationError() }
        func currentSession() throws -> PlayerSessionRequest {
            try Task.checkCancellation()
            guard ownsCheck(), dataMutationGeneration == generation,
                  finishedDownloadCoordinate(sessionID: sessionID, episodeID: episodeID, stream: stream) == coordinate,
                  let current = activePlayerSession, current.mediaId == session.mediaId,
                  current.pendingNextEpisodeLookup == nil, current.nextEpisode == nil else { throw CancellationError() }
            return current
        }
        _ = try currentSession()
        let next = try await successorForPlayingEpisode(coordinate, mediaId: session.mediaId, imdbId: nil, tmdbId: nil,
            title: session.mediaTitle, year: nil, fromDownload: true, playingDownload: stream,
            scope: .downloadsOnly, playingEpisodeID: episodeID)
        var current = try currentSession()
        if let next, current.playbackScope.admits(next) {
            current.nextEpisode = next
            activePlayerSession = current
            return next
        }
        return nil
    }

    func discardRetainedCombinedSuccessor(sessionID: UUID, episodeID: String?, predecessor: EpisodePlaybackCoordinate) {
        guard var session = activePlayerSession, session.id == sessionID, session.episodeId == episodeID,
              !isPlayerSessionClosing(sessionID), !session.isTransportRedactedRestoration,
              session.nextEpisode?.savedFile?.combinedSuccessor?.predecessor == predecessor else { return }
        session.nextEpisode = nil
        session.pendingNextEpisodeLookup = predecessor
        activePlayerSession = session
    }
}
