import Foundation

struct PlayerMediaInformation: Equatable {
    enum PlaybackNotice: Equatable {
        case downloadsOnly
        case serverHistory(String)
        case cloudFile

        fileprivate var showsCatalogArtwork: Bool {
            switch self {
            case .downloadsOnly: true // Saved artwork only.
            case .serverHistory, .cloudFile: false
            }
        }
    }

    let title: String
    let episodeTitle: String?
    let details: PlayerMediaDetails?
    let episode: PlayerEpisodeDetails?
    let posterURL: URL?
    let quality: String?
    let player: String?
    let warnings: [String]
    let notice: PlaybackNotice?
    let playback: PlayerPlaybackDetails?

    init(title: String, episodeID: String?, episodeTitle: String?, details: PlayerMediaDetails?,
         episode: PlayerEpisodeDetails?, posterURL: URL?, quality: String?, player: String?,
         warnings: [String], notice: PlaybackNotice?, playback: PlayerPlaybackDetails? = nil) {
        self.title = title
        self.episodeTitle = PlayerMetadataTextPolicy.episodeHeading(id: episodeID, title: episodeTitle, details: episode)
        self.details = details
        self.episode = episode?.matching(episodeID)
        self.posterURL = notice?.showsCatalogArtwork == false ? nil : posterURL
        self.quality = quality
        self.player = player
        self.warnings = warnings
        self.notice = notice
        self.playback = playback
    }

    var navigationTitle: String { details?.navigationTitle ?? "About This Video" }
    var titleStoryHeading: String { details?.type == .series ? "The Series" : "Synopsis" }
    var episodeStillURL: URL? { notice?.showsCatalogArtwork == false ? nil : episode?.stillURL }
}

/// Display metadata travels with the live session, never its scene archive.
struct PlayerMediaDetails: Sendable, Equatable {
    private struct CatalogName: Sendable, Equatable {
        let tmdbID: Int
        let originalTitle: String
    }

    let type: MediaType
    let year: Int?
    let runtime: Int?
    let rating: Double?
    let genres: [String]
    let overview: String?
    private let catalogName: CatalogName?

    init(media: MediaItem?, preview: MediaPreview) {
        type = media?.type ?? preview.type
        year = (media?.year ?? preview.year).flatMap { (1...9_999).contains($0) ? $0 : nil }
        runtime = type == .movie ? PlayerMetadataTextPolicy.runtime(media?.runtime) : nil
        rating = MediaRatingPolicy.normalizedIMDbRating(media?.imdbRating ?? preview.imdbRating)
        var seen = Set<String>()
        genres = (media?.genres ?? []).compactMap { PlayerMetadataTextPolicy.text($0, limit: 80) }
            .filter { seen.insert($0.lowercased()).inserted }.prefix(12).map { $0 }
        overview = PlayerMetadataTextPolicy.text(media?.overview, limit: 6_000)
        // Only the resolved catalog item can lend a spelling to source
        // search. A preview or a filename isn't equivalent authority.
        if let media, let id = media.tmdbId, id > 0,
           let original = MediaItem.normalizedCatalogOriginalTitle(media.catalogOriginalTitle) {
            catalogName = .init(tmdbID: id, originalTitle: original)
        } else {
            catalogName = nil
        }
    }

    func catalogOriginalTitle(for tmdbID: Int?) -> String? {
        guard let catalogName, catalogName.tmdbID == tmdbID else { return nil }
        return catalogName.originalTitle
    }

    var navigationTitle: String { type == .series ? "About This Series" : "About This Movie" }
    var facts: [String] {
        var values = year.map { [String($0)] } ?? []
        if let runtime { values.append(PlayerMetadataTextPolicy.runtimeLabel(runtime)) }
        if let rating { values.append("\(MediaRatingPolicy.displayText(rating)) IMDb") }
        return values
    }

    func pausedFacts(episode: PlayerEpisodeDetails?) -> [String] {
        var values = facts
        if type == .series, let runtime = episode?.runtime {
            values.append("Episode · \(PlayerMetadataTextPolicy.runtimeLabel(runtime))")
        }
        return values
    }
}

struct PlayerEpisodeDetails: Codable, Sendable, Equatable, Hashable {
    private enum CodingKeys: String, CodingKey { case episodeID, overview, runtime, coordinate, stillPath, airDate }
    let episodeID: String
    let overview: String?
    let runtime: Int?
    private let coordinate: EpisodePlaybackCoordinate?
    private let stillPath: String?
    private let airDate: String?

    var playbackCoordinate: EpisodePlaybackCoordinate? { coordinate }
    var airYear: Int? { airDate.flatMap(ReleaseCalendarDay.init(rawValue:))?.year }
    var stillURL: URL? { MediaArtworkURLPolicy.url(for: stillPath, legacyTMDBSizePath: "w500") }

    init(_ episode: Episode) {
        episodeID = episode.id
        overview = PlayerMetadataTextPolicy.text(episode.overview, limit: 6_000)
        runtime = PlayerMetadataTextPolicy.runtime(episode.runtime)
        coordinate = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
        stillPath = episode.stillURL?.absoluteString
        airDate = episode.airDate.flatMap(ReleaseCalendarDay.init(rawValue:))?.rawValue
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        episodeID = try values.decode(String.self, forKey: .episodeID)
        overview = PlayerMetadataTextPolicy.text(try values.decodeIfPresent(String.self, forKey: .overview), limit: 6_000)
        runtime = PlayerMetadataTextPolicy.runtime(try values.decodeIfPresent(Int.self, forKey: .runtime))
        coordinate = try values.decodeIfPresent(EpisodePlaybackCoordinate.self, forKey: .coordinate)
            .flatMap { EpisodePlaybackCoordinate(season: $0.season, episode: $0.episode) }
        stillPath = MediaArtworkURLPolicy.url(for: try values.decodeIfPresent(String.self, forKey: .stillPath),
                                            legacyTMDBSizePath: "w500")?.absoluteString
        airDate = try values.decodeIfPresent(String.self, forKey: .airDate)
            .flatMap(ReleaseCalendarDay.init(rawValue:))?.rawValue
    }

    func matching(_ episodeID: String?) -> Self? {
        episodeID == self.episodeID ? self : nil
    }

    func catalogEpisode(mediaID: String) -> Episode? {
        guard let coordinate else { return nil }
        return Episode(id: episodeID, mediaId: mediaID, seasonNumber: coordinate.season,
            episodeNumber: coordinate.episode, overview: overview, airDate: airDate, stillPath: stillPath, runtime: runtime)
    }
}

enum PlayerMetadataTextPolicy {
    static func episodeHeading(id: String?, title: String?, details: PlayerEpisodeDetails?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        if let title = text(title, limit: 240) { return title }
        let coordinate = details?.matching(id)?.playbackCoordinate ?? EpisodePlaybackCoordinate(episodeID: id)
        return PlayerEpisodeDisplayPolicy.label(season: coordinate?.season, episode: coordinate?.episode)
    }

    static func text(_ value: String?, limit: Int) -> String? {
        guard let value, limit > 0 else { return nil }
        let clean = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !clean.isEmpty, clean.lowercased() != "n/a" else { return nil }
        return String(clean.prefix(max(0, limit)))
    }

    static func runtime(_ value: Int?) -> Int? {
        value.flatMap { (1...43_200).contains($0) ? $0 : nil }
    }

    static func runtimeLabel(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }
}
