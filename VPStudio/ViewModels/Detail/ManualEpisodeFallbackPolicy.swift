import Foundation

enum ManualEpisodeFallbackPolicy {
    enum Field: String {
        case season = "Season"
        case episode = "Episode"
    }

    static func supports(_ item: MediaItem) -> Bool {
        guard item.type == .series, !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let id = item.id.lowercased()
        guard !id.hasPrefix("movie-"), !id.hasPrefix("episode-"), !id.hasPrefix("tmdb-episode-") else { return false }
        return IMDbIdentifierPolicy.appScopedID(in: id) != nil
            || ((id.hasPrefix("series-tmdb-") || id.hasPrefix("tmdb-"))
                && MetadataProviderIdentifierPolicy.tmdbID(from: id) != nil)
    }

    static func episode(mediaID: String, coordinate: EpisodePlaybackCoordinate) -> Episode {
        Episode(id: "\(mediaID)-s\(coordinate.season)e\(coordinate.episode)", mediaId: mediaID,
                seasonNumber: coordinate.season, episodeNumber: coordinate.episode)
    }

    /// An unavailable guide is not proof of an episode. Only a real,
    /// series-scoped checkpoint with the exact local ID can restore one.
    static func checkpointEpisode(_ history: WatchHistory?, mediaID: String) -> Episode? {
        guard let history, history.mediaId == mediaID, SeriesViewingPosition.hasPlaybackProgress(history),
              let id = history.episodeId, let coordinate = EpisodePlaybackCoordinate(episodeID: id) else { return nil }
        let episode = episode(mediaID: mediaID, coordinate: coordinate)
        return id == episode.id ? episode : nil
    }

    static func coordinate(season: String, episode: String) -> EpisodePlaybackCoordinate? {
        guard let season = number(season, digits: 3), let episode = number(episode, digits: 5) else { return nil }
        return EpisodePlaybackCoordinate(season: season, episode: episode)
    }

    static func step(_ value: EpisodePlaybackCoordinate, field: Field, forward: Bool) -> EpisodePlaybackCoordinate? {
        let delta = forward ? 1 : -1
        switch field {
        case .season:
            return EpisodePlaybackCoordinate(season: value.season + delta, episode: 1)
        case .episode:
            return EpisodePlaybackCoordinate(season: value.season, episode: value.episode + delta)
        }
    }

    private static func number(_ input: String, digits: Int) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...digits).contains(trimmed.utf8.count), trimmed.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(trimmed)
    }
}
