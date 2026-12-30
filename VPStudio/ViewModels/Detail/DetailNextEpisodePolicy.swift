import Foundation

struct DetailNextEpisodeCatalogCheck: Equatable {
    enum State: Equatable { case available, checking, retry }
    let origin: DetailPrimaryPlaybackIdentity
    let nextSeason: Int
    let state: State
    let attemptID: UUID?
}

enum DetailNextEpisodeSuggestion {
    case play(DetailNextPlaybackAction)
    case check(DetailNextEpisodeCatalogCheck)

    var playbackAction: DetailNextPlaybackAction? {
        if case .play(let action) = self { return action }
        return nil
    }

    var catalogCheck: DetailNextEpisodeCatalogCheck? {
        if case .check(let check) = self { return check }
        return nil
    }
}

/// Pure decision logic for which episode should auto-play after the current one finishes.
///
/// Extracted from `DetailViewModel` so the cross-season boundary behaviour can be unit-tested
/// without metadata fetches. The view model only loads one season's episodes at a time, so a
/// naive "next item in the loaded list" lookup stops dead at a season finale. This policy adds
/// a fallback to the first episode of the following season (prefetched by the view model), which
/// lets autoplay continue across the season boundary for full-series torrents.
enum DetailNextEpisodePolicy {
    enum BrowserResult {
        case next(Episode)
        case checkSeason(Int)
    }

    /// A visible button promises a specific, consecutive episode. Don't
    /// skip a missing catalog entry, jump out of a partial season, or pick
    /// between conflicting records for the same coordinate.
    static func browserSuccessor(
        after current: Episode,
        currentEpisodes: [Episode],
        seasons: [Season],
        nextSeasonEpisodes: [Episode],
        mediaIDs: Set<String>
    ) -> Episode? {
        guard case let .next(episode) = browserResult(after: current, currentEpisodes: currentEpisodes,
            seasons: seasons, nextSeasonEpisodes: nextSeasonEpisodes, mediaIDs: mediaIDs) else { return nil }
        return episode
    }

    static func browserResult(after current: Episode, currentEpisodes: [Episode], seasons: [Season],
                              nextSeasonEpisodes: [Episode], mediaIDs: Set<String>) -> BrowserResult? {
        guard let coordinate = EpisodePlaybackCoordinate(season: current.seasonNumber, episode: current.episodeNumber),
              mediaIDs.contains(current.mediaId),
              let snapshot = EpisodeSuccessorSnapshot(coordinate: coordinate, expectedEpisodeID: current.id,
                  episodes: currentEpisodes, mediaIDs: mediaIDs) else { return nil }
        switch snapshot.withinSeason {
        case .next(let episode): return .next(episode)
        case .unverified: return nil
        case .checkBoundary:
            guard let nextSeason = snapshot.followingSeason(in: seasons) else { return nil }
            if let opener = snapshot.opener(of: nextSeason, in: nextSeasonEpisodes) { return .next(opener) }
            return .checkSeason(nextSeason)
        }
    }

    /// Seed autoplay only with the same verified successor as the browser.
    static func nextCandidate(
        selectedEpisode: Episode,
        currentEpisodes: [Episode],
        seasons: [Season],
        nextSeasonEpisodes: [Episode],
        mediaIDs: Set<String>
    ) -> PlayerSessionRequest.NextEpisodeCandidate? {
        guard selectedEpisode.seasonNumber > 0 else { return nil }
        return browserSuccessor(after: selectedEpisode, currentEpisodes: currentEpisodes,
            seasons: seasons, nextSeasonEpisodes: nextSeasonEpisodes, mediaIDs: mediaIDs)
            .map { .init(episode: $0) }
    }

    /// The season number to prefetch a "first episode" for, given the currently loaded season.
    /// Returns the immediately following season's number when one exists in `seasons`, else nil.
    static func prefetchSeasonNumber(after loadedSeason: Int, seasons: [Season]) -> Int? {
        let (next, overflow) = loadedSeason.addingReportingOverflow(1)
        guard !overflow else { return nil }
        return seasons.contains(where: { $0.seasonNumber == next }) ? next : nil
    }

}
