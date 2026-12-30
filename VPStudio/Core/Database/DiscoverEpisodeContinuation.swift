import Foundation
import GRDB

/// Evidence from the visible Play Next card, never inherited from an ordinary
/// Play action or inferred from the episode selected when Details opens.
struct DiscoverPlayNextSelection: Sendable {
    let completion: WatchHistory
    let mediaID: String
    let episodeID: String
    let coordinate: EpisodePlaybackCoordinate

    init?(completion: WatchHistory, preview: MediaPreview) {
        guard completion.isCompleted, completion.episodeId != nil, preview.type == .series,
              let episodeID = preview.episodeId, let season = preview.seasonNumber,
              let episode = preview.episodeNumber,
              let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode) else { return nil }
        self.completion = completion
        mediaID = preview.id
        self.episodeID = episodeID
        self.coordinate = coordinate
    }

    func matchesDownloadedTarget(history: WatchHistory, episode: Episode) -> Bool {
        history == completion && episode.id == episodeID
            && (episode.mediaId == mediaID || episode.mediaId == completion.mediaId)
            && EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber) == coordinate
    }
}

/// Catalog identity only. A new Play Next action must resolve its own source;
/// never carry the finished episode's URL, checkpoint or download token.
struct DiscoverEpisodeContinuation: Codable, FetchableRecord, PersistableRecord, Sendable {
    static let databaseTableName = "discover_episode_continuations"

    let historyID: String
    let finishedEpisodeID: String
    let watchedAt: Date
    let episodeID: String
    let season: Int
    let episode: Int
    let title: String?

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE discover_episode_continuations (
                historyID TEXT NOT NULL PRIMARY KEY REFERENCES watch_history(id) ON DELETE CASCADE ON UPDATE CASCADE,
                finishedEpisodeID TEXT NOT NULL,
                watchedAt DATETIME NOT NULL,
                episodeID TEXT NOT NULL,
                season INTEGER NOT NULL,
                episode INTEGER NOT NULL,
                title TEXT
            )
            """)
    }

    init?(history: WatchHistory, catalogEpisode: Episode?, next: PlayerSessionRequest.NextEpisodeCandidate) {
        guard history.isCompleted, let finishedID = history.episodeId, Self.isCatalogID(finishedID),
              Self.isCatalogID(next.episodeId), next.episodeId != finishedID,
              let target = EpisodePlaybackCoordinate(season: next.seasonNumber, episode: next.episodeNumber),
              EpisodePlaybackCoordinate(episodeID: next.episodeId).map({ $0 == target }) ?? true else { return nil }
        let current = catalogEpisode.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
            ?? EpisodePlaybackCoordinate(episodeID: finishedID)
        guard let current, current.season > 0,
              EpisodePlaybackCoordinate(episodeID: finishedID).map({ $0 == current }) ?? true,
              (target.season == current.season && target.episode == current.episode + 1)
                || (target.season == current.season + 1 && target.episode == 1) else { return nil }
        // The supplied candidate comes from the live verified successor policy.
        // These coordinate checks are an additional fence, not finale evidence.
        historyID = history.id
        finishedEpisodeID = finishedID
        watchedAt = history.watchedAt
        episodeID = next.episodeId
        season = target.season
        episode = target.episode
        let coordinateLabel = PlayerEpisodeDisplayPolicy.label(season: season, episode: episode) ?? ""
        let text = PlayerMetadataTextPolicy.text(next.title, limit: 240)
        if let text, text.hasPrefix(coordinateLabel + " - ") {
            title = String(text.dropFirst(coordinateLabel.count + 3))
        } else {
            title = text == coordinateLabel ? nil : text
        }
    }

    static func isCatalogID(_ value: String) -> Bool {
        (1...256).contains(value.utf8.count)
            && value.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 95 || byte == 46
            }
    }

    func target(after history: WatchHistory) -> Episode? {
        guard history.id == historyID, history.isCompleted, history.episodeId == finishedEpisodeID,
              history.watchedAt == watchedAt, Self.isCatalogID(episodeID), episodeID != finishedEpisodeID,
              let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode), coordinate.season > 0,
              EpisodePlaybackCoordinate(episodeID: episodeID).map({ $0 == coordinate }) ?? true else { return nil }
        return Episode(id: episodeID, mediaId: history.mediaId, seasonNumber: season, episodeNumber: episode, title: title)
    }
}
