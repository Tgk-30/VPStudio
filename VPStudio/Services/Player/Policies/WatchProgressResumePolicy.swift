import Foundation

enum WatchProgressResumePolicy {
    enum SavedSource: Equatable {
        case download
        case readyTransfer
        case directLink
    }

    static let minimumResumeSeconds: TimeInterval = 15
    // Up Next can open a new episode only moments before the viewer leaves.
    // Use the same threshold in Home, Details, the player and Downloads.
    static let minimumEpisodeResumeSeconds: TimeInterval = 1
    static let minimumContinueWatchingFraction = 0.02

    static func savedSource(for history: WatchHistory?) -> SavedSource? {
        guard let history, resumeTime(for: history) != nil else { return nil }
        if history.downloadedCopyFingerprint != nil { return .download }
        if history.savedDirectPlaybackContext != nil { return .directLink }
        if history.savedReadyTransfer != nil { return .readyTransfer }
        return nil
    }

    static func resumeTime(for history: WatchHistory?) -> TimeInterval? {
        guard let history, !history.isCompleted else { return nil }
        guard history.hasFiniteNumericValues else { return nil }

        guard history.progress.isFinite, history.duration.isFinite else { return nil }

        let progress = max(0, history.progress)
        let duration = max(0, history.duration)
        let isEpisode = history.episodeId?.isEmpty == false
        if let interval = history.episodeInterval {
            guard interval.contains(progress),
                  history.viewedSeconds >= minimumEpisodeResumeSeconds,
                  history.progressPercent < PlayerWatchProgressPolicy.completionThreshold else { return nil }
            return progress
        }
        guard progress >= (isEpisode ? minimumEpisodeResumeSeconds : minimumResumeSeconds) else { return nil }

        if duration > 0 {
            let completion = progress / duration
            // Past the completion threshold the title counts as watched, so don't offer a
            // resume point — start it over instead. Kept in sync with auto-watched + the
            // Continue Watching filter via the single PlayerWatchProgressPolicy constant.
            if completion >= PlayerWatchProgressPolicy.completionThreshold {
                return nil
            }
        }

        // A resumable checkpoint is already below the completion boundary
        // when a duration is known. A fixed end buffer would rewind short
        // videos and collapse distinct saves into the same timestamp.
        return progress
    }

    /// Whether the engine should be re-seeked to a freshly-loaded resume target
    /// after returning from a suspended/inactive scene phase.
    ///
    /// Returns `false` when there is no persisted resume point. Otherwise it only
    /// returns `true` only when the engine is *behind* the persisted point by more
    /// than `tolerance` seconds — the signal that the underlying player reset (for
    /// example, back to 0 after a doff/don or wake). An engine already ahead of the
    /// last persisted checkpoint must never be rewound on activation.
    static func shouldReseek(
        persistedResume: TimeInterval?,
        engineCurrentTime: TimeInterval,
        tolerance: TimeInterval = 2
    ) -> Bool {
        guard let persistedResume,
              persistedResume.isFinite,
              engineCurrentTime.isFinite else {
            return false
        }
        return persistedResume - engineCurrentTime > max(0, tolerance)
    }
}

/// Use the same persisted identity lookup for playback and the pre-handoff
/// decision so a stale Details label cannot hand a resumable title away.
enum PlaybackResumeCheckpointLookup {
    static func history(
        in database: DatabaseManager,
        mediaID: String,
        episodeID: String?,
        catalogEpisode: Episode?,
        afterSubmittedWrites queue: PlaybackCheckpointQueue? = nil
    ) async throws -> WatchHistory? {
        let deadline = ContinuousClock.now + PlayerPlaybackSettingsRead.budget
        try await queue?.settleSubmittedWrites(for: .init(mediaID: mediaID, episodeID: episodeID),
                                               catalogEpisode: catalogEpisode, in: database)
        // The final SQLite read gets only the time left after the prior
        // window's save, not a second full wait.
        do {
            return try await PlayerPlaybackSettingsRead.value(until: deadline) {
                guard let episodeID else { return try await database.fetchMoviePlaybackCheckpoint(mediaID: mediaID) }
                let states = try await database.fetchEpisodePlaybackStates(
                    mediaId: mediaID, episodeIDs: [episodeID], catalogEpisodes: catalogEpisode.map { [$0] } ?? [])
                return states[episodeID]
            }
        } catch let error as URLError where error.code == .timedOut {
            throw ContinueWatchingResumeError.historyUnavailable
        }
    }

