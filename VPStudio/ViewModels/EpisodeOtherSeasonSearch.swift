import Foundation

/// An explicit catalog search, separate from the season or episode being watched.
struct EpisodeOtherSeasonSearch: Equatable {
    struct Scope: Equatable {
        enum Owner: Equatable {
            case details(mediaID: String, guideVisit: UUID, dataGeneration: UInt64, detailGeneration: Int)
            case player(guideRevision: UUID, dataGeneration: UInt64)
        }

        let owner: Owner
        let currentSeason: Int
        let seasons: [Season]
    }

    struct Batch: Equatable {
        let id = UUID()
        let seasons: [Int]
        let isRetry: Bool
    }

    struct Match: Identifiable, Equatable {
        let season: Season
        let preview: [Episode]
        let count: Int
        var id: Int { season.seasonNumber }
    }

    struct Target: Equatable {
        let episodeID: String
        let mediaID: String
        let coordinate: EpisodePlaybackCoordinate

        init?(_ episode: Episode) {
            guard !episode.id.isEmpty, !episode.mediaId.isEmpty,
                  let coordinate = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
            else { return nil }
            self.episodeID = episode.id
            self.mediaID = episode.mediaId
            self.coordinate = coordinate
        }

        func episode(in rows: [Episode]) -> Episode? {
            let matches = rows.filter {
                $0.id == episodeID || ($0.seasonNumber == coordinate.season && $0.episodeNumber == coordinate.episode)
            }
            guard matches.count == 1, let episode = matches.first,
                  episode.id == episodeID, episode.mediaId == mediaID,
                  episode.seasonNumber == coordinate.season, episode.episodeNumber == coordinate.episode else { return nil }
            return episode
        }
    }

    enum Selection {
        case episode(Target)
        case season(Int)
    }

    enum Outcome: Equatable {
        case found([Match], failed: [Int])
        case abandoned
    }

    static let batchSize = 6
    let scope: Scope
    let query: PlayerEpisodeFindQuery
    private(set) var pending: [Int]
    private(set) var failed: [Int] = []
    private(set) var matches: [Match] = []
    private(set) var batch: Batch?

    init?(scope: Scope?, query: PlayerEpisodeFindQuery) {
        guard let scope, !scope.seasons.isEmpty,
              case .title(let terms) = query, !terms.isEmpty else { return nil }
        self.scope = scope
        self.query = query
        pending = scope.seasons.map(\.seasonNumber)
    }

    mutating func beginBatch(retrying: Bool = false) {
        guard batch == nil else { return }
        let numbers = retrying ? failed : pending
        guard !numbers.isEmpty else { return }
        batch = Batch(seasons: Array(numbers.prefix(Self.batchSize)), isRetry: retrying)
    }

    func match(in episodes: [Episode], season: Season) -> Match? {
        let matching = query.matching(episodes).sorted { $0.episodeNumber < $1.episodeNumber }
        guard !matching.isEmpty else { return nil }
        return .init(season: season, preview: Array(matching.prefix(3)), count: matching.count)
    }

    func contains(_ target: Target) -> Bool {
        matches.contains { match in
            match.id == target.coordinate.season && target.episode(in: match.preview) != nil
        }
    }

    mutating func finish(_ completed: Batch, with outcome: Outcome) {
        guard batch == completed else { return }
        batch = nil
        guard case .found(let found, let failures) = outcome else { return }
        let checked = Set(completed.seasons)
        pending.removeAll { checked.contains($0) }
        failed = (failed.filter { !checked.contains($0) } + failures).sorted()
        matches = (matches.filter { !checked.contains($0.id) } + found).sorted { $0.id < $1.id }
    }
}
