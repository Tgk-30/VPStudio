import Foundation

extension Notification.Name {
    static let yawfCatalogConnectionDidChange = Self("yawfCatalogConnectionDidChange")
}

// Neither credentials nor cookies leave the existing YAWF client.
struct YAWFCatalogAccess: Sendable, Equatable {
    let client: YAWFStreamClient
    let generation: UUID

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.client === rhs.client && lhs.generation == rhs.generation
    }

    func read<Value: Decodable>(_ endpoint: YAWFCatalogEndpoint, as: Value.Type = Value.self) async throws -> Value {
        let data = try await client.catalogResponse(endpoint, generation: generation)
        do { return try JSONDecoder().decode(Value.self, from: data) }
        catch { throw YAWFStreamError.invalidResponse }
    }
}

enum YAWFCatalogError: LocalizedError, Equatable {
    case connectionChanged
    case sessionExpired
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .connectionChanged: "The YAWF Stream connection changed. Try again on the current connection."
        case .sessionExpired: "The YAWF Stream session ended. Retry, or reconnect in YAWF Stream settings."
        case .accessDenied: "This YAWF Stream profile does not have access to these results."
        }
    }
}

enum YAWFCatalogEndpoint: Sendable {
    case search(String, type: MediaType?, page: Int)
    case detail(String, type: MediaType)
    case seasons(Int)
    case episodes(Int, season: Int)
    case category(String, type: MediaType, page: Int)
    case genres(MediaType)
    case discover(MediaType, DiscoverFilters)
    case discoverHome
    case catalogIdentity
    case viewingHistory
    case calendarMovies
    case calendarEpisodes([YAWFCalendarSeries])
    /// `GET /api/omdb/:imdbId`: the server's OMDb scores for one title.
    case omdbRatings(String)

    var path: [String] {
        switch self {
        case .search: ["api", "search"]
        case .detail: ["api", "media", "detail"]
        case .seasons: ["api", "media", "seasons"]
        case .episodes: ["api", "media", "episodes"]
        case .category: ["api", "catalog", "category"]
        case .genres: ["api", "genres"]
        case .discover: ["api", "catalog", "discover"]
        case .discoverHome: ["api", "discover", "home"]
        case .catalogIdentity: ["api", "auth", "session"]
        case .viewingHistory: ["api", "history"]
        case .calendarMovies: ["api", "calendar", "movies"]
        case .calendarEpisodes: ["api", "calendar", "upcoming"]
        case .omdbRatings(let imdbID): ["api", "omdb", imdbID]
        }
    }

    var query: [URLQueryItem] {
        switch self {
        case let .search(query, type, page):
            return Self.items(["q": query, "type": type?.rawValue ?? "all", "page": String(page)])
        case let .detail(id, type):
            return Self.items(["id": id, "type": type.rawValue])
        case .seasons(let tmdb):
            return Self.items(["tmdbId": String(tmdb)])
        case let .episodes(tmdb, season):
            return Self.items(["tmdbId": String(tmdb), "season": String(season)])
        case let .category(category, type, page):
            return Self.items(["category": category, "type": type.rawValue, "page": String(page)])
        case .genres(let type):
            return Self.items(["type": type.rawValue])
        case let .discover(type, filters):
            var values = ["type": type.rawValue, "page": String(filters.page), "sort_by": filters.sortBy.tmdbValue(for: type)]
            let genres = Set(filters.genreIds + (filters.genreId.map { [$0] } ?? [])).sorted()
            if !genres.isEmpty { values["with_genres"] = genres.map(String.init).joined(separator: ",") }
            if let year = filters.year { values[type == .movie ? "primary_release_year" : "first_air_date_year"] = String(year) }
            if let language = filters.language { values["language"] = language }
            if let language = filters.originalLanguage { values["with_original_language"] = language }
            if let rating = filters.minRating { values["vote_average.gte"] = String(rating) }
            if let votes = filters.minVotes ?? (filters.minRating == nil ? nil : 100) { values["vote_count.gte"] = String(votes) }
            if let runtime = filters.maxRuntimeMinutes, type == .movie { values["with_runtime.lte"] = String(runtime) }
            let dateKey = type == .movie ? (filters.usesCatalogSemantics ? "primary_release_date" : "release_date") : "first_air_date"
            if let from = filters.releaseDateGte { values["\(dateKey).gte"] = from }
            if let through = filters.releaseDateLte { values["\(dateKey).lte"] = through }
            return Self.items(values)
        case .viewingHistory: return Self.items(["limit": String(YAWFViewingHistory.limit)])
        case .calendarMovies, .calendarEpisodes, .discoverHome, .catalogIdentity, .omdbRatings: return []
        }
    }

