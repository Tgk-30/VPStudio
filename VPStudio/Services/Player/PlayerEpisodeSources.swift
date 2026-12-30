import Foundation

struct PlaybackSourceQuery: Sendable {
    let imdbID: String?
    let type: MediaType
    let season: Int?
    let episode: Int?
    let title: String
    let year: Int?
    var catalogOriginalTitle: String? = nil
    var episodeAirYear: Int? = nil
    /// A release word sent with a title search ("3D"). It narrows what the
    /// indexer returns; it is not part of the title a release has to prove.
    var searchTag: String? = nil

    var text: String {
        text(for: title)
    }

    private func text(for title: String) -> String {
        let title = searchTag.map { "\(title) \($0)" } ?? title
        if type == .series, let season, let episode {
            return title + String(format: " S%02dE%02d", season, episode)
        }
        return year.map { title + " \($0)" } ?? title
    }

    struct VerifiedReleaseProbe: Sendable {
        let title: String
        fileprivate let query: PlaybackSourceQuery
        fileprivate let trustedTitleTokens: [[Substring]]
        fileprivate let releaseYear: Int

        func matches(_ release: String) -> Bool {
            query.releaseEvidence(release, titles: trustedTitleTokens, releaseYear: releaseYear,
                                  requiresReleaseYear: query.type == .movie) == .matches
        }
    }

    /// One alternate title for an otherwise empty server response. Every
    /// returned row must still prove the specific episode or film year.
    func verifiedServerReleaseProbe() -> VerifiedReleaseProbe? {
        guard type == .movie || hasExactEpisode,
              !Self.folded(title).split(whereSeparator: Self.isSeparator).isEmpty else { return nil }
        let catalog = TitleSearchQueryPolicy.verifiedReleaseAliases(imdbID: imdbID, type: type, year: year)
        let aliases = catalogSpellings(known: catalog?.titles ?? [])
        guard let releaseYear = year ?? catalog?.year, (1888...2100).contains(releaseYear),
              let alternate = Self.releaseSpellings([title] + aliases).dropFirst().first else { return nil }
        return .init(title: alternate.title, query: self,
                     trustedTitleTokens: Self.releaseSpellings(aliases).map(\.tokens), releaseYear: releaseYear)
    }

    private var hasExactEpisode: Bool {
        type == .series && season.map { $0 >= 0 } == true && episode.map { $0 > 0 } == true
    }

    private func catalogSpellings(known: [String]) -> [String] {
        guard year.map({ (1888...2100).contains($0) }) == true, type == .movie || hasExactEpisode,
              let original = MediaItem.normalizedCatalogOriginalTitle(catalogOriginalTitle) else { return known }
        return known + [original]
    }

    /// Fall back after this provider's miss, not after every provider has missed.
    /// The targeted request can legitimately omit episode tokens; text search
    /// must bring its own title and episode evidence.
    func lookup(
        byID: (String) async throws -> [TorrentResult],
        byTitle: (String) async throws -> [TorrentResult]
    ) async throws -> [TorrentResult] {
        try await lookupReleases(byID: byID, byCatalogTitle: { try await byTitle(text(for: $0)) })
    }

    /// A catalog searches titles, not release names. Keep the selected
    /// episode and year separate until the adapter builds its stream request.
    func lookupReleases(
        byID: (String) async throws -> [TorrentResult],
        byCatalogTitle: (String) async throws -> [TorrentResult]
    ) async throws -> [TorrentResult] {
        try Task.checkCancellation()
        var primaryFailure: Error?
        if let imdbID {
            do {
                let rows = try await byID(imdbID)
                try Task.checkCancellation()
                let matched = rows.filter(allowsEpisode)
                if !matched.isEmpty { return matched }
            } catch is CancellationError { throw CancellationError() }
            catch { primaryFailure = error }
        }
        let catalog = TitleSearchQueryPolicy.verifiedReleaseAliases(imdbID: imdbID, type: type, year: year)
        let spellings = Self.releaseSpellings([title] + catalogSpellings(known: catalog?.titles ?? []))
        let titles = spellings.map(\.tokens)
        let releaseYear = year ?? catalog?.year
        var titleFailure: Error?
        // Keep the original deadline and send a second spelling only after
        // this indexer returned no defensible match for the selected episode.
        for spelling in spellings.prefix(3) {
            try Task.checkCancellation()
            do {
                let rows = try await byCatalogTitle(spelling.title)
                try Task.checkCancellation()
                let matched = rows.compactMap { verifiedRelease($0, titles: titles, releaseYear: releaseYear) }
                if !matched.isEmpty { return matched }
            } catch is CancellationError { throw CancellationError() }
            catch { titleFailure = titleFailure ?? error }
        }
        if let titleFailure { throw primaryFailure ?? titleFailure }
        return []
    }

