import Foundation
import GRDB

/// The local signals needed to filter Discover's already resolved suggestions.
/// Keep the metadata projection separate from full artwork and synopsis rows.
struct DiscoverRecommendationExclusions: Sendable, Equatable {
    struct Keys: Sendable, Equatable {
        var mediaIDs: Set<String> = []
        var titles: Set<String> = []

        mutating func includeCachedMetadata(_ byInputID: [String: DiscoverRecommendationTitle]) {
            let inputIDs = mediaIDs
            for id in inputIDs {
                guard let cached = byInputID[id] else { continue }
                titles.insert(cached.title.lowercased())
                mediaIDs.insert(cached.id)
                if let imdbID = IMDbIdentifierPolicy.appScopedID(in: cached.id) {
                    mediaIDs.formUnion([imdbID, "imdb-\(imdbID)", "\(cached.type.rawValue)-imdb-\(imdbID)",
                                        "\(cached.type.rawValue)-omdb-\(imdbID)"])
                }
                if let tmdbID = cached.tmdbId {
                    mediaIDs.formUnion(["tmdb-\(tmdbID)", "\(cached.type.rawValue)-tmdb-\(tmdbID)"])
                }
            }
        }
    }

    var rated = Keys()
    var library = Keys()
    var watched = Keys()
}

protocol CachedMediaAliasRow: FetchableRecord, TableRecord {
    var id: String { get }
    var type: MediaType { get }
    var tmdbId: Int? { get }
}

extension MediaItem: CachedMediaAliasRow {}

struct DiscoverRecommendationTitle: CachedMediaAliasRow {
    static let databaseTableName = MediaItem.databaseTableName
    static let databaseSelection: [any SQLSelectable] = [
        MediaItem.Columns.id, MediaItem.Columns.type, MediaItem.Columns.title, MediaItem.Columns.tmdbId
    ]

    let id: String
    let type: MediaType
    let title: String
    let tmdbId: Int?

    init(row: Row) {
        id = row[MediaItem.Columns.id]
        type = MediaType(rawValue: row[MediaItem.Columns.type]) ?? .movie
        title = row[MediaItem.Columns.title]
        tmdbId = row[MediaItem.Columns.tmdbId]
    }
}
