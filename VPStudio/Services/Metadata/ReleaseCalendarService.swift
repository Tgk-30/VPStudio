import Foundation

struct ReleaseCalendarSnapshot: Sendable {
    var entries: [ReleaseCalendarEntry] = []
    var failedLookups = 0
    var followedSeriesCount = 0
    var omittedSeriesCount = 0
}

struct ReleaseCalendarSeriesResult: Sendable {
    let media: MediaPreview
    let snapshot: ReleaseCalendarSnapshot
    var resolvedTMDbID: Int? = nil
}

enum ReleaseCalendarService {
    private enum Job: Sendable {
        case movies(CalendarMovieRelease.Source)
        case series(MediaPreview)
    }

    static func load(provider: any MetadataProvider, followed: [MediaPreview], today: ReleaseCalendarDay,
                     includeEpisodes: Bool = true, includeMovies: Bool = true,
                     onSeriesBatch: (@MainActor @Sendable ([ReleaseCalendarSeriesResult]) -> Void)? = nil) async throws -> ReleaseCalendarSnapshot {
        guard provider.supportsReleaseCalendar else { throw MetadataProviderError.unsupportedIdentifier("release-calendar") }
        if let server = provider as? YAWFCatalogProvider {
            return try await YAWFReleaseCalendar.load(provider: server, followed: followed, includeEpisodes: includeEpisodes,
                includeMovies: includeMovies, onSeriesBatch: onSeriesBatch)
        }
        let selected = includeEpisodes ? ReleaseCalendarPolicy.uniqueFollowedSeries(followed) : []
        let jobs = (includeMovies ? CalendarMovieRelease.Source.allCases.map(Job.movies) : []) + selected.map(Job.series)
        let earliest = today.adding(days: -ReleaseCalendarPolicy.recentEpisodeDays) ?? today
        var snapshot = ReleaseCalendarSnapshot(followedSeriesCount: selected.count)
        // Bound the entire fan-out. Each title reads at most three
        // near-term non-special seasons, sequentially.
        for start in stride(from: 0, to: jobs.count, by: ReleaseCalendarPolicy.maximumConcurrentLookups) {
            try Task.checkCancellation()
            let slices = try await withThrowingTaskGroup(of: (Int, ReleaseCalendarSnapshot).self) { group in
                for index in start..<min(jobs.count, start + ReleaseCalendarPolicy.maximumConcurrentLookups) {
                    let job = jobs[index]
                    group.addTask { (index, try await run(job, provider: provider, today: today, earliest: earliest)) }
                }
                var results: [(Int, ReleaseCalendarSnapshot)] = []
                for try await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }
            }
            var completedSeries: [ReleaseCalendarSeriesResult] = []
            for (index, result) in slices {
                snapshot.entries += result.entries
                snapshot.failedLookups += result.failedLookups
                if case .series(let media) = jobs[index] {
                    completedSeries.append(ReleaseCalendarSeriesResult(media: media, snapshot: result))
                }
            }
            try Task.checkCancellation()
            if !completedSeries.isEmpty { await onSeriesBatch?(completedSeries) }
        }
        try Task.checkCancellation()
        snapshot.entries = ReleaseCalendarPolicy.orderedUnique(snapshot.entries)
        return snapshot
    }

    private static func run(_ job: Job, provider: any MetadataProvider, today: ReleaseCalendarDay,
                            earliest: ReleaseCalendarDay) async throws -> ReleaseCalendarSnapshot {
        var result = ReleaseCalendarSnapshot()
        do {
            switch job {
            case .movies(let source):
                result.entries = try await provider.getCalendarMovieReleases(source: source).filter { $0.media.type == .movie }.map {
                    ReleaseCalendarEntry(media: $0.media, date: $0.date, movieSource: $0.source)
                }
            case .series(let media):
                var lookupID = media.tmdbId.flatMap { $0 > 0 ? "series-tmdb-\($0)" : nil } ?? media.id
                if MetadataProviderIdentifierPolicy.tmdbID(from: lookupID) == nil {
                    let detail = try await provider.getDetail(id: media.id, type: .series)
                    if let tmdbID = detail.tmdbId, tmdbID > 0 { lookupID = "series-tmdb-\(tmdbID)" }
                }
                let seasons = try await provider.getSeasons(id: lookupID, type: .series)
                for season in ReleaseCalendarPolicy.scheduledSeasonNumbers(in: seasons, today: today) {
                    try Task.checkCancellation()
                    do {
                        let episodes = try await provider.getEpisodes(id: lookupID, type: .series, season: season)
                        result.entries += episodes.compactMap { episode in
                            guard episode.seasonNumber == season, episode.episodeNumber > 0,
                                  let rawDate = episode.airDate, let date = ReleaseCalendarDay(rawValue: rawDate), date >= earliest else { return nil }
                            return ReleaseCalendarEntry(media: media, date: date, episode: episode)
                        }
                    } catch {
                        if Task.isCancelled || error is CancellationError { throw CancellationError() }
                        result.failedLookups += 1
                    }
                }
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            result.failedLookups += 1
        }
        return result
    }
}