    private func allowsEpisode(_ row: TorrentResult) -> Bool {
        guard type == .series, let season, let episode else { return true }
        guard EpisodeTokenMatcher.matchesIfPresent(title: row.title, season: season, episode: episode) else { return false }
        guard let file = row.explicitDirectVideoFileName else { return true }
        return EpisodeTokenMatcher.fileClaim(title: file, season: season, episode: episode) != .conflicts
    }

    private func verifiedRelease(_ row: TorrentResult, titles: [[Substring]], releaseYear: Int?) -> TorrentResult? {
        guard allowsEpisode(row) else { return nil }
        let listing = releaseEvidence(row.title, titles: titles, releaseYear: releaseYear)
        guard listing != .conflicts else { return nil }
        guard let file = row.explicitDirectVideoFileName else { return listing == .matches ? row : nil }
        let video = releaseEvidence(file, titles: titles, releaseYear: releaseYear,
                                    requiresReleaseYear: listing != .matches && type == .movie && releaseYear != nil)
        guard video != .conflicts else { return nil }
        if listing == .matches { return row }
        guard video == .matches else { return nil }

        // Only the file identified this version. Give the picker and its
        // accessibility actions a name without displaying a URL component.
        var named = row
        var parts = [title]
        if type == .series, let season, let episode {
            parts.append(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: file) ?? "S\(season) E\(episode)")
        } else if let releaseYear {
            parts.append(String(releaseYear))
        }
        let label = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let generic = ["", "instant", "direct", "cached", "stremio stream"]
        if !generic.contains(label.lowercased()), !titles.contains(Self.folded(label).split(whereSeparator: Self.isSeparator)) {
            parts.append(label)
        }
        named.title = parts.joined(separator: " · ")
        return named
    }

    private static func releaseSpellings(_ titles: [String]) -> [(title: String, tokens: [Substring])] {
        var seen = Set<[Substring]>()
        return titles.compactMap { title in
            let tokens = folded(title).split(whereSeparator: isSeparator)
            return !tokens.isEmpty && seen.insert(tokens).inserted ? (title, tokens) : nil
        }
    }

    private enum ReleaseEvidence { case unverified, matches, conflicts }

    private func releaseEvidence(_ title: String, titles: [[Substring]], releaseYear: Int?,
                                 requiresReleaseYear: Bool = false) -> ReleaseEvidence {
        var core = Self.folded(title)[...]
        var evidence = ReleaseEvidence.unverified
        // Most scene names start with the title. Some carry bracketed
        // release groups first. Try as written before skipping a group so
        // a genuine bracketed title, such as [REC], still matches.
        for _ in 0...4 {
            let releaseTokens = core.split(whereSeparator: Self.isSeparator)
            for tokens in titles where releaseTokens.starts(with: tokens) {
                let suffix = releaseTokens.dropFirst(tokens.count)
                if matchesReleaseSuffix(suffix, in: core, releaseYear: releaseYear, requiresReleaseYear: requiresReleaseYear) {
                    return .matches
                }
                // A bare title or quality badge can be incomplete. Another
                // adaptation or spinoff with its own episode is contradictory.
                if suffix.contains(where: { $0.count == 4 && (1888...2100).contains(Int($0) ?? 0) })
                    || (type == .series && EpisodeTokenMatcher.context(fromQuery: title) != nil) {
                    evidence = .conflicts
                }
            }
            let trimmed = core.drop(while: \.isWhitespace)
            guard trimmed.first == "[", let end = trimmed.firstIndex(of: "]") else { break }
            core = trimmed[trimmed.index(after: end)...]
        }
        return evidence
    }

    private func matchesReleaseSuffix(_ suffix: ArraySlice<Substring>, in core: Substring, releaseYear: Int?,
                                      requiresReleaseYear: Bool) -> Bool {
        var rest = suffix
        var sawYear = false
        var requiresReleaseYear = requiresReleaseYear
        while let next = rest.first {
            if type == .series, let season, let episode,
               EpisodeTokenMatcher.matchesLeadingToken(in: core[next.startIndex...], season: season, episode: episode) {
                return true
            }
            if next.count == 4, let encodedYear = Int(next), (1888...2100).contains(encodedYear) {
                let matchesEpisodeAirYear = hasExactEpisode && episodeAirYear == encodedYear
                guard !sawYear, releaseYear == nil || releaseYear == encodedYear || matchesEpisodeAirYear else { return false }
                sawYear = true
                rest = rest.dropFirst()
            } else if let layout = Self.stereoLayoutTags.first(where: { rest.starts(with: $0) }),
                      suffix.contains("3d") || !Self.stereoTagsThatAreAlsoWords.contains(next) {
                // "Saw 3D" is also a film. Only the year can tell a 3D copy
                // of this film from another film named with the same word.
                if type == .movie, releaseYear != nil { requiresReleaseYear = true }
                rest = rest.dropFirst(layout.count)
            } else if let qualifier = Self.releaseQualifiers.first(where: { rest.starts(with: $0) }) {
                rest = rest.dropFirst(qualifier.count)
            } else {
                // Words that still look like title text (Part Two, The
                // Movie, Trailer, etc.) are not an encoding boundary.
                guard type != .series || season == nil || episode == nil else { return false }
                return (!requiresReleaseYear || sawYear)
                    && (Self.encodingTags.contains(next) || Self.splitEncodingTags.contains { rest.starts(with: $0) })
            }
        }
        return (!requiresReleaseYear || sawYear) && (type != .series || season == nil || episode == nil)
    }

    private static func isSeparator(_ character: Character) -> Bool { !character.isLetter && !character.isNumber }

    private static func folded(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    // Use exact tokens (not the ranking parser's substring checks). A
    // bounded list of meaningful prefixes is safer than stripping every
    // word after the first occurrence of the requested title.
    private static let encodingTags: Set<Substring> = [
        "2160p", "1080p", "1080i", "720p", "540p", "480p", "360p", "4k", "uhd", "sd",
        "bluray", "bdrip", "brrip", "webdl", "webrip", "hdrip", "dvdrip", "hdtv", "remux",
        "h264", "h265", "x264", "x265", "avc", "hevc", "av1", "vp9", "xvid", "divx",
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "m2ts", "ts", "mpg", "mpeg", "wmv"
    ]
    private static let splitEncodingTags: [[Substring]] = [
        ["web", "dl"], ["web", "rip"], ["blu", "ray"], ["dvd", "rip"], ["h", "264"], ["h", "265"]
    ]
    // A 3D layout is how the film was encoded, not more of its title. Bare
    // "ou" and "tab" are also words, so they count only straight after "3d".
    private static let stereoLayoutTags: [[Substring]] = [
        ["3d", "ou"], ["3d", "tab"], ["3d"],
        ["half", "sbs"], ["h", "sbs"], ["full", "sbs"], ["half", "ou"], ["h", "ou"], ["full", "ou"],
        ["hsbs"], ["fsbs"], ["sbs"], ["hou"], ["fou"], ["htab"], ["ftab"]
    ]
    // "Pierrot le Fou" is a title. These count as layouts only in a name
    // that also says 3D.
    private static let stereoTagsThatAreAlsoWords: Set<Substring> = ["hou", "fou", "htab", "ftab"]
    private static let releaseQualifiers: [[Substring]] = [
        ["director", "s", "cut"], ["directors", "cut"], ["final", "cut"],
        ["extended", "cut"], ["extended", "edition"], ["theatrical", "cut"], ["dual", "audio"],
        ["extended"], ["theatrical"], ["remastered"], ["imax"], ["unrated"], ["uncut"],
        ["proper"], ["repack"], ["multi"], ["dubbed"], ["subbed"], ["vostfr"],
        ["english"], ["french"], ["truefrench"], ["german"], ["italian"], ["spanish"],
        ["japanese"], ["korean"], ["hindi"], ["latino"]
    ]
}

