import Foundation

/// A server without a verified viewer must never fall back to device bookmarks.
enum SeriesGuideScope: Equatable, Sendable {
    case device, profile(YAWFGuideViewer), unavailable

    static func resolve(_ access: YAWFCatalogAccess?, opensGuide: Bool = true) async -> Self {
        guard let access else { return .device }
        guard opensGuide, let viewer = try? await access.client.guideViewer(for: access) else { return .unavailable }
        return .profile(viewer)
    }
}

/// Browsing position is not watch progress: choosing an episode must not mark it watched.
struct SeriesViewingPosition: Codable, Equatable, Sendable {
    // Mark Watched writes a one-second completion marker, not a playhead.
    static let minimumPlayedSeconds: Double = 1

    var seasonNumber: Int
    var episodeNumber: Int?
    var episodeID: String?
    var updatedAt: Date

    var isValid: Bool {
        seasonNumber >= 0 && seasonNumber <= 9_999
            && (episodeNumber.map { $0 > 0 && $0 <= 100_000 } ?? true)
            && (episodeID.map { !$0.isEmpty && $0.count <= 512 && episodeNumber != nil } ?? true)
            && updatedAt.timeIntervalSince1970.isFinite
    }

    func episode(in episodes: [Episode]) -> Episode? {
        guard isValid, let episodeNumber else { return nil }
        return SeriesEpisodeCatalogMatch.episode(in: episodes, id: episodeID, season: seasonNumber,
            number: episodeNumber, allowsCoordinateFallback: true)
    }

    static func latest(saved: Self?, history: WatchHistory?, catalogEpisode: Episode? = nil) -> Self? {
        let saved = saved.flatMap { $0.isValid ? $0 : nil }
        guard let history, hasPlaybackProgress(history), let episodeID = history.episodeId else { return saved }
        if let saved, saved.updatedAt > history.watchedAt { return saved }
        let parsed = EpisodePlaybackCoordinate(episodeID: episodeID).map { ($0.season, $0.episode) }
        let cached: (Int, Int)? = catalogEpisode.flatMap { item in
            guard item.id == episodeID else { return nil }
            return Self.coordinate(season: item.seasonNumber, episode: item.episodeNumber)
        }
        let coordinate = parsed ?? cached ?? recoveryCoordinate(history)
            ?? (saved?.episodeID == episodeID ? Self.coordinate(season: saved?.seasonNumber, episode: saved?.episodeNumber) : nil)
        guard let coordinate else { return saved }
        let watched = Self(seasonNumber: coordinate.0, episodeNumber: coordinate.1,
                           episodeID: episodeID, updatedAt: history.watchedAt)
        guard watched.isValid else { return saved }
        return watched
    }

    static func hasPlaybackProgress(_ history: WatchHistory) -> Bool {
        history.hasFiniteNumericValues && history.viewedSeconds > minimumPlayedSeconds
    }

    private static func recoveryCoordinate(_ history: WatchHistory) -> (Int, Int)? {
        guard let json = history.recoveryContextJSON,
              let context = try? JSONDecoder().decode(StreamRecoveryContext.self, from: Data(json.utf8)),
              context.mediaID == nil || context.mediaID == history.mediaId,
              context.mediaType == nil || context.mediaType == .series else { return nil }
        // Old records may only have a source hint. This is a browsing
        // position, not authorization to resolve a stream from the hint.
        return Self.coordinate(season: context.seasonNumber, episode: context.episodeNumber)
    }

    private static func coordinate(season: Int?, episode: Int?) -> (Int, Int)? {
        guard let season, let episode, (0...9_999).contains(season), (1...100_000).contains(episode) else { return nil }
        return (season, episode)
    }
}

enum SeriesLastWatchedRead: Equatable, Sendable {
    case guest, noHistory, unverified
    case episode(SeriesLastWatchedEpisode)
}

/// The actual watch and privacy authority come from the same database read.
/// A newer season-only bookmark is deliberately not an input here.
struct SeriesLastWatchedEpisode: Equatable, Sendable {
    let history: WatchHistory
    let coordinate: EpisodePlaybackCoordinate
    let authority: PlaybackTrackingAuthority

    init?(history: WatchHistory, cachedEpisode: Episode?, authority: PlaybackTrackingAuthority) {
        guard let id = history.episodeId, !id.isEmpty,
              let position = SeriesViewingPosition.latest(saved: nil, history: history, catalogEpisode: cachedEpisode),
              let number = position.episodeNumber,
              let coordinate = EpisodePlaybackCoordinate(season: position.seasonNumber, episode: number) else { return nil }
        if let cachedEpisode {
            guard cachedEpisode.seasonNumber == coordinate.season, cachedEpisode.episodeNumber == coordinate.episode else { return nil }
        }
        self.history = history
        self.coordinate = coordinate
        self.authority = authority
    }

    func episode(in rows: [Episode], seriesIDs: Set<String>) -> Episode? {
        guard let id = history.episodeId else { return nil }
        let key = IMDbIdentifierPolicy.canonicalEpisodeID(from: id) ?? id
        func onCoordinate(_ row: Episode) -> Bool {
            row.seasonNumber == coordinate.season && row.episodeNumber == coordinate.episode
        }
        func hasExactID(_ row: Episode) -> Bool {
            (IMDbIdentifierPolicy.canonicalEpisodeID(from: row.id) ?? row.id) == key
        }
        let candidates = rows.filter { onCoordinate($0) || hasExactID($0) }
        guard candidates.count == 1, let row = candidates.first, !row.id.isEmpty, onCoordinate(row),
              seriesIDs.contains(row.mediaId) else { return nil }
        // A legacy S/E-only checkpoint has no opaque episode ID to match,
        // but must still identify one unambiguous row of this exact series.
        return hasExactID(row) || EpisodePlaybackCoordinate(episodeID: id) == coordinate ? row : nil
    }
}

