import Foundation

/// Matches the desktop server's preview schema, but sends only the fields
/// required to identify the shows being checked. No library or history
/// records, artwork URLs, ratings, or user notes are uploaded.
struct YAWFCalendarSeries: Codable, Sendable {
    let id: String
    let type: MediaType
    let title: String
    let tmdbId: Int

    init(tmdbId: Int, title: String) {
        id = "tmdb-\(tmdbId)"
        type = .series
        // The server's schema counts UTF-16 code units, not graphemes.
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var bounded = ""
        var remaining = 300
        for character in trimmed {
            let length = String(character).utf16.count
            guard length <= remaining else { break }
            bounded.append(character)
            remaining -= length
        }
        self.title = bounded.isEmpty ? id : bounded
        self.tmdbId = tmdbId
    }
}

struct YAWFCalendarEpisodeRequest: Encodable {
    let series: [YAWFCalendarSeries]
}

enum YAWFReleaseCalendar {
    // Contract of the YAWF /api/calendar/upcoming route. It is a wire
    // batch size, not a cap on the number of shows a viewer follows.
    static let maximumSeriesPerRequest = 30

    static func load(provider: YAWFCatalogProvider, followed: [MediaPreview], includeEpisodes: Bool, includeMovies: Bool,
                     onSeriesBatch: (@MainActor @Sendable ([ReleaseCalendarSeriesResult]) -> Void)?) async throws -> ReleaseCalendarSnapshot {
        let series = includeEpisodes ? ReleaseCalendarPolicy.uniqueFollowedSeries(followed) : []
        var snapshot = ReleaseCalendarSnapshot(followedSeriesCount: series.count)
        if includeMovies {
            do {
                snapshot.entries = try await movieReleases(access: provider.access).map {
                    ReleaseCalendarEntry(media: $0.media, date: $0.date, movieSource: $0.source)
                }
            } catch {
                try checkForAuthorityChange(error)
                snapshot.failedLookups += 1
            }
        }
        for start in stride(from: 0, to: series.count, by: maximumSeriesPerRequest) {
            try Task.checkCancellation()
            let batch = Array(series[start..<min(start + maximumSeriesPerRequest, series.count)])
            let results = try await episodeBatch(batch, provider: provider)
            try Task.checkCancellation()
            for result in results {
                snapshot.entries.append(contentsOf: result.snapshot.entries)
                snapshot.failedLookups += result.snapshot.failedLookups
            }
            await onSeriesBatch?(results)
        }
        try Task.checkCancellation()
        snapshot.entries = ReleaseCalendarPolicy.orderedUnique(snapshot.entries)
        return snapshot
    }

    static func movieReleases(access: YAWFCatalogAccess) async throws -> [CalendarMovieRelease] {
        let response: Movies = try await access.read(.calendarMovies)
        guard response.releases.count <= 250 else { throw YAWFStreamError.invalidResponse }
        return try response.releases.map { row in
            guard row.movie.type == .movie,
                  let date = ReleaseCalendarDay(rawValue: row.releaseDate),
                  let source = CalendarMovieRelease.Source(rawValue: row.source) else { throw YAWFStreamError.invalidResponse }
            return CalendarMovieRelease(media: try row.movie.preview(), date: date, source: source)
        }
    }

    private static func episodeBatch(_ media: [MediaPreview], provider: YAWFCatalogProvider) async throws -> [ReleaseCalendarSeriesResult] {
        var ids: [Int: Int] = [:]
        for start in stride(from: 0, to: media.count, by: ReleaseCalendarPolicy.maximumConcurrentLookups) {
            try Task.checkCancellation()
            let outcomes = try await withThrowingTaskGroup(of: (Int, Int?).self) { group in
                for index in start..<min(start + ReleaseCalendarPolicy.maximumConcurrentLookups, media.count) {
                    let preview = media[index]
                    group.addTask {
                        if let id = preview.tmdbId, id > 0 { return (index, id) }
                        if let id = MetadataProviderIdentifierPolicy.tmdbID(from: preview.id) { return (index, id) }
                        do {
                            let id = try await provider.getDetail(id: preview.id, type: .series).tmdbId
                            return (index, id.flatMap { $0 > 0 ? $0 : nil })
                        } catch {
                            try checkForAuthorityChange(error)
                            return (index, nil)
                        }
                    }
                }
                var values: [(Int, Int?)] = []
                for try await result in group { values.append(result) }
                return values
            }
            for (index, id) in outcomes { ids[index] = id }
        }
        try Task.checkCancellation()

        var refs: [YAWFCalendarSeries] = []
        var seen = Set<Int>()
        for (index, title) in media.enumerated() {
            if let id = ids[index], seen.insert(id).inserted {
                refs.append(.init(tmdbId: id, title: title.title))
            }
        }
        var entries: [Int: [EpisodeRelease]] = [:]
        var batchFailed = false
        if !refs.isEmpty {
            do {
                let response: Episodes = try await provider.access.read(.calendarEpisodes(refs))
                guard response.episodes.count <= 6_000 else { throw YAWFStreamError.invalidResponse }
                for row in response.episodes {
                    guard row.series.type == .series, seen.contains(row.series.tmdbId),
                          row.series.id == "tmdb-\(row.series.tmdbId)",
                          row.seasonNumber > 0, row.seasonNumber <= 200,
                          EpisodePlaybackCoordinate(season: row.seasonNumber, episode: row.episodeNumber) != nil,
                          (row.title?.utf8.count ?? 0) <= 320,
                          ReleaseCalendarDay(rawValue: row.airDate) != nil else { throw YAWFStreamError.invalidResponse }
                    entries[row.series.tmdbId, default: []].append(row)
                }
            } catch {
                try checkForAuthorityChange(error)
                // Do not use even the apparently valid preceding rows from
                // a response which didn't match the requested identities.
                entries.removeAll()
                batchFailed = true
            }
        }
        try Task.checkCancellation()
        return media.enumerated().map { index, preview in
            guard let id = ids[index], !batchFailed else {
                return .init(media: preview, snapshot: .init(failedLookups: 1))
            }
            let rows = (entries[id] ?? []).compactMap { row -> ReleaseCalendarEntry? in
                guard let day = ReleaseCalendarDay(rawValue: row.airDate) else { return nil }
                let episode = Episode(id: "\(id)-s\(row.seasonNumber)e\(row.episodeNumber)", mediaId: preview.id,
                    seasonNumber: row.seasonNumber, episodeNumber: row.episodeNumber, title: row.title, airDate: row.airDate)
                return ReleaseCalendarEntry(media: preview, date: day, episode: episode)
            }
            return .init(media: preview, snapshot: .init(entries: ReleaseCalendarPolicy.orderedUnique(rows)), resolvedTMDbID: id)
        }
    }

    private static func checkForAuthorityChange(_ error: any Error) throws {
        if error is YAWFCatalogError { throw error }
        if Task.isCancelled || error is CancellationError { throw CancellationError() }
    }

    private struct MovieRelease: Decodable {
        let movie: YAWFCatalogProvider.Title
        let releaseDate: String
        let source: String
    }

    private struct EpisodeRelease: Decodable {
        let series: YAWFCalendarSeries
        let seasonNumber: Int
        let episodeNumber: Int
        let title: String?
        let airDate: String
    }

    private struct Movies: Decodable { let releases: [MovieRelease] }
    private struct Episodes: Decodable { let episodes: [EpisodeRelease] }
}
