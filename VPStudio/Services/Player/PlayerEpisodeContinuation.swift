import Foundation

enum PlayerEpisodeContinuationPresentation: Equatable, Sendable {
    case windowed
    case transitioning
    case appleExpanded(UUID)

    var retainsAVPlayer: Bool {
        if case .appleExpanded = self { return true }
        return false
    }

    var retainedPlaybackMode: PlayerPlaybackMode? { retainsAVPlayer ? .apple : nil }

    func owns(_ current: Self) -> Bool { self != .transitioning && self == current }

    func validateSource(_ stream: StreamInfo) throws {
        if retainsAVPlayer && !PlayerEngineSelector().admitsAppleExpanded(stream) {
            throw PlayerEpisodeContinuationError.sourceUnavailableInExpandedView
        }
    }

    @MainActor
    func admitManualSource(_ stream: StreamInfo, ownsSelection: () -> Bool,
                           confirmWindowed: () async -> EmbeddedPlaybackAdmission) async throws {
        try Task.checkCancellation()
        guard self != .transitioning, ownsSelection() else { throw CancellationError() }
        if retainsAVPlayer {
            // Expanded playback must keep its existing AVPlayer regardless
            // of the preset for the next windowed video.
            try validateSource(stream)
            return
        }
        let admission = await confirmWindowed()
        try Task.checkCancellation()
        guard ownsSelection() else { throw CancellationError() }
        switch admission {
        case .allowed: return
        case .unsupported(let mode): throw PlayerEpisodeContinuationError.selectedSourceForPlaybackMode(mode)
        case .sourceChanged: throw DownloadWatchPlaybackError.copyChanged
        case .settingsUnavailable: throw PlayerEpisodeContinuationError.playbackSettingsUnavailable
        case .offline: throw NetworkModeBlockedError()
        case .superseded: throw CancellationError()
        }
    }
}

enum PlayerEpisodeContinuationError: LocalizedError, Equatable {
    case noInstantSource
    case noReadySourceForPlaybackMode(PlayerPlaybackMode)
    case selectedSourceForPlaybackMode(PlayerPlaybackMode)
    case playbackSettingsUnavailable
    case downloadedSourceForPlaybackMode(PlayerPlaybackMode)
    case downloadEditionChoiceRequired
    case retainedSeasonBoundaryChanged
    case sourceUnavailableInExpandedView
    case sourceSearchTimedOut
    case readyLinkTimedOut
    case sourceLookupInterrupted
    case savedResumeSourceUnavailable
    case resumeNeedsMatchingVersion
    case resumePositionUnavailable
    case invalidSource
    case metadataUnavailable

    var isManualSourceAdmissionFailure: Bool {
        switch self {
        case .selectedSourceForPlaybackMode, .playbackSettingsUnavailable, .sourceUnavailableInExpandedView,
             .resumeNeedsMatchingVersion, .resumePositionUnavailable: true
        default: false
        }
    }

    var offersManualRestart: Bool {
        self == .resumeNeedsMatchingVersion || self == .resumePositionUnavailable
    }

    var resolvedFileRejectionMode: PlayerPlaybackMode? {
        switch self {
        case .selectedSourceForPlaybackMode(let mode): mode
        case .sourceUnavailableInExpandedView: .apple
        default: nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .noInstantSource:
            return "No playable cached source was found for this episode. Choose Sources to pick a stream, or retry."
        case .noReadySourceForPlaybackMode(let mode):
            return "No ready source checked could open in \(mode.title). Choose Sources for another copy, or retry."
        case .selectedSourceForPlaybackMode(let mode):
            return "This source can’t open in \(mode.title). Choose another source. Your episode hasn’t changed."
        case .playbackSettingsUnavailable:
            return "Couldn’t read your playback engine. Try again. Your episode hasn’t changed."
        case .downloadedSourceForPlaybackMode(let mode):
            return "This downloaded episode couldn’t open in \(mode.title). Choose Sources for another copy."
        case .downloadEditionChoiceRequired:
            return "More than one version of the next episode is downloaded. Choose the one you want to watch."
        case .retainedSeasonBoundaryChanged:
            return "The saved season order has changed. Choose an episode in Downloads."
        case .sourceUnavailableInExpandedView:
            return "This source can’t open in Apple Expanded View. Choose another source; your episode hasn’t changed."
        case .sourceSearchTimedOut:
            return "Checking sources took too long. No download was started."
        case .readyLinkTimedOut:
            return "A ready link took too long to open. No download was started."
        case .sourceLookupInterrupted:
            return "A source provider stopped before finishing. Retry or choose Sources. No download was started."
        case .savedResumeSourceUnavailable:
            return "The saved copy isn’t ready. Your position is still saved. Retry or choose another source."
        case .resumeNeedsMatchingVersion:
            return "This version doesn’t match your saved position. Choose the saved copy or select Start from Beginning."
        case .resumePositionUnavailable:
            return "The saved position is no longer available. Nothing was opened. Go back to check the episode or select Start from Beginning."
        case .invalidSource:
            return "The next episode source is not playable."
        case .metadataUnavailable:
            return "Episode information is unavailable. Check your metadata settings and retry."
        }
    }
}