/// An explicit resume route must not fall through to another saved/browsed episode.
struct DetailEpisodeSelectionTarget {
    let id: String?
    let coordinate: EpisodePlaybackCoordinate?
    let preferredSeason: Int?
    let isExplicit: Bool
    let requestsExactSeason: Bool
    let catalogMatch: EpisodeOtherSeasonSearch.Target?
    private let suppliedEpisodeNumber: Int?
    private let contradictsEncodedCoordinate: Bool
    private let hasConfirmedCachedIdentity: Bool

    init(preview: MediaPreview, cachedEpisode: Episode?) {
        catalogMatch = nil
        let episodeID = IMDbIdentifierPolicy.canonicalEpisodeID(from: preview.episodeId) ?? preview.episodeId
        self.id = episodeID
        isExplicit = episodeID != nil || preview.episodeNumber != nil
        requestsExactSeason = !isExplicit && preview.requestsExactGuideSeason && preview.seasonNumber != nil
        let parsed = episodeID.flatMap(EpisodePlaybackCoordinate.init(episodeID:))
        let cached: EpisodePlaybackCoordinate? = cachedEpisode.flatMap { episode in
            guard SeriesEpisodeCatalogMatch.canonicalID(episode.id) == episodeID else { return nil }
            return EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
        }
        let supplied: EpisodePlaybackCoordinate? = if let season = preview.seasonNumber, let episode = preview.episodeNumber {
            EpisodePlaybackCoordinate(season: season, episode: episode)
        } else { nil }
        func agreesWithCard(_ coordinate: EpisodePlaybackCoordinate) -> Bool {
            (preview.seasonNumber.map { $0 == coordinate.season } ?? true)
                && (preview.episodeNumber.map { $0 == coordinate.episode } ?? true)
        }
        // The card's explicit coordinate directs the lookup. Cached metadata
        // may complete a partial request, but must not redirect it.
        let requestedCoordinate = supplied ?? (parsed ?? cached).flatMap { agreesWithCard($0) ? $0 : nil }
        coordinate = requestedCoordinate
        preferredSeason = preview.seasonNumber ?? requestedCoordinate?.season
        suppliedEpisodeNumber = preview.episodeNumber
        contradictsEncodedCoordinate = parsed.map { !agreesWithCard($0) } ?? false
        hasConfirmedCachedIdentity = cached != nil && cached == requestedCoordinate
    }

    init(catalogMatch: EpisodeOtherSeasonSearch.Target) {
        self.catalogMatch = catalogMatch
        id = catalogMatch.episodeID
        coordinate = catalogMatch.coordinate
        preferredSeason = catalogMatch.coordinate.season
        isExplicit = true
        requestsExactSeason = false
        suppliedEpisodeNumber = nil
        contradictsEncodedCoordinate = false
        hasConfirmedCachedIdentity = false
    }

    func episode(in episodes: [Episode], season: Int) -> Episode? {
        guard !contradictsEncodedCoordinate, preferredSeason == nil || preferredSeason == season else { return nil }
        // A named result is an exact catalog row, not just a season/episode
        // number issued before the destination season loaded.
        if let catalogMatch { return catalogMatch.episode(in: episodes) }
        // An opaque ID can use a replacement only when the series-scoped
        // cache proved that exact ID at the same coordinate. A card's number
        // alone doesn't prove a different ID is the requested episode.
        let allowsCoordinateFallback = coordinate.map { coordinate in
            id == nil || hasConfirmedCachedIdentity || id.flatMap(EpisodePlaybackCoordinate.init(episodeID:)) == coordinate
        } ?? false
        return SeriesEpisodeCatalogMatch.episode(in: episodes, id: id, season: season,
            number: coordinate?.episode ?? suppliedEpisodeNumber, allowsCoordinateFallback: allowsCoordinateFallback)
    }
}

private enum SeriesEpisodeCatalogMatch {
    static func canonicalID(_ id: String) -> String {
        IMDbIdentifierPolicy.canonicalEpisodeID(from: id) ?? id
    }

    static func episode(in rows: [Episode], id: String?, season: Int, number: Int?,
                        allowsCoordinateFallback: Bool) -> Episode? {
        func fits(_ row: Episode) -> Bool {
            !row.id.isEmpty && row.seasonNumber == season && (number.map { $0 == row.episodeNumber } ?? true)
        }
        if let id {
            let canonical = canonicalID(id)
            let identified = rows.filter { canonicalID($0.id) == canonical }
            if !identified.isEmpty {
                // A moved or duplicated ID is contradictory, not a missing
                // ID that can be recovered by the number alone.
                guard identified.count == 1, let exact = identified.first, fits(exact) else { return nil }
                return exact
            }
        }
        guard allowsCoordinateFallback, number != nil else { return nil }
        let numbered = rows.filter(fits)
        return numbered.count == 1 ? numbered.first : nil
    }
}