typealias PlaybackSourceBatchHandler = @Sendable ([TorrentResult]) async -> Void
typealias PlaybackSourceCacheResults = [String: (CacheStatus, DebridServiceType)]
typealias PlaybackSourceCacheBatchHandler = @Sendable (PlaybackSourceCacheResults) async -> Void

/// Read-only availability work shared by Detail and Up Next. Callers own
/// their queues and foreground deadlines; at most one slow flight is hedged.
struct PlaybackSourceCacheFlights {
    static let batchSize = 20
    // Give the first batch, including its backup provider, a head start.
    private static let headStart: Duration = .milliseconds(600)

    private struct Flight {
        let hashes: [String]
        let hedgeAt: ContinuousClock.Instant
        let task: Task<Void, Never>
        let wakeup: Task<Void, Never>?
    }
    private var flights: [UUID: Flight] = [:]

    var isEmpty: Bool { flights.isEmpty }

    func canStart(at now: ContinuousClock.Instant) -> Bool {
        isEmpty || (flights.count == 1 && flights.values.contains { now >= $0.hedgeAt })
    }

    mutating func start(_ hashes: [String], at now: ContinuousClock.Instant, before deadline: ContinuousClock.Instant? = nil,
                        wake: @escaping @Sendable () async -> Void,
                        run: @escaping @Sendable (UUID) async -> Void) {
        let id = UUID()
        let hedgeAt = now + Self.headStart
        let task = Task {
            guard !Task.isCancelled else { return }
            await run(id)
        }
        let wakeup: Task<Void, Never>? = if deadline.map({ hedgeAt < $0 }) ?? true {
            Task {
                do { try await ContinuousClock().sleep(until: hedgeAt) } catch { return }
                guard !Task.isCancelled else { return }
                await wake()
            }
        } else {
            nil
        }
        flights[id] = .init(hashes: hashes, hedgeAt: hedgeAt, task: task, wakeup: wakeup)
    }