/// The in-player picker already verified this episode, file and clock together.
/// Retain the result only for the admitted item, never for a different cut.
struct PlayerEpisodeResumeHandoff {
    let episodeID: String
    let stream: StreamInfo
    let time: TimeInterval

    func position(for stream: StreamInfo, episodeID: String?) -> TimeInterval? {
        guard self.episodeID == episodeID, self.stream == stream,
              self.stream.localCheckpointFingerprint == stream.localCheckpointFingerprint,
              time.isFinite, time > 0 else { return nil }
        return time
    }
}

struct PlayerSavedEpisodePlayback {
    let stream: StreamInfo
    let resume: PlayerEpisodeResumeHandoff?
}

enum PlayerEpisodeSelectionSource {
    case catalog(shownHistory: WatchHistory?)
    case stream(StreamInfo, requiresSavedPosition: Bool)
    case download(PlayerSavedEpisodePlayback)

    var isCatalog: Bool {
        if case .catalog = self { return true }
        return false
    }
}

enum AutomaticPlaybackSourceBudget {
    enum DirectFallbackScope: Sendable {
        case matchingFormat, anyKnownFormat
    }

    static let maximumAttempts = 3
    static let foreground: Duration = .seconds(12)
    static let readyLink: Duration = .seconds(4)
    static let directLinkGrace: Duration = .milliseconds(550)
    static let differentFormatGrace: Duration = .milliseconds(1_250)

    static func canUseDirectFallback(_ candidate: TorrentResult, whileWaitingFor preferred: TorrentResult,
                                     scope: DirectFallbackScope = .matchingFormat) -> Bool {
        guard candidate.resolutionAuthority == .localDebrid, candidate.quality != .unknown,
              !candidate.requiresDebridResolution, let stream = candidate.directStreamInfo else { return false }
        guard !TorrentResult.isStremioDebridResolverURL(stream.streamURL, indexerName: candidate.indexerName) else { return false }
        switch scope {
        case .matchingFormat:
            return candidate.quality == preferred.quality && candidate.codec == preferred.codec
                && candidate.hdr == preferred.hdr && candidate.audio == preferred.audio
        case .anyKnownFormat:
            return true
        }
    }

    static func confirmedBackupProvider(for candidate: TorrentResult, whileWaitingFor preferred: TorrentResult)
        -> DebridServiceType? {
        guard candidate.resolutionAuthority == .localDebrid, preferred.resolutionAuthority == .localDebrid,
              candidate.requiresDebridResolution, preferred.requiresDebridResolution,
              candidate.isCached, preferred.isCached,
              let backup = candidate.readyPlaybackServiceName.flatMap(DebridServiceType.init(rawValue:)),
              let primary = preferred.readyPlaybackServiceName.flatMap(DebridServiceType.init(rawValue:)),
              backup != primary,
              let backupHash = DebridHashValidator.normalizedInfoHash(candidate.infoHash),
              let primaryHash = DebridHashValidator.normalizedInfoHash(preferred.infoHash),
              backupHash != primaryHash,
              candidate.quality != .unknown, candidate.quality == preferred.quality,
              candidate.codec == preferred.codec, candidate.hdr == preferred.hdr, candidate.audio == preferred.audio
        else { return nil }
        return backup
    }

