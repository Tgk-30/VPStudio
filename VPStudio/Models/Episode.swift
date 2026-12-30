import Foundation
import GRDB

struct Episode: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "episodes"

    var id: String
    var mediaId: String
    var seasonNumber: Int
    var episodeNumber: Int
    var title: String?
    var overview: String?
    var airDate: String?
    var stillPath: String?
    var runtime: Int?

    var stillURL: URL? {
        // w500 (not w300): episode stills render at ~160-220pt, where w300 was upscaled — sharper
        // on Retina at a negligible size cost.
        return MediaArtworkURLPolicy.url(for: stillPath, legacyTMDBSizePath: "w500")
    }

    var displayTitle: String {
        let epLabel = "S\(String(format: "%02d", seasonNumber))E\(String(format: "%02d", episodeNumber))"
        if let title = title, !title.isEmpty {
            return "\(epLabel) - \(title)"
        }
        return epLabel
    }

    var shortLabel: String {
        "S\(String(format: "%02d", seasonNumber))E\(String(format: "%02d", episodeNumber))"
    }

    enum Columns: String, ColumnExpression {
        case id, mediaId, seasonNumber, episodeNumber
        case title, overview, airDate, stillPath, runtime
    }
}

/// The series-scoped coordinate shared by metadata providers. Only complete
/// app-style episode tokens count as evidence; never match a partial release name.
struct EpisodePlaybackCoordinate: Codable, Sendable, Hashable {
    let season: Int
    let episode: Int

    /// Embedded tokens must consume the entire number. Otherwise a match
    /// for E100 can silently overwrite E1001. Legacy tokens allow zero;
    /// playback additionally requires a positive episode below.
    static let episodeDigits = #"(?:10000|0?[0-9]{4}|[0-9]{1,3})(?![0-9])"#

    init?(season: Int, episode: Int) {
        guard (0...999).contains(season), (1...10_000).contains(episode) else { return nil }
        self.season = season
        self.episode = episode
    }

    init?(episodeID: String) {
        guard (1...256).contains(episodeID.utf8.count) else { return nil }
        let id = episodeID.lowercased()
        guard let range = id.range(of: #"(?:^|[-_])s[0-9]{1,3}e\#(Self.episodeDigits)$"#, options: .regularExpression),
              range.upperBound == id.endIndex, let start = id[range].firstIndex(of: "s") else { return nil }
        let parts = id[id.index(after: start)..<range.upperBound].split(separator: "e")
        guard parts.count == 2, let season = Int(parts[0]), let episode = Int(parts[1]) else { return nil }
        self.init(season: season, episode: episode)
    }
}

struct Season: Codable, Sendable, Identifiable, Equatable {
    var id: Int
    var seasonNumber: Int
    var name: String
    var overview: String?
    var posterPath: String?
    var episodeCount: Int
    var airDate: String?

    var posterURL: URL? {
        MediaArtworkURLPolicy.url(for: posterPath, legacyTMDBSizePath: "w342")
    }
}