    func hashes(for id: UUID) -> [String]? { flights[id]?.hashes }

    @discardableResult
    mutating func finish(_ id: UUID) -> [String]? {
        let flight = flights.removeValue(forKey: id)
        flight?.wakeup?.cancel()
        return flight?.hashes
    }

    mutating func cancelAll() {
        for flight in flights.values {
            flight.task.cancel()
            flight.wakeup?.cancel()
        }
        flights.removeAll()
    }
}

/// Catalog readiness belongs to the exact resolver, not just the hash.
/// Withdrawing it leaves the release available for explicitly chosen actions.
struct PlaybackSourceReadyClaim: Hashable, Sendable {
    let identity: PlaybackSourceIdentity
    let service: String?

    init?(_ source: TorrentResult) {
        guard source.requiresDebridResolution, source.cacheAvailability == .cached else { return nil }
        identity = PlaybackSourceIdentity(source)
        service = source.readyPlaybackServiceName
    }

    @discardableResult
    func withdraw(from source: inout TorrentResult) -> Bool {
        guard PlaybackSourceReadyClaim(source) == self else { return false }
        source.cacheAvailability = .unknown
        // Server rows can carry a separate provider for deliberate transfers.
        if source.resolutionAuthority == .localDebrid { source.cachedOnService = nil }
        source.yawfReadyService = nil
        return true
    }
}

struct ReadyPlaybackModePolicy: Equatable, Sendable {
    let mode: PlayerPlaybackMode
    let allowsExternalPlayback: Bool
    var requiresAppleExpanded = false

    static func forEpisodeContinuation(mode: PlayerPlaybackMode?, requiresAppleExpanded: Bool) -> Self? {
        if requiresAppleExpanded { return .init(mode: .apple, allowsExternalPlayback: false, requiresAppleExpanded: true) }
        return mode.map { .init(mode: $0, allowsExternalPlayback: false) }
    }

    func prefersReadyFile(_ stream: StreamInfo, filters: SourceFilterOptions) -> Bool {
        SourceFilterPolicy.shouldKeepResolved(stream, options: filters) && unavailableMode(for: stream) == nil
    }

    func unavailableMode(for stream: StreamInfo) -> PlayerPlaybackMode? {
        if requiresAppleExpanded {
            return PlayerEngineSelector().admitsAppleExpanded(stream) ? nil : .apple
        }
        if allowsExternalPlayback && ExternalPlayerRouting.supportsURLOnlyHandoff(stream) { return nil }
        return PlayerEngineSelector().engineOrder(for: stream, playbackMode: mode).isEmpty ? mode : nil
    }

    /// Only reject a file whose direct route already supplies the final
    /// filename. Cached torrents and server-owned links must still resolve.
    func unavailableMode(forKnownDirect source: TorrentResult, filters: SourceFilterOptions) -> PlayerPlaybackMode? {
        guard mode == .apple, source.resolutionAuthority == .localDebrid,
              !source.prefersDebridResolutionOverDirectURL, let stream = source.directStreamInfo,
              SourceFilterPolicy.shouldKeepResolved(stream, options: filters) else { return nil }
        return unavailableMode(for: stream)
    }
}