    /// Wait for the result, not for a provider to acknowledge cancellation.
    /// Finishing the local stream also makes a non-cooperative reply inert.
    static func resolveLink<Value: Sendable>(
        until deadline: ContinuousClock.Instant,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw PlayerEpisodeContinuationError.readyLinkTimedOut }
        let (events, updates) = AsyncStream<Result<Value, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let lookup = Task {
            do {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw PlayerEpisodeContinuationError.readyLinkTimedOut }
                updates.yield(.success(try await operation()))
            } catch {
                updates.yield(.failure(error))
            }
            updates.finish()
        }
        let timer = Task {
            do {
                try await ContinuousClock().sleep(until: deadline)
                updates.finish()
            } catch { /* The lookup completed before the deadline. */ }
        }
        defer { updates.finish(); lookup.cancel(); timer.cancel() }
        var iterator = events.makeAsyncIterator()
        let result = await iterator.next()
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline, let result else { throw PlayerEpisodeContinuationError.readyLinkTimedOut }
        return try result.get()
    }
}

struct PlayerSourcePreferences: Sendable {
    var filters: SourceFilterOptions = .default
    var quality: VideoQuality = .hd1080p
    var preferCached = true
    var preferAtmos = true
    var hdr: HDRPreference = .auto

    static func load(settings: SettingsManager) async throws -> Self {
        try await settings.playerSourcePreferences()
    }

    func rankedForAutomaticPlayback(_ sources: [TorrentResult]) -> [TorrentResult] {
        rank(SourceFilterPolicy.filtered(sources, options: filters))
    }

    func rankedForDiscovery(_ sources: [TorrentResult]) -> [TorrentResult] {
        rank(SourceFilterPolicy.discoveryCandidates(sources, options: filters))
    }

    private func rank(_ sources: [TorrentResult]) -> [TorrentResult] {
        TorrentRanking.sort(sources, preferredQuality: quality,
            preferCached: preferCached, preferAtmos: preferAtmos, hdrPreference: hdr, automaticPlayback: true
        )
    }
}

/// Loads successors from real episode metadata, including a cold season boundary.
/// Never invents an episode number when the catalog is missing or unavailable.
struct PlayerEpisodeCatalog: Sendable {
    var episodes: @Sendable (Int) async throws -> [Episode]
    var seasons: @Sendable () async throws -> [Season]
    var seriesAliases: Set<String> = []

    func successor(season: Int, episode: Int) async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
        guard season > 0, let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode) else { return nil }
        let rows = try await episodes(season)
        try Task.checkCancellation()
        // A scoped provider fallback may use a different stable ID. If the
        // current row doesn't match the known aliases, stay with that single
        // returned series instead of trusting unrelated rows from later reads.
        let hasKnownCurrent = rows.contains {
            $0.seasonNumber == season && $0.episodeNumber == episode && seriesAliases.contains($0.mediaId)
        }
        guard let snapshot = EpisodeSuccessorSnapshot(coordinate: coordinate,
            episodes: rows, mediaIDs: hasKnownCurrent ? seriesAliases : nil) else { return nil }

        switch snapshot.withinSeason {
        case .next(let next): return .init(episode: next)
        case .unverified: return nil
        case .checkBoundary:
            guard season < 999 else { return nil }
            let available = try await seasons()
            try Task.checkCancellation()
            guard let nextSeason = snapshot.followingSeason(in: available) else { return nil }
            let nextEpisodes = try await episodes(nextSeason)
            try Task.checkCancellation()
            return snapshot.opener(of: nextSeason, in: nextEpisodes).map { .init(episode: $0) }
        }
    }
}

/// The same orchestration runs with production services and controlled test backends.
/// Automatic continuation only resolves direct or confirmed-cached candidates.
struct PlayerEpisodeContinuation: Sendable {
    typealias Candidate = PlayerSessionRequest.NextEpisodeCandidate
    typealias Discovery = @Sendable (Candidate, @escaping PlaybackSourceBatchHandler) async throws -> [TorrentResult]
    typealias CacheDiscovery = @Sendable ([String], @escaping PlaybackSourceCacheBatchHandler) async throws -> PlaybackSourceCacheResults
    typealias CachedBackup = @Sendable (TorrentResult, Candidate, DebridServiceType) async throws -> StreamInfo

