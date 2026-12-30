import Foundation

/// The display identity stays in the guide, bookmarks, downloads and history.
/// Only provider requests use the sequel's independent numbering. This is an
/// exact relationship from YAWF's episodeSource.ts, never a title match.
enum YAWFEpisodeGuide {
    static let version = "2"
    static let parentIMDb = "tt0434665"
    static let parentTMDB = 30984
    static let sequelIMDb = "tt14986406"
    static let sequelTMDB = 215105
    static let sequelTitle = "Bleach: Thousand-Year Blood War"
    static let parentSeasons = 16

    static func sequelSeason(mediaID: String?, season: Int?) -> Int? {
        guard let season, (parentSeasons + 1...200).contains(season),
              mediaID == parentIMDb || mediaID == "series-omdb-\(parentIMDb)"
                || mediaID == "tmdb-\(parentTMDB)" || mediaID == "series-tmdb-\(parentTMDB)" else { return nil }
        return season - parentSeasons
    }

    static func sequelSeason(mediaID: String?, episodeID: String?, season: Int?, episode: Int?) -> Int? {
        guard let season, let episode, episodeID == "\(parentTMDB)-s\(season)e\(episode)" else { return nil }
        return sequelSeason(mediaID: mediaID, season: season)
    }

    // Local providers own the season and episode metadata. Only a verified
    // sequel may occupy the continuation slots in the original show's guide.
    static func appendedSeason(_ child: Season, id: Int) -> Season {
        var display = child
        display.id = id
        display.seasonNumber += parentSeasons
        display.name = "\(sequelTitle) · Season \(display.seasonNumber)"
        return display
    }

    static func appendedEpisodes(_ rows: [Episode], displaySeason: Int, parentID: String) -> [Episode]? {
        guard let sourceSeason = sequelSeason(mediaID: parentID, season: displaySeason),
              !rows.isEmpty, Set(rows.map(\.id)).count == rows.count,
              rows.enumerated().allSatisfy({ index, row in
                  row.seasonNumber == sourceSeason && row.episodeNumber == index + 1
              }) else { return nil }
        return rows.map { row in
            var display = row
            display.id = "\(parentTMDB)-s\(displaySeason)e\(row.episodeNumber)"
            display.mediaId = parentID
            display.seasonNumber = displaySeason
            return display
        }
    }

    static func validate(numbering: String?, version: String?, tmdbID: Int) throws {
        switch (numbering, version) {
        case ("cinemeta", Self.version): return
        case (nil, nil), ("tmdb", nil):
            guard tmdbID != parentTMDB else { throw YAWFStreamError.invalidResponse }
        default: throw YAWFStreamError.invalidResponse
        }
    }

    struct Seasons: Decodable {
        let seasons: [Season]
        let numbering: String?
        let guideVersion: String?

        func validated(tmdbID: Int) throws -> [Season] {
            try validate(numbering: numbering, version: guideVersion, tmdbID: tmdbID)
            let rows = try YAWFCatalogProvider.validatedSeasons(seasons)
            if numbering == "cinemeta" {
                let regular = rows.filter { $0.seasonNumber > 0 }
                guard !regular.isEmpty,
                      rows.allSatisfy({ $0.id == $0.seasonNumber && (1...1_000).contains($0.episodeCount) }),
                      regular.enumerated().allSatisfy({ $0.element.seasonNumber == $0.offset + 1 })
                else { throw YAWFStreamError.invalidResponse }
            }
            return rows
        }
    }

    struct Episodes: Decodable {
        let episodes: [Episode]
        let numbering: String?
        let guideVersion: String?

        func validated(tmdbID: Int, imdbID: String?, season: Int, seasons: [Season]? = nil) throws -> [Episode] {
            try validate(numbering: numbering, version: guideVersion, tmdbID: tmdbID)
            guard numbering == "cinemeta" else {
                return try YAWFCatalogProvider.validatedEpisodes(episodes, tmdbId: tmdbID, season: season)
            }
            guard let imdbID, imdbID.range(of: #"^tt[0-9]{7,10}$"#, options: .regularExpression) != nil,
                  (tmdbID == parentTMDB) == (imdbID == parentIMDb),
                  (tmdbID == sequelTMDB) == (imdbID == sequelIMDb),
                  episodes.count <= 1_000 else { throw YAWFStreamError.invalidResponse }
            let sequel = sequelSeason(mediaID: imdbID, season: season)
            if sequel != nil {
                // Only the validated, contiguous parent guide can append seasons.
                guard let seasons, seasons.first(where: { $0.seasonNumber == season })?.episodeCount == episodes.count
                else { throw YAWFStreamError.invalidResponse }
            }
            let source = sequel == nil ? imdbID : sequelIMDb
            let rows = try episodes.enumerated().map { index, row -> Episode in
                guard row.mediaId == source, row.seasonNumber == season,
                      row.id == "\(source):\(sequel ?? season):\(row.episodeNumber)",
                      season == 0 || row.episodeNumber == index + 1 else { throw YAWFStreamError.invalidResponse }
                var display = row
                display.mediaId = "tmdb-\(tmdbID)"
                display.id = "\(tmdbID)-s\(season)e\(row.episodeNumber)"
                return display
            }
            return try YAWFCatalogProvider.validatedEpisodes(rows, tmdbId: tmdbID, season: season)
        }
    }
}

extension PlaybackSourceQuery {
    var providerQuery: Self {
        guard type == .series, let episode, episode > 0,
              let source = YAWFEpisodeGuide.sequelSeason(mediaID: imdbID, season: season) else { return self }
        return .init(imdbID: YAWFEpisodeGuide.sequelIMDb, type: type, season: source,
                     episode: episode, title: YAWFEpisodeGuide.sequelTitle, year: 2022, episodeAirYear: episodeAirYear)
    }
}
