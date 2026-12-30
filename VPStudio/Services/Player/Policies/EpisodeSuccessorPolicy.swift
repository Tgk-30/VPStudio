import Foundation

/// A season's records are evidence for a consecutive episode, not permission
/// to autoplay whatever row happens to sort next.
struct EpisodeSuccessorSnapshot {
    enum WithinSeason {
        case next(Episode)
        case checkBoundary
        case unverified
    }

    let current: Episode
    private let coordinate: EpisodePlaybackCoordinate
    private let rows: [Episode]
    private let mediaIDs: Set<String>

    init?(coordinate: EpisodePlaybackCoordinate, expectedEpisodeID: String? = nil,
          episodes: [Episode], mediaIDs: Set<String>? = nil) {
        let matches = episodes.filter {
            $0.seasonNumber == coordinate.season && $0.episodeNumber == coordinate.episode
                && (mediaIDs?.contains($0.mediaId) ?? true)
        }
        guard matches.count == 1, let current = matches.first, Self.hasConsistentID(current),
              expectedEpisodeID == nil || current.id == expectedEpisodeID else { return nil }
        let scopedIDs = mediaIDs ?? [current.mediaId]
        let rows = episodes.filter {
            $0.seasonNumber == coordinate.season && scopedIDs.contains($0.mediaId)
                && EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) != nil
        }
        guard rows.lazy.filter({ $0.id == current.id }).count == 1 else { return nil }
        self.current = current
        self.coordinate = coordinate
        self.rows = rows
        self.mediaIDs = scopedIDs
    }

    var withinSeason: WithinSeason {
        let immediate = rows.filter { $0.episodeNumber == coordinate.episode + 1 }
        if let next = immediate.first {
            guard immediate.count == 1, Self.hasConsistentID(next),
                  rows.lazy.filter({ $0.id == next.id }).count == 1 else { return .unverified }
            return .next(next)
        }
        // A visible gap is not a finale, even if the next season is in cache.
        return rows.contains(where: { $0.episodeNumber > coordinate.episode }) ? .unverified : .checkBoundary
    }

    func followingSeason(in seasons: [Season]) -> Int? {
        guard case .checkBoundary = withinSeason, (1..<999).contains(coordinate.season) else { return nil }
        let counts = Set(seasons.filter { $0.seasonNumber == coordinate.season }.map(\.episodeCount))
        // OMDb supplies a full-season response but reports unknown counts as
        // zero in its season list. Require a contiguous, unambiguous season.
        let countFreeFinale = counts == [0] && rows.count == coordinate.episode
            && Set(rows.map(\.episodeNumber)) == Set(1...coordinate.episode)
            && Set(rows.map(\.id)).count == rows.count && rows.allSatisfy(Self.hasConsistentID)
        guard counts == [coordinate.episode] || countFreeFinale else { return nil }
        let following = coordinate.season + 1
        let nextCounts = Set(seasons.filter { $0.seasonNumber == following }.map(\.episodeCount))
        guard nextCounts.count == 1, let count = nextCounts.first, count >= 0 else { return nil }
        return following
    }

    func opener(of season: Int, in episodes: [Episode]) -> Episode? {
        guard (1..<999).contains(coordinate.season), season == coordinate.season + 1 else { return nil }
        let scoped = episodes.filter { $0.seasonNumber == season && mediaIDs.contains($0.mediaId) }
        let openers = scoped.filter { $0.episodeNumber == 1 }
        guard openers.count == 1, let next = openers.first, Self.hasConsistentID(next),
              !rows.contains(where: { $0.id == next.id }),
              scoped.lazy.filter({ $0.id == next.id }).count == 1 else { return nil }
        return next
    }

    private static func hasConsistentID(_ episode: Episode) -> Bool {
        guard !episode.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !episode.mediaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let encoded = EpisodePlaybackCoordinate(episodeID: episode.id) else { return true }
        return encoded.season == episode.seasonNumber && encoded.episode == episode.episodeNumber
    }
}