extension TorrentResult {
    var localCacheKey: String? {
        guard resolutionAuthority == .localDebrid, requiresDebridResolution else { return nil }
        return DebridHashValidator.normalizedInfoHash(infoHash) ?? infoHash
    }

    @discardableResult
    mutating func applyLocalCache(_ results: PlaybackSourceCacheResults) -> Bool {
        guard let hash = localCacheKey, let (status, service) = results[hash] else { return false }
        switch status {
        case .cached where cacheAvailability != .cached:
            cacheAvailability = .cached
            cachedOnService = service.rawValue
        case .notCached where cacheAvailability == .unknown:
            cacheAvailability = .notCached
        default:
            return false
        }
        return true
    }
}

struct PlaybackSourceSearch: Sendable {
    let local: any DetailIndexerManaging
    let server: (any DetailYAWFStreamProviding)?

    func search(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler? = nil) async throws -> [TorrentResult] {
        try Task.checkCancellation()
        async let localResult = localSources(query, onBatch: onBatch)
        async let serverResult = serverSources(query, onBatch: onBatch)
        let (local, server) = await (localResult, serverResult)
        try Task.checkCancellation()
        // Preserve local/server order and resolver authority independently of
        // completion order. A failing optional source shouldn't hide good rows.
        let rows = (try? local.get()) ?? []
        let serverRows = (try? server.get()) ?? []
        if !rows.isEmpty || !serverRows.isEmpty { return rows + serverRows }

        // A provider can retire its own request (for example, on a YAWF
        // connection change) without cancelling this title's search. With no
        // usable rows, surface a retry rather than silently clearing Sources.
        var interrupted: [String] = []
        for (result, name) in [(server, "YAWF Server"), (local, "Local indexers")] {
            guard case .failure(let error) = result else { continue }
            guard error is CancellationError else { throw error }
            interrupted.append(name)
        }
        if !interrupted.isEmpty {
            throw IndexerManagerError.incompleteSearch("\(interrupted.joined(separator: " and ")) stopped before finishing.")
        }
        return []
    }

    private func localSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async -> Result<[TorrentResult], Error> {
        do { return .success(try await local.searchSources(query, onBatch: onBatch)) }
        catch { return .failure(error) }
    }

    private func serverSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async -> Result<[TorrentResult], Error> {
        guard let server, query.imdbID != nil else { return .success([]) }
        do {
            return .success(try await server.searchServerSources(query, onBatch: onBatch))
        } catch YAWFStreamError.notEnabled { return .success([]) }
        catch { return .failure(error) }
    }
}

struct PlayerEpisodeSourceSearch: Sendable {
    var local: any DetailIndexerManaging
    var server: any DetailYAWFStreamProviding

    func search(
        _ episode: PlayerSessionRequest.NextEpisodeCandidate, mediaId: String, imdbId: String?, title: String,
        year: Int? = nil, catalogOriginalTitle: String? = nil,
        onBatch: PlaybackSourceBatchHandler? = nil
    ) async throws -> [TorrentResult] {
        let imdb = IMDbIdentifierPolicy.appScopedID(in: imdbId) ?? IMDbIdentifierPolicy.appScopedID(in: mediaId)
        let coordinate = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
        let episodeYear = coordinate != nil && episode.details?.playbackCoordinate == coordinate ? episode.details?.airYear : nil
        let query = PlaybackSourceQuery(imdbID: imdb, type: .series, season: episode.seasonNumber,
                episode: episode.episodeNumber, title: title, year: year, catalogOriginalTitle: catalogOriginalTitle,
                episodeAirYear: episodeYear)
        let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: mediaId, episodeID: episode.episodeId,
                                                   season: episode.seasonNumber, episode: episode.episodeNumber)
        return try await PlaybackSourceSearch(local: local, server: server).search(
            sequel == nil ? query : query.providerQuery, onBatch: onBatch)
    }

}

struct PlayerEpisodeSourceResolver: Sendable {
    var local: any DetailDebridManaging
    var server: any DetailYAWFStreamProviding

