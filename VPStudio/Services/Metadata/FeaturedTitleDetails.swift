import Foundation

/// The extra facts the Featured banner shows: a title logo, a short synopsis
/// and one metadata line. Catalog previews don't carry them, so the banner
/// asks for them only for the title it's showing.
struct FeaturedTitleDetails: Equatable, Sendable {
    struct Logo: Equatable, Sendable {
        let filePath: String
        /// ISO 639-1 code; nil for a language-neutral mark.
        let language: String?
        let aspectRatio: Double
        let voteAverage: Double
        let width: Int
    }

    /// The catalog ID of the title these facts describe.
    let titleID: String
    let type: MediaType
    var overview: String?
    var genres: [String] = []
    var runtimeMinutes: Int?
    var seasonCount: Int?
    /// One certification in the catalog's region (PG-13, TV-MA); nil when
    /// the region has none or lists conflicting cuts.
    var contentRating: String?
    var logos: [Logo] = []

    /// Without TMDB, the (cached) catalog detail still supplies a synopsis,
    /// genres and runtime; the banner then typesets the title.
    init(titleID: String, type: MediaType, detail: MediaItem) {
        self.init(titleID: titleID, type: type, overview: detail.overview, genres: detail.genres,
                  runtimeMinutes: type == .movie ? detail.runtime : nil)
    }

    init(titleID: String, type: MediaType, overview: String? = nil, genres: [String] = [],
         runtimeMinutes: Int? = nil, seasonCount: Int? = nil, contentRating: String? = nil, logos: [Logo] = []) {
        self.titleID = titleID
        self.type = type
        self.overview = overview
        self.genres = genres
        self.runtimeMinutes = runtimeMinutes
        self.seasonCount = seasonCount
        self.contentRating = contentRating
        self.logos = logos
    }
}

enum FeaturedTitleLogoPolicy {
    /// A banner logo is up to 420pt wide, about 840 pixels; TMDB's largest
    /// logo rendition below the original is w500, which was upscaled ~1.7×.
    /// The loader decodes it at no more than `DiscoverFeaturedStageLayout.logoPixelSize`.
    static let sizePath = "original"
    /// Taller marks (stacked title blocks, square badges) crowd the copy.
    static let minimumAspectRatio = 1.25

    /// The catalog language first, then English, then a language-neutral
    /// mark. Within a language, the best-voted and then the widest. Only
    /// raster PNGs: the artwork loader doesn't decode SVG.
    static func preferred(in logos: [FeaturedTitleDetails.Logo],
                          language: CatalogLocale.Language) -> FeaturedTitleDetails.Logo? {
        let code = String(language.rawValue.prefix(2)).lowercased()
        let ranks = [code, "en"]
        func rank(_ logo: FeaturedTitleDetails.Logo) -> Int? {
            guard let language = logo.language?.lowercased(), !language.isEmpty else { return ranks.count }
            return ranks.firstIndex(of: language)
        }
        return logos.filter { logo in
            logo.filePath.lowercased().hasSuffix(".png") && logo.aspectRatio.isFinite
                && logo.aspectRatio >= minimumAspectRatio && rank(logo) != nil
        }
        .min { a, b in
            let ra = rank(a) ?? .max, rb = rank(b) ?? .max
            if ra != rb { return ra < rb }
            if a.voteAverage != b.voteAverage { return a.voteAverage > b.voteAverage }
            return a.width > b.width
        }
    }

    static func url(for logo: FeaturedTitleDetails.Logo?) -> URL? {
        guard let logo, logo.filePath.hasPrefix("/") else { return nil }
        return MediaArtworkURLPolicy.url(for: logo.filePath, legacyTMDBSizePath: sizePath)
    }
}

enum FeaturedHeroMetadataPolicy {
    static let maximumGenres = 2

