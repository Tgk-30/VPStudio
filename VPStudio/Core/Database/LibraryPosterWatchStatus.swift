import Foundation
import GRDB

enum LibraryPosterWatchStatus: Equatable, Sendable {
    case inProgress(fraction: Double?)
    case watched(isEpisode: Bool)

    var fraction: Double? {
        if case .inProgress(let fraction) = self { return fraction }
        return nil
    }

    var label: String {
        switch self {
        case .inProgress:
            if let fraction, fraction.isFinite, (0.01..<1).contains(fraction) {
                return "\(Int(fraction * 100))% watched"
            }
            return "In progress"
        case .watched(let isEpisode):
            return isEpisode ? "Episode watched" : "Watched"
        }
    }

    var symbol: String {
        switch self {
        case .inProgress: "clock"
        case .watched: "checkmark.circle.fill"
        }
    }

    static func latest(for history: WatchHistory, type: MediaType) -> Self? {
        guard history.hasFiniteNumericValues else { return nil }
        if history.isCompleted || history.progressPercent >= PlayerWatchProgressPolicy.completionThreshold {
            return .watched(isEpisode: type == .series)
        }
        guard WatchProgressResumePolicy.resumeTime(for: history) != nil else { return nil }
        return .inProgress(fraction: history.duration > 0 ? history.progressPercent : nil)
    }
}

struct LibraryPosterActivity: Equatable, Sendable {
    let status: LibraryPosterWatchStatus
    let episode: LibraryPosterEpisode?

    init?(savedID: String, history: WatchHistory, type: MediaType, cachedEpisode: Episode?) {
        guard let status = LibraryPosterWatchStatus.latest(for: history, type: type) else { return nil }
        self.status = status
        episode = type == .series ? LibraryPosterEpisode(savedID: savedID, history: history,
            status: status, cachedEpisode: cachedEpisode) : nil
    }
}

/// The poster needs a guide destination, not a retained stream or a copy of History.
struct LibraryPosterEpisode: Equatable, Sendable {
    let savedID: String
    let episodeID: String
    let coordinate: EpisodePlaybackCoordinate
    let summary: String
    let shortSummary: String

    fileprivate init?(savedID: String, history: WatchHistory, status: LibraryPosterWatchStatus, cachedEpisode: Episode?) {
        guard let id = history.episodeId, !id.isEmpty else { return nil }
        // Use the same strict ID grammar as Details. Opaque IDs need an
        // exact, series-owned cache match, never a number from a filename.
        let cached = cachedEpisode.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
        guard let coordinate = EpisodePlaybackCoordinate(episodeID: id) ?? cached else { return nil }
        self.coordinate = coordinate
        self.savedID = savedID
        episodeID = id
        switch status {
        case .inProgress:
            let remaining = history.remainingSeconds(at: history.progress)
            summary = ContinueWatchingCardPolicy.remainingLabel(seconds: remaining) ?? "In progress"
            shortSummary = remaining.map { $0 < 60 } == true ? "<1 min left" : summary
        case .watched:
            summary = history.isSiblingEpisodeMark == nil ? "Watched" : "Marked watched"
            shortSummary = summary
        }
    }

    func destination(for title: MediaPreview) -> MediaPreview? {
        guard title.type == .series, title.id == savedID else { return nil }
        var preview = title
        preview.episodeId = episodeID
        preview.seasonNumber = coordinate.season
        preview.episodeNumber = coordinate.episode
        preview.episodeTitle = nil
        preview.episodeStillPath = nil
        preview.requestsExactGuideSeason = false
        return preview
    }
}

/// Project only each saved title's latest playback, not a global history page.
/// A series badge describes its last episode, not completion of the show.
enum LibraryPosterWatchRead {
    static func fetch(in db: Database, savedIDs: [String], metadata: [String: MediaItem]) throws -> [String: LibraryPosterActivity] {
        let latest = try latestRecords(in: db, savedIDs: savedIDs, metadata: metadata)
        let episodes = try DatabaseManager.readOpaqueHistoryEpisodes(Array(latest.values), in: db)
        var result: [String: LibraryPosterActivity] = [:]
        for (id, row) in latest {
            guard let type = metadata[id]?.type else { continue }
            result[id] = LibraryPosterActivity(savedID: id, history: row, type: type, cachedEpisode: episodes[row.id])
        }
        return result
    }