    private let discover: Discovery
    var discoverCache: CacheDiscovery
    var resolveSource: @Sendable (TorrentResult, Candidate) async throws -> StreamInfo
    private let resolveCachedBackup: CachedBackup?

    init(
        search: @escaping @Sendable (Candidate) async throws -> [TorrentResult],
        checkCache: @escaping @Sendable ([String]) async throws -> PlaybackSourceCacheResults,
        resolveSource: @escaping @Sendable (TorrentResult, Candidate) async throws -> StreamInfo
    ) {
        self.init(discover: { episode, _ in try await search(episode) }, checkCache: checkCache, resolveSource: resolveSource)
    }

    init(
        discover: @escaping Discovery,
        checkCache: @escaping @Sendable ([String]) async throws -> PlaybackSourceCacheResults,
        resolveSource: @escaping @Sendable (TorrentResult, Candidate) async throws -> StreamInfo
    ) {
        self.init(discover: discover, discoverCache: { hashes, _ in try await checkCache(hashes) },
                  resolveSource: resolveSource)
    }

    init(
        discover: @escaping Discovery,
        discoverCache: @escaping CacheDiscovery,
        resolveSource: @escaping @Sendable (TorrentResult, Candidate) async throws -> StreamInfo,
        resolveCachedBackup: CachedBackup? = nil
    ) {
        self.discover = discover
        self.discoverCache = discoverCache
        self.resolveSource = resolveSource
        self.resolveCachedBackup = resolveCachedBackup
    }

    private enum DiscoveryEvent: Sendable {
        case batch([TorrentResult])
        case finishedSearch(Result<[TorrentResult], Error>)
        case cachedBatch(UUID, PlaybackSourceCacheResults)
        case finishedProbe(UUID, Result<PlaybackSourceCacheResults, Error>)
        case cacheProbeHeadStartElapsed
        case alternateGraceElapsed(UUID, AutomaticPlaybackSourceBudget.DirectFallbackScope)
        case resolvedLink(UUID, Result<StreamInfo, Error>)
    }

    private struct LinkAttempt {
        let id: UUID
        let source: TorrentResult
        let deadline: ContinuousClock.Instant
        let task: Task<Void, Never>
    }

    struct Selection: Sendable {
        let stream: StreamInfo
        let release: TorrentResult
        let unissued: [TorrentResult]
        let remainingAttempts: Int
    }

    func resolve(next: Candidate, preferences: PlayerSourcePreferences,
                 playbackMode: PlayerPlaybackMode? = nil,
                 requiresAppleExpanded: Bool = false,
                 deadline: ContinuousClock.Instant = ContinuousClock.now + AutomaticPlaybackSourceBudget.foreground,
                 perLinkBudget: Duration = AutomaticPlaybackSourceBudget.readyLink,
                 readSourceFilters: (@Sendable () async throws -> SourceFilterOptions)? = nil) async throws -> StreamInfo {
        try await resolveSelection(next: next, preferences: preferences, playbackMode: playbackMode,
            requiresAppleExpanded: requiresAppleExpanded, deadline: deadline, perLinkBudget: perLinkBudget,
            readSourceFilters: readSourceFilters).stream
    }