    /// year · genres · runtime or seasons · rating, each only when known.
    static func fields(for item: MediaPreview, details: FeaturedTitleDetails?) -> [String] {
        let details = matching(details, item)
        var fields: [String] = []
        if let year = item.year { fields.append(String(year)) }
        let genres = details?.genres.prefix(maximumGenres).filter { !$0.isEmpty } ?? []
        fields.append(genres.isEmpty ? item.type.displayName : genres.joined(separator: ", "))
        if item.type == .series, let seasons = details?.seasonCount, seasons > 0 {
            fields.append(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
        } else if item.type == .movie, let label = runtimeLabel(minutes: details?.runtimeMinutes) {
            fields.append(label)
        }
        if let rating = details?.contentRating, !rating.isEmpty {
            fields.append(rating)
        } else if !item.ratingString.isEmpty {
            fields.append("IMDb \(item.ratingString)")
        }
        return fields
    }

    static func line(for item: MediaPreview, details: FeaturedTitleDetails?) -> String {
        fields(for: item, details: details).joined(separator: " · ")
    }

    static func runtimeLabel(minutes: Int?) -> String? {
        guard let minutes, minutes > 0, minutes < 1_000 else { return nil }
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    static func synopsis(for item: MediaPreview, details: FeaturedTitleDetails?) -> String? {
        guard let text = matching(details, item)?.overview?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func logoURL(for item: MediaPreview, details: FeaturedTitleDetails?,
                        language: CatalogLocale.Language) -> URL? {
        guard let details = matching(details, item) else { return nil }
        return FeaturedTitleLogoPolicy.url(for: FeaturedTitleLogoPolicy.preferred(in: details.logos, language: language))
    }

    /// A late or mismatched reply never decorates a different title.
    private static func matching(_ details: FeaturedTitleDetails?, _ item: MediaPreview) -> FeaturedTitleDetails? {
        guard let details, details.type == item.type, details.titleID == item.id else { return nil }
        return details
    }
}

/// One `/movie/{id}` or `/tv/{id}` read with images and regional ratings
/// appended. Decoded with `.convertFromSnakeCase`, so `iso_639_1` is `iso6391`.
struct TMDBFeaturedDetailsResponse: Decodable, Sendable {
    private struct Images: Decodable, Sendable {
        struct Logo: Decodable, Sendable {
            let filePath: String?
            let iso6391: String?
            let aspectRatio: Double?
            let voteAverage: Double?
            let width: Int?
        }
        let logos: [Logo]?
    }

    private struct Ratings: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            struct Release: Decodable, Sendable { let certification: String? }
            let iso31661: String?
            let releaseDates: [Release]?
            let rating: String?
        }
        let results: [Entry]?
    }

    let id: Int
    private let overview: String?
    private let genres: [TMDBGenre]?
    private let runtime: Int?
    private let episodeRunTime: [Int]?
    private let numberOfSeasons: Int?
    private let images: Images?
    private let releaseDates: Ratings?
    private let contentRatings: Ratings?

    private enum CodingKeys: String, CodingKey {
        case id, overview, genres, runtime, episodeRunTime, numberOfSeasons, images, releaseDates, contentRatings
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        overview = try? values.decode(String.self, forKey: .overview)
        genres = try? values.decode([TMDBGenre].self, forKey: .genres)
        runtime = try? values.decode(Int.self, forKey: .runtime)
        episodeRunTime = try? values.decode([Int].self, forKey: .episodeRunTime)
        numberOfSeasons = try? values.decode(Int.self, forKey: .numberOfSeasons)
        images = try? values.decode(Images.self, forKey: .images)
        releaseDates = try? values.decode(Ratings.self, forKey: .releaseDates)
        contentRatings = try? values.decode(Ratings.self, forKey: .contentRatings)
    }

    func details(titleID: String, type: MediaType, region: CatalogLocale.Region) -> FeaturedTitleDetails {
        let logos = (images?.logos ?? []).prefix(80).compactMap { logo -> FeaturedTitleDetails.Logo? in
            guard let path = logo.filePath, path.hasPrefix("/"), path.utf8.count <= 96,
                  let ratio = logo.aspectRatio, ratio.isFinite, ratio > 0 else { return nil }
            return .init(filePath: path, language: logo.iso6391, aspectRatio: ratio,
                         voteAverage: logo.voteAverage ?? 0, width: logo.width ?? 0)
        }
        let minutes = (runtime ?? 0) > 0 ? runtime : episodeRunTime?.first
        return FeaturedTitleDetails(
            titleID: titleID, type: type, overview: overview, genres: (genres ?? []).prefix(8).map(\.name),
            runtimeMinutes: type == .movie ? minutes : nil,
            seasonCount: type == .series ? numberOfSeasons : nil,
            contentRating: certification(type: type, region: region), logos: logos)
    }

    /// Exactly one distinct, plausible code in the region, or none.
    private func certification(type: MediaType, region: CatalogLocale.Region) -> String? {
        guard let entries = (type == .movie ? releaseDates : contentRatings)?.results, entries.count <= 256 else { return nil }
        var codes: Set<String> = []
        for entry in entries where entry.iso31661 == region.rawValue {
            let values = type == .movie ? (entry.releaseDates ?? []).prefix(64).compactMap(\.certification)
                : [entry.rating].compactMap { $0 }
            for value in values {
                let code = value.trimmingCharacters(in: .whitespaces)
                guard !code.isEmpty, code.uppercased() != "N/A", code.utf8.count <= 16,
                      code.allSatisfy({ $0.isLetter || $0.isNumber || " +-".contains($0) }) else { continue }
                codes.insert(code)
            }
        }
        return codes.count == 1 ? codes.first : nil
    }
}
