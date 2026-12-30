import Foundation

/// A title's YouTube trailer from TMDB's `/videos` list. Only the video key is
/// kept; the app never downloads or scrapes the video. It plays in YouTube's
/// own privacy-enhanced embed, or opens in the YouTube app.
struct TitleTrailer: Equatable, Sendable {
    let youTubeKey: String
    let name: String?

    init?(youTubeKey: String, name: String? = nil) {
        // YouTube ids are short URL-safe tokens. Anything else is not trusted
        // into a URL.
        guard (6...20).contains(youTubeKey.count),
              youTubeKey.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        self.youTubeKey = youTubeKey
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed?.isEmpty == false ? String(trimmed!.prefix(200)) : nil
    }

    /// Same embed and options as YAWF Stream's trailer dialog, plus inline
    /// playback inside the sheet.
    var embedURL: URL {
        URL(string: "https://www.youtube-nocookie.com/embed/\(youTubeKey)?autoplay=1&rel=0&modestbranding=1&playsinline=1")!
    }

    /// Opens in the YouTube app when it is installed, otherwise in Safari.
    var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=\(youTubeKey)")! }

    /// YAWF Stream's choice: an official Trailer, any Trailer, an official
    /// Teaser, any Teaser, then the first YouTube video. That choice is made
    /// among videos in `language` (the catalog language) first, then among all.
    static func preferred(in videos: [TMDBVideoList.Video], language: String? = nil) -> TitleTrailer? {
        let usable = videos.compactMap { video -> (video: TMDBVideoList.Video, trailer: TitleTrailer)? in
            guard video.site == "YouTube", let trailer = TitleTrailer(youTubeKey: video.key ?? "", name: video.name)
            else { return nil }
            return (video, trailer)
        }
        if let language, let local = choose(usable.filter { $0.video.language == language }) { return local }
        return choose(usable)
    }

    private static func choose(_ candidates: [(video: TMDBVideoList.Video, trailer: TitleTrailer)]) -> TitleTrailer? {
        let pick = candidates.first { $0.video.type == "Trailer" && $0.video.official == true }
            ?? candidates.first { $0.video.type == "Trailer" }
            ?? candidates.first { $0.video.type == "Teaser" && $0.video.official == true }
            ?? candidates.first { $0.video.type == "Teaser" }
            ?? candidates.first
        return pick?.trailer
    }
}

/// TMDB `/{movie|tv}/{id}/videos`. A malformed row is skipped, not fatal.
struct TMDBVideoList: Decodable, Sendable {
    struct Video: Decodable, Sendable, Equatable {
        let key: String?
        let site: String?
        let type: String?
        let official: Bool?
        let name: String?
        let language: String?

        init(key: String?, site: String?, type: String?, official: Bool?, name: String? = nil, language: String? = nil) {
            self.key = key; self.site = site; self.type = type; self.official = official; self.name = name
            self.language = language
        }

        // TMDBService decodes with convertFromSnakeCase, which turns
        // `iso_639_1` into `iso6391`; a plain decoder sees the original.
        enum CodingKeys: String, CodingKey {
            case key, site, type, official, name, convertedLanguage = "iso6391", language = "iso_639_1"
        }

        init(from decoder: Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            key = try? container?.decodeIfPresent(String.self, forKey: .key)
            site = try? container?.decodeIfPresent(String.self, forKey: .site)
            type = try? container?.decodeIfPresent(String.self, forKey: .type)
            official = try? container?.decodeIfPresent(Bool.self, forKey: .official)
            name = try? container?.decodeIfPresent(String.self, forKey: .name)
            language = (try? container?.decodeIfPresent(String.self, forKey: .convertedLanguage))
                ?? (try? container?.decodeIfPresent(String.self, forKey: .language))
        }
    }

    let results: [Video]

    enum CodingKeys: String, CodingKey { case results }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        results = Array(((try? container.decodeIfPresent([Video].self, forKey: .results)) ?? []).prefix(100))
    }
}

/// Finds the trailer for the open title with the configured TMDB key. No TMDB
/// key means no trailer action, as in YAWF Stream.
/// Trailers come from the same catalog the rest of the title page uses, so a
/// page built on an injected catalog never makes a request of its own.
protocol TitleTrailerProviding: Sendable {
    func findByImdbId(_ imdbId: String, type: MediaType) async throws -> Int?
    func getTrailer(tmdbId: Int, type: MediaType) async throws -> TitleTrailer?
}

extension TMDBService: TitleTrailerProviding {}

enum TitleTrailerLookup {
    struct Request: Equatable, Sendable {
        let apiKey: String
        let plan: MetadataProviderPlan
        let locale: CatalogLocale
        let type: MediaType
        let tmdbID: Int?
        let imdbID: String?

        init?(item: MediaItem?, configuration: MetadataProviderConfiguration) {
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.isEnabled { return nil }
            #endif
            guard let item, item.type == .movie || item.type == .series,
                  let key = configuration.tmdbApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty
            else { return nil }
            let tmdbID = item.tmdbId.flatMap { $0 > 0 ? $0 : nil }
                ?? MetadataProviderIdentifierPolicy.tmdbID(from: item.id)
            let imdbID = IMDbIdentifierPolicy.appScopedID(in: item.id)
            guard tmdbID != nil || imdbID != nil else { return nil }
            self.apiKey = key
            self.plan = configuration.tmdbPlan
            self.locale = configuration.catalogLocale
            self.type = item.type
            self.tmdbID = tmdbID
            self.imdbID = imdbID
        }
    }

    static func load(_ request: Request, using provider: any Sendable) async -> TitleTrailer? {
        guard let service = provider as? any TitleTrailerProviding else { return nil }
        var tmdbID = request.tmdbID
        if tmdbID == nil, let imdbID = request.imdbID {
            tmdbID = try? await service.findByImdbId(imdbID, type: request.type)
        }
        guard let tmdbID, !Task.isCancelled else { return nil }
        return try? await service.getTrailer(tmdbId: tmdbID, type: request.type)
    }

    /// YouTube is an outside connection: only Standard privacy mode allows it.
    static func isAllowed(in mode: NetworkMode) -> Bool { mode == .standard }

    static let blockedMessage = "Trailers are turned off in this privacy mode."
}