    static func latestRecords(
        in db: Database, savedIDs: [String], metadata: [String: MediaItem]
    ) throws -> [String: WatchHistory] {
        var scopes: [MediaType: [String: Set<String>]] = [:]
        for id in Set(savedIDs) {
            try Task.checkCancellation()
            guard let item = metadata[id], let aliases = aliases(for: id, item: item) else { continue }
            scopes[item.type, default: [:]][id] = aliases
        }
        guard !scopes.isEmpty else { return [:] }

        // Bind each kind's aliases as one JSON array. This keeps one indexed
        // history read even for thousands of titles, without a parameter per
        // alias. Bare IMDb IDs can occur in both scopes; keep their rows apart.
        var queries: [String] = []
        var arguments: StatementArguments = []
        for (type, titles) in scopes {
            try Task.checkCancellation()
            let ids = titles.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            arguments += [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)]
            let kind: String
            if type == .movie {
                kind = "episodeId IS NULL"
            } else {
                kind = "episodeId IS NOT NULL AND TRIM(episodeId) <> '' AND \(WatchHistory.seriesPositionSQL)"
                arguments += [WatchProgressResumePolicy.minimumEpisodeResumeSeconds]
            }
            queries.append("""
                SELECT latest.* FROM json_each(?) AS wanted
                JOIN watch_history latest ON latest.id = (
                    SELECT h.id FROM watch_history h
                    WHERE h.mediaId = wanted.value AND \(kind)
                    ORDER BY h.watchedAt DESC, h.id DESC LIMIT 1
                )
                """)
        }
        let rows = try WatchHistory.fetchCursor(db, sql: queries.joined(separator: " UNION ALL "), arguments: arguments)
        var latest: [MediaType: [String: WatchHistory]] = [:]
        while let row = try rows.next() {
            try Task.checkCancellation()
            latest[row.episodeId == nil ? .movie : .series, default: [:]][row.mediaId] = row
        }
        var result: [String: WatchHistory] = [:]
        for (type, titles) in scopes {
            guard let byAlias = latest[type] else { continue }
            for (id, aliases) in titles {
                guard let row = aliases.compactMap({ byAlias[$0] }).max(by: precedes) else { continue }
                result[id] = row
            }
        }
        return result
    }

    private static func precedes(_ lhs: WatchHistory, _ rhs: WatchHistory) -> Bool {
        if lhs.watchedAt != rhs.watchedAt { return lhs.watchedAt < rhs.watchedAt }
        return lhs.id < rhs.id
    }

    private static func aliases(for savedID: String, item: MediaItem) -> Set<String>? {
        let ids = savedID == item.id ? [savedID] : [savedID, item.id]
        var result = Set<String>()
        for raw in ids {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            if let type = MediaType.allCases.first(where: { id.hasPrefix("\($0.rawValue)-") }), type != item.type {
                return nil
            }
            if let imdb = IMDbIdentifierPolicy.appScopedID(in: id) {
                result.formUnion([id, imdb, "imdb-\(imdb)", "omdb-\(imdb)",
                    "\(item.type.rawValue)-imdb-\(imdb)", "\(item.type.rawValue)-omdb-\(imdb)"])
            } else if let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: id) {
                // TMDb movie and TV numbers overlap; do not use a bare number
                // as evidence for the displayed title's activity.
                result.insert("\(item.type.rawValue)-tmdb-\(tmdb)")
            } else {
                result.insert(id)
            }
        }
        if let tmdb = item.tmdbId, tmdb > 0 {
            result.insert("\(item.type.rawValue)-tmdb-\(tmdb)")
        }
        return result
    }
}