    /// An unread position is not an empty position. Only publish a result
    /// (or a recoverable read error) to the source that still owns the lookup.
    @MainActor
    static func currentPlayerHistory(
        for stream: StreamInfo, ownsLookup: @escaping @MainActor () -> Bool,
        onWaiting: (@MainActor () -> Void)? = nil,
        read: () async throws -> WatchHistory?
    ) async throws -> WatchHistory? {
        func requireOwnership() throws {
            try Task.checkCancellation()
            guard ownsLookup() else { throw CancellationError() }
        }
        try requireOwnership()
        let notice = onWaiting.map { show in
            Task { @MainActor in
                try await Task.sleep(for: .milliseconds(400))
                try Task.checkCancellation()
                if ownsLookup() { show() }
            }
        }
        defer { notice?.cancel() }
        let history: WatchHistory?
        do {
            history = try await read()
        } catch {
            // A storage operation can itself report cancellation. Only a
            // cancelled or replaced player should abandon startup silently.
            try requireOwnership()
            throw ContinueWatchingResumeError.historyUnavailable
        }
        try requireOwnership()
        guard let history, history.matchesPlaybackCopy(stream) else { return nil }
        return history
    }
}

enum ContinueWatchingResumeError: LocalizedError, Equatable {
    case checkpointChanged
    case checkpointUnconfirmed
    case historyUnavailable
    case readyLinkTimedOut
    case savedSourceUnavailable
    case savedDownloadUnavailable
    case downloadLibraryUnavailable
    case playbackModeUnavailable(PlayerPlaybackMode)
    case playbackSettingsUnavailable
    case offline
    /// A film from Sources. Nil: where it is was never kept.
    case source(SourceIssue?)

    var sourceFailure: SavedResumeSourceFailure? {
        switch self {
        case .readyLinkTimedOut: .timedOut
        case .savedSourceUnavailable: .unavailable
        case .savedDownloadUnavailable: .missingDownload
        case .downloadLibraryUnavailable: .downloadLibraryUnavailable
        case .playbackModeUnavailable(let mode): .unsupported(mode)
        case .playbackSettingsUnavailable: .settingsUnavailable
        case .source(let issue): .source(issue)
        case .checkpointChanged, .checkpointUnconfirmed, .historyUnavailable, .offline: nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .checkpointChanged: "The saved position changed. Check the updated card and try again."
        case .checkpointUnconfirmed: "Couldn’t confirm the saved position. Nothing started. Try again."
        case .historyUnavailable: "Couldn’t read the saved position. Try again."
        case .readyLinkTimedOut: "The saved source took too long to open. Your position is still saved."
        case .savedSourceUnavailable: "The saved source couldn’t be opened. Your position is still saved."
        case .savedDownloadUnavailable: "The original download isn’t available. Your position is still saved."
        case .downloadLibraryUnavailable: "Couldn’t check downloaded copies. No other source was opened. Try again."
        case .playbackModeUnavailable(let mode): "\(mode.title) can’t open this saved copy. Your position is still saved."
        case .playbackSettingsUnavailable: "Playback settings couldn’t be read. Your position is still saved."
        case .source(let issue): SavedResumeSourceFailure.source(issue).guidance
        case .offline: "Streaming is turned off in Offline mode. Your position is still saved, and downloads still play."
        }
    }
}

enum SavedResumeSourceFailure: Equatable {
    case timedOut
    case unavailable
    case noReadyCopy
    case historyUnavailable
    case missingDownload
    case downloadLibraryUnavailable
    case unsupported(PlayerPlaybackMode)
    case settingsUnavailable
    case source(SourceIssue?)

    var title: String {
        switch self {
        case .timedOut: "Saved source took too long"
        case .unavailable: "Couldn’t open the saved source"
        case .noReadyCopy: "No saved copy is ready"
        case .historyUnavailable: "Couldn’t read the saved position"
        case .missingDownload: "Original download isn’t available"
        case .downloadLibraryUnavailable: "Couldn’t check downloaded copies"
        case .unsupported(let mode): "\(mode.title) can’t open this saved copy"
        case .settingsUnavailable: "Couldn’t read the playback engine"
        case .source(nil): "Open this film in Sources"
        case .source: "Couldn’t open this film"
        }
    }

    var guidance: String? {
        switch self {
        case .unsupported: "Try a different engine, then retry the same copy."
        case .noReadyCopy: "Open Details for this episode or title to choose a ready source."
        case .missingDownload: "Restore the original download to resume, or open Details to choose another copy."
        case .downloadLibraryUnavailable: "Retry to check the same video. No other source was opened."
        case .source(let issue): issue.map { $0.errorDescription } ?? "VPStudio has no saved place for this film. Open it in Sources, and next time resume its newest entry."
        case .timedOut, .unavailable, .settingsUnavailable, .historyUnavailable: nil
        }
    }

    /// A film from Sources has no title page to choose another copy on.
    var opensSources: Bool {
        if case .source = self { return true }
        return false
    }

    var offersEngineSettings: Bool {
        if case .unsupported = self { return true }
        return false
    }

    var positionStatus: String {
        self == .historyUnavailable ? "Nothing started. Try checking the same video again."
            : "Your position is still saved."
    }

    func retryTitle(isStartingOver: Bool) -> String {
        if isStartingOver { return "Retry Start Over" }
        return self == .noReadyCopy ? "Check Again" : "Retry Resume"
    }
}

struct SavedResumeSourceNotice: Equatable {
    let rowID: String
    let failure: SavedResumeSourceFailure
    var restartHistory: WatchHistory? = nil
}