    private static func items(_ values: [String: String]) -> [URLQueryItem] {
        values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    }
}

/// Server Mode uses the same public account-scoped catalog endpoints as the
/// desktop client. Do not claim IMDb ratings for its TMDB vote averages.
struct YAWFCatalogProvider: MetadataProvider, DetailMetadataProviding {
    let access: YAWFCatalogAccess

    // One series per provider, scoped to this exact connection generation.
    // A normal detail → guide visit needs no second identity request.
    private actor GuideIdentity {
        private var last: (tmdb: Int, imdb: String?)?
        private var seasonList: (tmdb: Int, rows: [Season])?

        func remember(_ seasons: [Season], tmdb: Int) { seasonList = (tmdb, seasons) }
        func matchingSeasons(tmdb: Int, season: Int, count: Int) -> [Season]? {
            guard let seasonList, seasonList.tmdb == tmdb,
                  seasonList.rows.first(where: { $0.seasonNumber == season })?.episodeCount == count else { return nil }
            return seasonList.rows
        }

        func remember(_ item: Title) { last = (item.tmdbId, IMDbIdentifierPolicy.normalizedID(from: item.id)) }
        func imdbID(for tmdb: Int) -> String? { last?.tmdb == tmdb ? last?.imdb : nil }
    }
    private let guideIdentity = GuideIdentity()
    var detailLookupPreference: DetailMetadataLookupPreference { .tmdbOrStableID }
    var supportsReleaseCalendar: Bool { true }
    var supportsAdvancedDiscoveryFilters: Bool { true }
    var capabilities: MetadataProviderCapabilities {
        var result = MetadataProviderCapabilities.conservative
        result.discoverySemantics = .live
        result.artworkCoverage = .posterAndBackdrop
        result.supportsYearFiltering = true
        result.supportsReleaseDateRangeFiltering = true
        return result
    }

    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        try await YAWFReleaseCalendar.movieReleases(access: access).filter { $0.source == source }
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf16.count <= 200,
              (1...500).contains(page) else {
            throw YAWFStreamError.invalidResponse
        }
        return try await searchResult(.search(query, type: type, page: page), page: page, type: type)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        var result = try await search(query: query, type: type, page: page)
        // Server search accepts type and page, not a release year. Filter the
        // validated rows without changing the server's next-page cursor.
        result.items = TitleSearchQueryPolicy.items(result.items, matchingType: nil, year: year)
        return result
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        try await detail(id: id, type: type).item.mediaItem
    }

    func getDetailPage(id: String, type: MediaType) async throws -> DetailMetadataPage {
        let response = try await detail(id: id, type: type)
        return DetailMetadataPage(item: response.item.mediaItem, related: response.related, cast: response.cast)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        try await searchResult(.category("trending", type: type, page: page), page: page, type: type)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        try await searchResult(.category(category.rawValue, type: type, page: page), page: page, type: type)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        let genres = Set(filters.genreIds + (filters.genreId.map { [$0] } ?? []))
        guard genres.count <= 100, genres.allSatisfy({ $0 > 0 }),
              filters.minRating.map({ $0.isFinite && (0...10).contains($0) }) ?? true,
              filters.minVotes.map({ (0...1_000_000_000).contains($0) }) ?? true,
              filters.maxRuntimeMinutes.map({ (1...1_440).contains($0) }) ?? true,
              [filters.releaseDateGte, filters.releaseDateLte].compactMap({ $0 })
                  .allSatisfy({ ReleaseCalendarDay(rawValue: $0) != nil }) else { throw YAWFStreamError.invalidResponse }
        return try await searchResult(.discover(type, filters), page: filters.page, type: type)
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        let response: Genres = try await access.read(.genres(type))
        guard response.genres.count <= 128 else { throw YAWFStreamError.invalidResponse }
        return response.genres
    }

    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        guard page == 1 else { return .init(items: [], page: page, totalPages: 1, totalResults: 0) }
        let response = try await detail(id: "tmdb-\(tmdbId)", type: type)
        let rows = response.related
        return .init(items: rows, page: 1, totalPages: 1, totalResults: rows.count)
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        guard tmdbId > 0 else { throw YAWFStreamError.invalidResponse }
        let response: YAWFEpisodeGuide.Seasons = try await access.read(.seasons(tmdbId))
        let seasons = try response.validated(tmdbID: tmdbId)
        if tmdbId == YAWFEpisodeGuide.parentTMDB { await guideIdentity.remember(seasons, tmdb: tmdbId) }
        return seasons
    }

    static func validatedSeasons(_ seasons: [Season]) throws -> [Season] {
        var seen = Set<Int>()
        guard seasons.count <= 1_000, seasons.allSatisfy({
            (0...200).contains($0.seasonNumber) && seen.insert($0.seasonNumber).inserted
                && !$0.name.isEmpty && $0.name.utf8.count <= 320
        }) else { throw YAWFStreamError.invalidResponse }
        return seasons
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        guard tmdbId > 0, (0...200).contains(season) else { throw YAWFStreamError.invalidResponse }
        let response: YAWFEpisodeGuide.Episodes = try await access.read(.episodes(tmdbId, season: season))
        try YAWFEpisodeGuide.validate(numbering: response.numbering, version: response.guideVersion, tmdbID: tmdbId)
        var imdb: String?
        var seasons: [Season]?
        if response.numbering == "cinemeta" {
            imdb = await guideIdentity.imdbID(for: tmdbId)
            if imdb == nil { imdb = try await detail(id: "tmdb-\(tmdbId)", type: .series).item.id }
            if YAWFEpisodeGuide.sequelSeason(mediaID: imdb, season: season) != nil {
                // Reuse only a validated list whose count agrees with this fresh
                // response. A new season or release must recheck the boundary.
                seasons = await guideIdentity.matchingSeasons(tmdb: tmdbId, season: season, count: response.episodes.count)
                if seasons == nil { seasons = try await getSeasons(tmdbId: tmdbId) }
            }
        }
        return try response.validated(tmdbID: tmdbId, imdbID: imdb, season: season, seasons: seasons)
    }

    static func validatedEpisodes(_ episodes: [Episode], tmdbId: Int, season: Int) throws -> [Episode] {
        var seen = Set<Int>()
        guard tmdbId > 0, (0...200).contains(season), episodes.count <= 1_000, episodes.allSatisfy({
            $0.mediaId == "tmdb-\(tmdbId)" && $0.seasonNumber == season
                && $0.id == "\(tmdbId)-s\(season)e\($0.episodeNumber)"
                && EpisodePlaybackCoordinate(season: season, episode: $0.episodeNumber) != nil
                && seen.insert($0.episodeNumber).inserted
        }) else { throw YAWFStreamError.invalidResponse }
        return episodes
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        let response = try await detail(id: "tmdb-\(tmdbId)", type: type)
        return .init(imdbId: IMDbIdentifierPolicy.appScopedID(in: response.item.id), tvdbId: nil)
    }

    private func searchResult(_ endpoint: YAWFCatalogEndpoint, page: Int, type: MediaType?) async throws -> MetadataSearchResult {
        guard (1...500).contains(page) else { throw YAWFStreamError.invalidResponse }
        let response: SearchPage = try await access.read(endpoint)
        guard response.page == page, (0...500).contains(response.totalPages),
              response.totalResults >= 0, response.items.count <= 100 else { throw YAWFStreamError.invalidResponse }
        let rows = try response.items.map { row in
            guard type == nil || row.type == type else { throw YAWFStreamError.invalidResponse }
            return try row.preview()
        }
        return .init(items: rows, page: page, totalPages: max(1, response.totalPages), totalResults: response.totalResults)
    }

    private func detail(id: String, type: MediaType) async throws -> Detail {
        let imdb = IMDbIdentifierPolicy.appScopedID(in: id)
        let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: id)
        guard let target = imdb ?? tmdb.map({ "tmdb-\($0)" }) else {
            throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError(id)
        }
        let response: Detail = try await access.read(.detail(target, type: type))
        guard response.item.type == type,
              response.item.id == "tmdb-\(response.item.tmdbId)" || IMDbIdentifierPolicy.appScopedID(in: response.item.id) == response.item.id,
              response.item.tmdbId > 0, tmdb == nil || response.item.tmdbId == tmdb,
              imdb == nil || response.item.id == imdb else { throw YAWFStreamError.invalidResponse }
        try response.item.validate()
        if type == .series { await guideIdentity.remember(response.item) }
        return response
    }

    private struct SearchPage: Decodable {
        let items: [Title]
        let page: Int
        let totalPages: Int
        let totalResults: Int
    }
    private struct Detail: Decodable {
        let item: Title
        let related: [MediaPreview]
        let cast: [TitleCastMember]

        private enum CodingKeys: CodingKey { case item, related, cast }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            item = try container.decode(Title.self, forKey: .item)

            // Only the requested title is required. Consume one optional row
            // at a time so a broken credit or suggestion can't take it down.
            var titles: [MediaPreview] = []
            var titleIDs = Set<String>()
            if var rows = try? container.nestedUnkeyedContainer(forKey: .related),
               let count = rows.count, count <= 100 {
                while !rows.isAtEnd, let entry = try? rows.superDecoder() {
                    guard let preview = try? Title(from: entry).preview(),
                          preview.type == item.type, preview.tmdbId != item.tmdbId,
                          titleIDs.insert(preview.id).inserted else { continue }
                    titles.append(preview)
                }
            }
            related = titles

            var members: [TitleCastMember] = []
            var personIDs = Set<Int>()
            if var rows = try? container.nestedUnkeyedContainer(forKey: .cast) {
                while !rows.isAtEnd, rows.currentIndex < 160, members.count < 20,
                      let entry = try? rows.superDecoder() {
                    guard let member = try? Credit(from: entry).member,
                          personIDs.insert(member.id).inserted else { continue }
                    members.append(member)
                }
            }
            cast = members
        }
    }

    private struct Credit: Decodable {
        let id: Int
        let name: String
        let character: String?
        let profileURL: String?

        var member: TitleCastMember? {
            guard id > 0, let name = Self.label(name) else { return nil }
            return TitleCastMember(id: id, name: name, character: character.flatMap(Self.label), profilePath: portrait)
        }

        private static func label(_ value: String) -> String? {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return String(text.prefix(250))
        }

        // The server supplies a complete w185 URL. Keep only the image
        // filename and let the same artwork policy as TMDB rebuild the URL.
        private var portrait: String? {
            let prefix = "https://image.tmdb.org/t/p/w185/"
            guard let profileURL, profileURL.hasPrefix(prefix), profileURL.utf8.count <= 256 else { return nil }
            let file = String(profileURL.dropFirst(prefix.count))
            guard file.wholeMatch(of: #/[A-Za-z0-9_-]+\.(jpg|jpeg|png|webp)/#) != nil else { return nil }
            return "/" + file
        }
    }
    private struct Genres: Decodable { let genres: [Genre] }

    struct Title: Decodable {
        let id: String
        let type: MediaType
        let title: String
        let year: Int?
        let posterPath: String?
        let backdropPath: String?
        let tmdbId: Int
        let overview: String?
        let genres: [String]?
        let runtime: Int?
        let status: String?

        func validate() throws {
            guard tmdbId > 0, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 320,
                  (overview?.utf8.count ?? 0) <= 16_384, (genres?.count ?? 0) <= 64,
                  (posterPath?.utf8.count ?? 0) <= 2_048, (backdropPath?.utf8.count ?? 0) <= 2_048
            else { throw YAWFStreamError.invalidResponse }
        }

        func preview() throws -> MediaPreview {
            try validate()
            guard id == "tmdb-\(tmdbId)" else { throw YAWFStreamError.invalidResponse }
            return .init(id: "\(type.rawValue)-tmdb-\(tmdbId)", type: type, title: title, year: year,
                         posterPath: posterPath, backdropPath: backdropPath, tmdbId: tmdbId)
        }

        var mediaItem: MediaItem {
            .init(id: "\(type.rawValue)-\(id.hasPrefix("tt") ? "omdb-" : "")\(id)", type: type, title: title,
                  year: year, posterPath: posterPath, backdropPath: backdropPath, overview: overview,
                  genres: genres ?? [], runtime: runtime, status: status, tmdbId: tmdbId)
        }
    }
}