    func resolve(
        _ source: TorrentResult, episode: PlayerSessionRequest.NextEpisodeCandidate, mediaId: String,
        route: ReadyPlaybackModePolicy? = nil, filters: SourceFilterOptions = .default,
        confirmedBackupProvider: DebridServiceType? = nil
    ) async throws -> StreamInfo {
        let preferred = source.readyPlaybackServiceName.flatMap(DebridServiceType.init(rawValue:))
        if let confirmedBackupProvider {
            guard source.resolutionAuthority == .localDebrid, source.requiresDebridResolution,
                  source.isCached, preferred == confirmedBackupProvider else {
                throw PlayerEpisodeContinuationError.invalidSource
            }
        }
        if source.resolutionAuthority == .yawfStream {
            return try await server.resolveReadyStream(infoHash: source.infoHash, preferredService: preferred,
                mediaID: mediaId, mediaType: .series, seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber)
        }
        if let direct = source.directPlaybackStream(mediaID: mediaId, type: .series,
            season: episode.seasonNumber, episode: episode.episodeNumber) {
            return direct
        }
        let preference: (@MainActor @Sendable (StreamInfo) -> Bool)?
        if let route, route.mode == .apple {
            preference = { route.prefersReadyFile($0, filters: filters) }
        } else {
            preference = nil
        }
        let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: mediaId, episodeID: episode.episodeId,
                                                   season: episode.seasonNumber, episode: episode.episodeNumber)
        let stream = if let confirmedBackupProvider {
            try await local.resolveConfirmedInstantStream(hash: source.infoHash, service: confirmedBackupProvider,
                magnetURI: source.magnetURI, seasonNumber: sequel ?? episode.seasonNumber, episodeNumber: episode.episodeNumber)
        } else {
            try await local.resolveInstantStream(hash: source.infoHash, preferredService: preferred,
                magnetURI: source.magnetURI, seasonNumber: sequel ?? episode.seasonNumber, episodeNumber: episode.episodeNumber,
                preferringReadyFile: preference)
        }
        if var context = stream.recoveryContext?.borrowingReadyTransfer(mediaID: mediaId, mediaType: .series) {
            if sequel != nil { context.seasonNumber = episode.seasonNumber }
            return stream.withRecoveryContext(context)
        }
        guard confirmedBackupProvider == nil else { throw DebridReadyTransferReference.unavailable }
        guard let recoveryHash = DebridHashValidator.normalizedInfoHash(source.infoHash)
            ?? JSONValueParsing.extractInfoHash(from: source.magnetURI).flatMap(DebridHashValidator.normalizedInfoHash) else { return stream }
        return stream.withRecoveryContext(StreamRecoveryContext(
            infoHash: recoveryHash, preferredService: preferred, magnetURI: source.magnetURI,
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber,
            mediaID: mediaId, mediaType: .series, resolutionAuthority: .localDebrid
        ))
    }

}

enum PlayerDirectSourceResume {
    typealias Search = @Sendable (PlaybackSourceQuery, PlaybackSourceBatchHandler?) async throws -> [TorrentResult]

    static func resolve(_ context: StreamRecoveryContext, query: PlaybackSourceQuery,
                        search: @escaping Search) async throws -> StreamInfo {
        try Task.checkCancellation()
        guard context.directResumeDigest != nil, let mediaID = context.mediaID,
              context.mediaType == query.type, context.seasonNumber == query.season,
              context.episodeNumber == query.episode else { throw DebridReadyTransferReference.unavailable }

        @Sendable func matchingStream(_ rows: [TorrentResult]) -> StreamInfo? {
            for row in rows {
                guard !Task.isCancelled else { return nil }
                if let stream = row.directPlaybackStream(mediaID: mediaID, type: query.type,
                    season: query.season, episode: query.episode), context.matchesDirectResume(stream.recoveryContext) {
                    return stream
                }
            }
            return nil
        }

        // Resume can accept the first exact hit. A slow optional indexer
        // cannot make the viewer wait on the rest of the catalog.
        let (events, continuation) = AsyncStream<Result<StreamInfo, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let task = Task {
            do {
                let rows = try await search(query.providerQuery) { batch in
                    if let match = matchingStream(batch) { continuation.yield(.success(match)) }
                }
                if let match = matchingStream(rows) {
                    continuation.yield(.success(match))
                } else {
                    continuation.yield(.failure(DebridReadyTransferReference.unavailable))
                }
            } catch {
                continuation.yield(.failure(error))
            }
        }
        defer {
            continuation.finish()
            task.cancel()
        }
        var next = events.makeAsyncIterator()
        let result = await next.next()
        try Task.checkCancellation()
        guard let result else { throw DebridReadyTransferReference.unavailable }
        return try result.get()
    }
}