    func resolveSelection(next: Candidate, preferences: PlayerSourcePreferences, playbackMode: PlayerPlaybackMode?,
                          requiresAppleExpanded: Bool, keepAlternatives: Bool = false,
                          deadline: ContinuousClock.Instant = ContinuousClock.now + AutomaticPlaybackSourceBudget.foreground,
                          perLinkBudget: Duration = AutomaticPlaybackSourceBudget.readyLink,
                          readSourceFilters: (@Sendable () async throws -> SourceFilterOptions)? = nil) async throws -> Selection {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw PlayerEpisodeContinuationError.sourceSearchTimedOut }
        // A prior URL/hash is not evidence that the next episode is cached.
        // Each transition owns its query and cache work; neither is allowed to
        // hold up a ready result or publish after the request returns.
        let (events, updates) = AsyncStream<DiscoveryEvent>.makeStream()
        let deadlineTask = Task {
            do {
                try await ContinuousClock().sleep(until: deadline)
                updates.finish()
            } catch { /* The episode request already ended. */ }
        }
        let searchTask = Task {
            do {
                let final = try await discover(next) { rows in
                    if !Task.isCancelled, !rows.isEmpty { updates.yield(.batch(rows)) }
                }
                updates.yield(.finishedSearch(.success(final)))
            } catch {
                updates.yield(.finishedSearch(.failure(error)))
            }
        }
        var probes = PlaybackSourceCacheFlights()
        var preferredLink: LinkAttempt?
        var alternateLink: LinkAttempt?
        var alternateGraceTask: Task<Void, Never>?
        defer {
            updates.finish()
            deadlineTask.cancel()
            searchTask.cancel()
            probes.cancelAll()
            preferredLink?.task.cancel()
            alternateLink?.task.cancel()
            alternateGraceTask?.cancel()
        }

        let routePolicy = ReadyPlaybackModePolicy.forEpisodeContinuation(mode: playbackMode,
            requiresAppleExpanded: requiresAppleExpanded)
        var pool = CandidatePool()
        var searchFinished = false
        var searchFailure: Error?
        var resolutionFailure: Error?
        var unavailableMode: PlayerPlaybackMode?
        var readyLinkTimedOut = false
        var providerInterrupted = false
        var attempted = Set<PlaybackSourceIdentity>()
        var directScope: AutomaticPlaybackSourceBudget.DirectFallbackScope?

        func startLink(_ source: TorrentResult, until linkDeadline: ContinuousClock.Instant,
                       using confirmedProvider: DebridServiceType? = nil) -> LinkAttempt {
            let id = UUID()
            attempted.insert(PlaybackSourceIdentity(source))
            let task = Task {
                do {
                    let stream = try await AutomaticPlaybackSourceBudget.resolveLink(until: linkDeadline) {
                        let stream: StreamInfo
                        if let confirmedProvider {
                            guard let resolveCachedBackup else { throw PlayerEpisodeContinuationError.invalidSource }
                            stream = try await resolveCachedBackup(source, next, confirmedProvider)
                        } else {
                            stream = try await resolveSource(source, next)
                        }
                        try Task.checkCancellation()
                        guard PlayerStreamURLPolicy.isLaunchable(stream) else {
                            throw PlayerEpisodeContinuationError.invalidSource
                        }
                        // Recheck inside the ready-link budget, before the
                        // reply can win against another ready candidate.
                        let filters = try await readSourceFilters?() ?? preferences.filters
                        try Task.checkCancellation()
                        guard SourceFilterPolicy.shouldKeep(source, options: filters),
                              SourceFilterPolicy.shouldKeepResolved(stream, options: filters) else {
                            if filters != preferences.filters { throw SourceFilterError.excluded }
                            throw PlayerEpisodeContinuationError.invalidSource
                        }
                        return stream
                    }
                    updates.yield(.resolvedLink(id, .success(stream)))
                } catch {
                    updates.yield(.resolvedLink(id, .failure(error)))
                }
            }
            return .init(id: id, source: source, deadline: linkDeadline, task: task)
        }

        discovery: for await event in events {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { break }
            // These events come from independent children. A provider can
            // cancel its own request (e.g. on connection change) without
            // cancelling Next Episode or invalidating its siblings.
            switch event {
            case .batch(let rows):
                pool.receive(rows, preferences: preferences, routePolicy: routePolicy)
            case .finishedSearch(let result):
                searchFinished = true
                switch result {
                case .success(let rows):
                    pool.receive(rows, preferences: preferences, routePolicy: routePolicy)
                case .failure(let error) where Self.isProviderInterruption(error):
                    providerInterrupted = true
                case .failure(let error):
                    searchFailure = error
                }
            case .cachedBatch(let id, let hits):
                guard let hashes = probes.hashes(for: id) else { continue discovery }
                pool.assess(hits, requested: hashes)
            case .finishedProbe(let id, let result):
                guard let hashes = probes.finish(id) else { continue discovery }
                switch result {
                case .success(let cache):
                    pool.assess(cache, requested: hashes)
                case .failure(let error) where Self.isProviderInterruption(error):
                    providerInterrupted = true
                case .failure:
                    break
                }
            case .cacheProbeHeadStartElapsed:
                break
            case .alternateGraceElapsed(let id, let scope):
                guard preferredLink?.id == id else { continue discovery }
                directScope = scope
            case .resolvedLink(let id, let result):
                let release: TorrentResult
                if let link = preferredLink, link.id == id {
                    release = link.source
                    preferredLink = nil
                    alternateGraceTask?.cancel()
                    alternateGraceTask = nil
                    directScope = nil
                } else if let link = alternateLink, link.id == id {
                    release = link.source
                    alternateLink = nil
                } else {
                    continue discovery
                }
                switch result {
                case .success(let stream):
                    if let mode = routePolicy?.unavailableMode(for: stream) {
                        unavailableMode = mode
                    } else {
                        // A failed or still-pending link already spent its
                        // attempt. Capture only the ready rows we have now;
                        // never delay Next for the rest of the search.
                        let left = AutomaticPlaybackSourceBudget.maximumAttempts - attempted.count
                        let keep = keepAlternatives && playbackMode == .apple && !requiresAppleExpanded && left > 0
                        let unissued = keep ? pool.readySources(preferences: preferences).filter {
                            !attempted.contains(PlaybackSourceIdentity($0))
                        } : []
                        return Selection(stream: stream, release: release, unissued: unissued, remainingAttempts: left)
                    }
                case .failure(let error) where Self.isProviderInterruption(error):
                    providerInterrupted = true
                case .failure(PlayerEpisodeContinuationError.readyLinkTimedOut):
                    readyLinkTimedOut = true
                case .failure(let error):
                    resolutionFailure = error
                }
            }

            // Keep consuming discovery while the preferred provider link is
            // pending. Prefer an admitted direct file. A same-format cache
            // hit on a different provider may also use the one backup slot.
            let now = ContinuousClock.now
            let hasPendingLink = preferredLink != nil || alternateLink != nil
            if hasPendingLink {
                guard let directScope, let preferredLink, alternateLink == nil,
                      attempted.count < AutomaticPlaybackSourceBudget.maximumAttempts, now < preferredLink.deadline
                else { continue }
                let alternatives = pool.readySources(preferences: preferences)
                    .filter { !attempted.contains(PlaybackSourceIdentity($0)) }
                if let direct = alternatives.first(where: {
                    AutomaticPlaybackSourceBudget.canUseDirectFallback($0, whileWaitingFor: preferredLink.source,
                        scope: directScope)
                }) {
                    alternateLink = startLink(direct, until: preferredLink.deadline)
                    continue
                }
                if resolveCachedBackup != nil {
                    for candidate in alternatives {
                        guard let provider = AutomaticPlaybackSourceBudget.confirmedBackupProvider(
                            for: candidate, whileWaitingFor: preferredLink.source) else { continue }
                        alternateLink = startLink(candidate, until: preferredLink.deadline, using: provider)
                        continue discovery
                    }
                }
                // After the grace period, check availability while we wait
                // only if there is no known-ready backup. This doesn't start
                // another provider link or resolve an unconfirmed source.
                guard alternatives.isEmpty else { continue }
            } else {
                if attempted.count == AutomaticPlaybackSourceBudget.maximumAttempts || now >= deadline { break }
                if let source = pool.readySources(preferences: preferences).first(where: {
                    !attempted.contains(PlaybackSourceIdentity($0))
                }) {
                    let link = startLink(source, until: min(deadline, now + perLinkBudget))
                    preferredLink = link
                    let grace = now + AutomaticPlaybackSourceBudget.directLinkGrace
                    if source.requiresDebridResolution, grace < link.deadline,
                       attempted.count < AutomaticPlaybackSourceBudget.maximumAttempts {
                        let id = link.id
                        let broaderGrace = now + AutomaticPlaybackSourceBudget.differentFormatGrace
                        let linkDeadline = link.deadline
                        alternateGraceTask = Task {
                            do {
                                try await ContinuousClock().sleep(until: grace)
                                updates.yield(.alternateGraceElapsed(id, .matchingFormat))
                                if broaderGrace < linkDeadline {
                                    try await ContinuousClock().sleep(until: broaderGrace)
                                    updates.yield(.alternateGraceElapsed(id, .anyKnownFormat))
                                }
                            } catch { /* The preferred attempt ended. */ }
                        }
                    }
                    continue
                }
            }
            if probes.canStart(at: now) {
                let hashes = pool.nextProbe()
                if !hashes.isEmpty {
                    probes.start(hashes, at: now, before: deadline, wake: {
                        updates.yield(.cacheProbeHeadStartElapsed)
                    }) { id in
                        do {
                            let cache = try await discoverCache(hashes) { hits in
                                if !Task.isCancelled { updates.yield(.cachedBatch(id, hits)) }
                            }
                            updates.yield(.finishedProbe(id, .success(cache)))
                        } catch {
                            updates.yield(.finishedProbe(id, .failure(error)))
                        }
                    }
                } else if !hasPendingLink && probes.isEmpty && searchFinished { break }
            }
        }
        try Task.checkCancellation()
        if readyLinkTimedOut || (preferredLink != nil || alternateLink != nil) {
            throw PlayerEpisodeContinuationError.readyLinkTimedOut
        }
        if ContinuousClock.now >= deadline { throw PlayerEpisodeContinuationError.sourceSearchTimedOut }
        if let mode = unavailableMode ?? pool.unavailableDirectMode {
            throw requiresAppleExpanded ? PlayerEpisodeContinuationError.sourceUnavailableInExpandedView
                : PlayerEpisodeContinuationError.noReadySourceForPlaybackMode(mode)
        }
        throw resolutionFailure ?? searchFailure ?? (providerInterrupted
            ? PlayerEpisodeContinuationError.sourceLookupInterrupted : .noInstantSource)
    }

    private static func isProviderInterruption(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private struct CandidatePool {
        private static let maximumCandidates = 60
        private static let maximumProbedHashes = 60
        private var sources: [TorrentResult] = []
        private var probed = Set<String>()
        private var assessments: PlaybackSourceCacheResults = [:]

        private(set) var unavailableDirectMode: PlayerPlaybackMode?

        mutating func receive(_ rows: [TorrentResult], preferences: PlayerSourcePreferences,
                              routePolicy: ReadyPlaybackModePolicy?) {
            let normalized = rows.map { source in
                var source = source
                if source.requiresDebridResolution, let hash = DebridHashValidator.normalizedInfoHash(source.infoHash) {
                    source.infoHash = hash
                }
                source.applyLocalCache(assessments)
                return source
            }
            var seen = Set<PlaybackSourceIdentity>()
            var admitted: [TorrentResult] = []
            for source in preferences.rankedForDiscovery(sources + normalized) {
                // Discard known refusals before enforcing the pool limit; a
                // usable lower-ranked copy should still have a chance.
                if let mode = routePolicy?.unavailableMode(forKnownDirect: source, filters: preferences.filters) {
                    unavailableDirectMode = mode
                    continue
                }
                guard seen.insert(PlaybackSourceIdentity(source)).inserted else { continue }
                admitted.append(source)
                if admitted.count == Self.maximumCandidates { break }
            }
            sources = admitted
        }

        func readySources(preferences: PlayerSourcePreferences) -> [TorrentResult] {
            preferences.rankedForAutomaticPlayback(sources.filter(\.isInstantPlaybackCandidate))
        }

        mutating func nextProbe() -> [String] {
            let batchSize = min(PlaybackSourceCacheFlights.batchSize, Self.maximumProbedHashes - probed.count)
            guard batchSize > 0 else { return [] }
            var hashes: [String] = []
            for source in sources where source.cacheAvailability == .unknown {
                guard let key = source.localCacheKey, let hash = DebridHashValidator.normalizedInfoHash(key),
                      probed.insert(hash).inserted else { continue }
                hashes.append(hash)
                if hashes.count == batchSize { break }
            }
            return hashes
        }

        mutating func assess(_ cache: PlaybackSourceCacheResults, requested: [String]) {
            let requested = Set(requested)
            let accepted = cache.filter { requested.contains($0.key) }
            assessments.merge(accepted) { prior, _ in prior }
            for index in sources.indices { sources[index].applyLocalCache(accepted) }
        }
    }
}
