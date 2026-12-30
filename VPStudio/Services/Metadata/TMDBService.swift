import Foundation
import os

private enum TMDBResponseLimits {
    static let pageResults = 50
    static let imageAssets = 80
    static let expandedImagePreviewEnrichmentItems = 8
    static let personCredits = 160
    static let seasonEpisodes = 256
}

actor TMDBService: MetadataProvider {
    nonisolated var supportsEarlyTitleResults: Bool { true }
    nonisolated let supportsReleaseCalendar = true
    nonisolated let supportsAdvancedDiscoveryFilters = true
    nonisolated let supportsTitlePeople = true

    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember] {
        guard tmdbId > 0 else { throw TMDBError.invalidURL("title-cast") }
        let response: TMDBTitleCastResponse = try await request(
            path: "/\(type.tmdbPath)/\(tmdbId)/credits", params: ["language": locale.language.rawValue])
        return response.cast
    }

    func getTitleBilling(for target: TitleRatingTarget) async throws -> TitleBilling {
        guard target.region == locale.region else { throw TMDBError.invalidResponse }
        // Enrich the existing cast request, not the critical path to Play.
        let ratings = target.type == .movie ? "release_dates" : "content_ratings"
        let response: TMDBTitleBillingResponse = try await request(
            path: "/\(target.type.tmdbPath)/\(target.tmdbID)",
            params: ["append_to_response": "credits,external_ids,\(ratings)", "language": locale.language.rawValue])
        guard response.id == target.tmdbID else { throw TMDBError.invalidResponse }
        let cast: [TitleCastMember]
        if let credits = response.credits {
            cast = credits.cast
        } else {
            try Task.checkCancellation()
            cast = try await getTitleCast(tmdbId: target.tmdbID, type: target.type)
        }
        return TitleBilling(cast: cast, rating: response.rating(for: target))
    }

    func getFeaturedDetails(for item: MediaPreview) async throws -> FeaturedTitleDetails {
        guard let tmdbId = item.tmdbId, tmdbId > 0 else { throw TMDBError.invalidURL("featured-details") }
        let type = item.type
        let ratings = type == .movie ? "release_dates" : "content_ratings"
        let language = String(locale.language.rawValue.prefix(2))
        let response: TMDBFeaturedDetailsResponse = try await request(
            path: "/\(type.tmdbPath)/\(tmdbId)",
            params: ["append_to_response": "images,\(ratings)", "language": locale.language.rawValue,
                     "include_image_language": language == "en" ? "en,null" : "\(language),en,null"])
        guard response.id == tmdbId else { throw TMDBError.invalidResponse }
        return response.details(titleID: item.id, type: type, region: locale.region)
    }

    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] {
        guard tmdbId > 0 else { throw TMDBError.invalidURL("person-credits") }
        let response: TMDBPersonCombinedCreditsResponse = try await request(
            path: "/person/\(tmdbId)/combined_credits", params: ["language": locale.language.rawValue])
        return response.filmography
    }

    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(
            path: "/movie/\(source.rawValue)", params: ["language": locale.language.rawValue, "page": "1"])
        return response.results.compactMap { row in
            guard row.id > 0, let media = row.toMediaPreview(), media.type == .movie,
                  let rawDate = row.releaseDate, let date = ReleaseCalendarDay(rawValue: rawDate) else { return nil }
            return CalendarMovieRelease(media: media, date: date, source: source)
        }
    }

    nonisolated let capabilities = MetadataProviderCapabilities(
        suppliesIMDbRatings: false,
        supportsYearFiltering: true,
        supportsGenreFiltering: true,
        supportsReleaseDateRangeFiltering: true,
        supportsOriginalLanguageFiltering: true,
        acceptsLegacyNumericIdentifiers: true,
        supportsPersonCreditSearch: true,
        discoverySemantics: .live,
        artworkCoverage: .posterAndBackdrop
    )

    nonisolated var supportsPersonCreditSearch: Bool { capabilities.supportsPersonCreditSearch }

    private static let qaLogger = Logger(subsystem: "com.tgk30.VPStudio", category: "qa.tmdb")
    private static let maximumRateLimitAttempts = 3
    private static let initialBackoffNanoseconds: UInt64 = 500_000_000
    private static let maximumBackoffNanoseconds: UInt64 = 4_000_000_000

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.metadata)
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    private static let defaultBaseURL = "https://api.themoviedb.org/3"
    private let apiKey: String
    private let baseURL: String
    private let plan: MetadataProviderPlan
    private let locale: CatalogLocale
    private let session: URLSession
    private var lastGuideIdentity: (imdb: String, tmdb: Int)?
    private var continuationGuide: (seasons: [Season], expires: ContinuousClock.Instant)?
    private let sleeper: @Sendable (UInt64) async throws -> Void

    private enum Authentication {
        case bearerToken(String)
        case apiKeyQuery(String)
    }

    init(
        apiKey: String,
        plan: MetadataProviderPlan = .free,
        locale: CatalogLocale = .init(),
        session: URLSession? = nil,
        sleeper: @escaping @Sendable (UInt64) async throws -> Void = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.init(apiKey: apiKey, plan: plan, locale: locale, session: session, sleeper: sleeper, baseURL: Self.defaultBaseURL)
    }

    #if DEBUG
    /// QA only: the Settings key check against an accepted loopback mock
    /// (`QALoopbackServiceOverride`), with the mock's address and no other change.
    init(apiKey: String, plan: MetadataProviderPlan, session: URLSession?, qaMockBaseURL: URL) {
        let base = qaMockBaseURL.absoluteString
        self.init(apiKey: apiKey, plan: plan, locale: .init(), session: session,
                  sleeper: { try await Task.sleep(nanoseconds: $0) },
                  baseURL: base.hasSuffix("/") ? String(base.dropLast()) : base)
    }
    #endif

    private init(apiKey: String, plan: MetadataProviderPlan, locale: CatalogLocale, session: URLSession?,
                 sleeper: @escaping @Sendable (UInt64) async throws -> Void, baseURL: String) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.plan = plan
        self.locale = locale
        self.session = session ?? Self.defaultSession
        self.sleeper = sleeper
    }

    func search(query: String, type: MediaType?, page: Int = 1) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    func search(query: String, type: MediaType?, page: Int = 1, year: Int? = nil, language: String? = nil) async throws -> MetadataSearchResult {
        let path = type.map { "/search/\($0.tmdbPath)" } ?? "/search/multi"
        var params = ["query": query, "page": String(page), "include_adult": "false", "language": language ?? locale.language.rawValue]
        if let year, let type {
            params[type.tmdbSearchYearParameterName] = String(year)
        }
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(path: path, params: params)
        return await metadataSearchResult(from: response)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        let tmdbId: String
        var resolvedIMDbID: String?
        if let extracted = extractTMDBID(from: id) { tmdbId = extracted }
        else if id.allSatisfy(\.isNumber) { tmdbId = id }
        else if let imdbID = IMDbIdentifierPolicy.appScopedID(in: id),
                let found = try await findByImdbId(imdbID, type: type) {
            guard found > 0 else { throw TMDBError.invalidResponse }
            resolvedIMDbID = imdbID
            tmdbId = String(found)
        } else { throw TMDBError.notFound(id) }

        let response: TMDBDetailResponse = try await request(
            path: "/\(type.tmdbPath)/\(tmdbId)",
            params: [
                "append_to_response": plan.usesPaidResources ? "external_ids,credits,images" : "external_ids,credits",
                "language": locale.language.rawValue,
            ]
        )
        if let resolvedIMDbID {
            // A /find candidate alone does not establish the identity of a
            // subsequent detail payload or make a missing title displayable.
            let title = type == .movie ? response.title : response.name
            guard String(response.id) == tmdbId,
                  IMDbIdentifierPolicy.normalizedID(from: response.externalIds?.imdbId) == resolvedIMDbID,
                  title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw TMDBError.invalidResponse
            }
        }
        var item = response.toMediaItem(type: type, prefersExpandedImages: plan.usesPaidResources)
        if response.id > 0, Int(tmdbId) == response.id {
            item.catalogOriginalTitle = MediaItem.normalizedCatalogOriginalTitle(type == .movie ? response.originalTitle : response.originalName)
        }
        return item
    }

    /// Artwork-only compatibility lookups do not need a second full-detail
    /// request: TMDb's `/find/{imdb_id}` payload already carries the poster,
    /// backdrop, title, year, and TMDb id needed for a guarded merge. Keeping
    /// the requested IMDb identity on the candidate lets Composite verify the
    /// join without promoting any TMDb metadata or vote into OMDb authority.
    func getArtworkCandidate(id: String, type: MediaType) async throws -> MediaItem {
        guard let imdbID = IMDbIdentifierPolicy.appScopedID(in: id) else {
            return try await getDetail(id: id, type: type)
        }

        let response: TMDBFindResponse = try await request(
            path: "/find/\(imdbID)",
            params: ["external_source": "imdb_id", "language": locale.language.rawValue]
        )
        let candidates = type == .movie ? response.movieResults : response.tvResults
        let result = candidates.first
        guard let preview = result?.toMediaPreview(), preview.type == type else {
            throw TMDBError.notFound(id)
        }
        let canonicalID = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: type)
            ?? "\(type.rawValue)-omdb-\(imdbID)"
        var item = MediaItem(
            id: canonicalID,
            type: type,
            title: preview.title,
            year: preview.year,
            posterPath: preview.posterPath,
            backdropPath: preview.backdropPath,
            overview: result?.overview,
            genres: [],
            imdbRating: nil,
            runtime: nil,
            status: nil,
            tmdbId: preview.tmdbId,
            lastFetched: Date()
        )
        if candidates.count == 1, let result, result.id > 0 {
            item.catalogOriginalTitle = MediaItem.normalizedCatalogOriginalTitle(type == .movie ? result.originalTitle : result.originalName)
        }
        return item
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow = .week, page: Int = 1) async throws -> MetadataSearchResult {
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(
            path: "/trending/\(type.tmdbPath)/\(timeWindow.rawValue)",
            params: ["page": String(page), "language": locale.language.rawValue]
        )
        return await metadataSearchResult(from: response)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int = 1) async throws -> MetadataSearchResult {
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(
            path: "/\(type.tmdbPath)/\(category.rawValue)",
            params: ["page": String(page), "language": locale.language.rawValue]
        )
        return await metadataSearchResult(from: response)
    }

    /// TMDb's own related-titles list for a title. Capped to one page: this backs a
    /// single Detail rail, not a browsable surface.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int = 1) async throws -> MetadataSearchResult {
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(
            path: "/\(type.tmdbPath)/\(tmdbId)/recommendations",
            params: ["page": String(max(1, page)), "language": locale.language.rawValue]
        )
        return await metadataSearchResult(from: response)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        var params: [String: String] = [
            "page": String(filters.page), "sort_by": filters.sortBy.tmdbValue(for: type),
            "language": filters.language ?? locale.language.rawValue, "include_adult": "false",
        ]
        if !filters.genreIds.isEmpty {
            let genres = Set(filters.genreIds + (filters.genreId.map { [$0] } ?? [])).sorted()
            guard genres.count <= 100, genres.allSatisfy({ $0 > 0 }) else { throw URLError(.badURL) }
            params["with_genres"] = genres.map(String.init).joined(separator: ",")
        } else if let g = filters.genreId { params["with_genres"] = String(g) }
        if let y = filters.year { params[type == .movie ? "primary_release_year" : "first_air_date_year"] = String(y) }
        if let r = filters.minRating { params["vote_average.gte"] = String(r); params["vote_count.gte"] = "100" }
        if let votes = filters.minVotes {
            guard (0...1_000_000_000).contains(votes) else { throw URLError(.badURL) }
            params["vote_count.gte"] = String(votes)
        }
        if let runtime = filters.maxRuntimeMinutes, type == .movie {
            guard (1...1_440).contains(runtime) else { throw URLError(.badURL) }
            params["with_runtime.lte"] = String(runtime)
        }

        // Date range bounds
        let movieDateKey = filters.usesCatalogSemantics ? "primary_release_date" : "release_date"
        let gteKey = type == .movie ? "\(movieDateKey).gte" : "first_air_date.gte"
        let lteKey = type == .movie ? "\(movieDateKey).lte" : "first_air_date.lte"
        if let gte = filters.releaseDateGte { params[gteKey] = gte }
        if let lte = filters.releaseDateLte { params[lteKey] = lte }

        // Original language filter (ISO 639-1)
        if let lang = filters.originalLanguage { params["with_original_language"] = lang }

        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(path: "/discover/\(type.tmdbPath)", params: params)
        return await metadataSearchResult(from: response)
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int = 1) async throws -> MetadataSearchResult {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
        }

        let personResponse: TMDBPagedResponse<TMDBPersonSearchResult> = try await request(
            path: "/search/person",
            params: [
                "query": trimmedQuery,
                "page": String(max(1, page)),
                "include_adult": "false",
                "language": locale.language.rawValue,
            ]
        )

        var credits: [TMDBPersonCredit] = []
        let people = personResponse.results.prefix(page == 1 ? 3 : 1)
        for person in people {
            do {
                let response: TMDBPersonCombinedCreditsResponse = try await request(
                    path: "/person/\(person.id)/combined_credits",
                    params: ["language": locale.language.rawValue]
                )
                credits.append(contentsOf: response.cast)
                credits.append(contentsOf: response.crew.filter(\.isDirectorLikeCredit))
            } catch {
                credits.append(contentsOf: person.knownFor ?? [])
            }
        }

        var seenIDs: Set<String> = []
        let items = credits
            .compactMap { $0.toMediaPreview() }
            .filter { preview in
                guard type == nil || preview.type == type else { return false }
                return seenIDs.insert(preview.id).inserted
            }
            .sorted { lhs, rhs in
                if (lhs.year ?? 0) != (rhs.year ?? 0) {
                    return (lhs.year ?? 0) > (rhs.year ?? 0)
                }
                return (lhs.imdbRating ?? 0) > (rhs.imdbRating ?? 0)
            }

        let limitedItems = Array(items.prefix(24))
        return MetadataSearchResult(
            items: limitedItems,
            page: 1,
            totalPages: 1,
            totalResults: limitedItems.count
        )
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        let response: TMDBGenresResponse = try await request(path: "/genre/\(type.tmdbPath)/list", params: ["language": locale.language.rawValue])
        return response.genres.map { Genre(id: $0.id, name: $0.name) }
    }

    // Player and cold bookmarks use the stable IMDb identity even with
    // TMDB as the sole catalog. Reuse only a confirmed /find + detail pair.
    private func guideID(_ id: String, type: MediaType) async throws -> Int {
        guard type == .series, !id.lowercased().hasPrefix("movie-") else {
            throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError(id)
        }
        if let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: id) { return tmdb }
        guard let imdb = IMDbIdentifierPolicy.appScopedID(in: id) else {
            throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError(id)
        }
        if let lastGuideIdentity, lastGuideIdentity.imdb == imdb { return lastGuideIdentity.tmdb }
        let item = try await getDetail(id: imdb, type: .series)
        guard let tmdb = item.tmdbId, tmdb > 0, IMDbIdentifierPolicy.appScopedID(in: item.id) == imdb,
              (imdb == YAWFEpisodeGuide.parentIMDb) == (tmdb == YAWFEpisodeGuide.parentTMDB),
              (imdb == YAWFEpisodeGuide.sequelIMDb) == (tmdb == YAWFEpisodeGuide.sequelTMDB)
        else { throw TMDBError.invalidResponse }
        try Task.checkCancellation()
        lastGuideIdentity = (imdb, tmdb)
        return tmdb
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await getSeasons(tmdbId: guideID(id, type: type))
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        try await getEpisodes(tmdbId: guideID(id, type: type), season: season)
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        let parent = tmdbId == YAWFEpisodeGuide.parentTMDB
        var params = ["language": locale.language.rawValue]
        if parent { params["append_to_response"] = "external_ids" }
        let response: TMDBTVDetailResponse = try await request(path: "/tv/\(tmdbId)", params: params)
        guard response.id == tmdbId else { throw TMDBError.invalidResponse }
        let seasons = response.catalog
        guard parent else { return seasons }
        continuationGuide = nil
        let boundary = YAWFEpisodeGuide.parentSeasons
        let original = seasons.filter { $0.seasonNumber <= boundary }
        if let imdb = response.externalIds?.imdbId, imdb != YAWFEpisodeGuide.parentIMDb { throw TMDBError.invalidResponse }
        guard response.externalIds?.imdbId == YAWFEpisodeGuide.parentIMDb,
              seasons.filter({ $0.seasonNumber > 0 }).map(\.seasonNumber).sorted() == Array(1...boundary)
        else { return original }

        do {
            let sequel: TMDBTVDetailResponse = try await request(path: "/tv/\(YAWFEpisodeGuide.sequelTMDB)", params: params)
            try Task.checkCancellation()
            let child = sequel.catalog.filter { $0.seasonNumber > 0 }.sorted { $0.seasonNumber < $1.seasonNumber }
            guard sequel.id == YAWFEpisodeGuide.sequelTMDB, sequel.externalIds?.imdbId == YAWFEpisodeGuide.sequelIMDb,
                  !child.isEmpty, child.count <= 200 - boundary,
                  child.enumerated().allSatisfy({ index, row in
                      row.id > 0 && row.seasonNumber == index + 1
                          && (1...TMDBResponseLimits.seasonEpisodes).contains(row.episodeCount)
                  }) else { return original }
            let guide = original + child.map { YAWFEpisodeGuide.appendedSeason($0, id: $0.id) }
            guard Set(guide.map(\.id)).count == guide.count else { return original }
            continuationGuide = (guide, .now.advanced(by: .seconds(300)))
            return guide
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return original
        }
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        let parentID = "series-tmdb-\(tmdbId)"
        let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: parentID, season: season)
        let sourceSeason = sequel ?? season
        let sourceID = sequel == nil ? tmdbId : YAWFEpisodeGuide.sequelTMDB
        var declaration: Season?
        if sequel != nil {
            let guide: [Season]
            if let continuationGuide, continuationGuide.expires > .now, EpisodeCatalogReadPolicy.freshSeason != season {
                guide = continuationGuide.seasons
            } else {
                guide = try await getSeasons(tmdbId: tmdbId)
            }
            guard let declared = guide.first(where: { $0.seasonNumber == season }) else { throw TMDBError.invalidResponse }
            declaration = declared
        }
        let response: TMDBSeasonResponse = try await request(path: "/tv/\(sourceID)/season/\(sourceSeason)",
                                                            params: ["language": locale.language.rawValue])
        if let number = response.seasonNumber, number != sourceSeason { throw TMDBError.invalidResponse }
        guard response.episodes.allSatisfy({
            ($0.showId == nil || $0.showId == sourceID) && ($0.seasonNumber == nil || $0.seasonNumber == sourceSeason)
        }) else { throw TMDBError.invalidResponse }
        let rows = response.episodes.map { Episode(
            id: "\(sourceID)-s\(sourceSeason)e\($0.episodeNumber)", mediaId: "series-tmdb-\(sourceID)",
            seasonNumber: sourceSeason, episodeNumber: $0.episodeNumber,
            title: $0.name, overview: $0.overview, airDate: $0.airDate,
            stillPath: $0.stillPath, runtime: $0.runtime
        ) }
        guard let declaration else { return rows }
        guard response.id == declaration.id, response.seasonNumber == sourceSeason,
              !response.truncated, rows.count == declaration.episodeCount,
              Set(response.episodes.map(\.id)).count == rows.count,
              response.episodes.allSatisfy({ $0.id > 0 && $0.seasonNumber == sourceSeason }),
              let display = YAWFEpisodeGuide.appendedEpisodes(rows, displaySeason: season, parentID: parentID)
        else { throw TMDBError.invalidResponse }
        return display
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        try await request(path: "/\(type.tmdbPath)/\(tmdbId)/external_ids", params: [:])
    }

    /// The title's preferred YouTube trailer, or nil when TMDB lists none.
    /// Videos in the catalog language come first, then English and untagged.
    func getTrailer(tmdbId: Int, type: MediaType) async throws -> TitleTrailer? {
        guard tmdbId > 0 else { return nil }
        let language = String(locale.language.rawValue.prefix(2))
        let response: TMDBVideoList = try await request(
            path: "/\(type.tmdbPath)/\(tmdbId)/videos",
            params: ["language": locale.language.rawValue,
                     "include_video_language": language == "en" ? "en,null" : "\(language),en,null"])
        return TitleTrailer.preferred(in: response.results, language: language)
    }

    func findByImdbId(_ imdbId: String, type: MediaType) async throws -> Int? {
        guard let normalizedIMDbID = IMDbIdentifierPolicy.appScopedID(in: imdbId) else {
            return nil
        }
        let response: TMDBFindResponse = try await request(
            path: "/find/\(normalizedIMDbID)",
            params: ["external_source": "imdb_id", "language": locale.language.rawValue]
        )
        return type == .movie ? response.movieResults.first?.id : response.tvResults.first?.id
    }

    private func request<T: Decodable>(path: String, params: [String: String]) async throws -> T {
        guard var components = URLComponents(string: baseURL + path) else { throw TMDBError.invalidURL(path) }
        guard let authentication = authenticationMode() else { throw TMDBError.unauthorized }

        var localized = params
        // This is a regional release window, not a country-of-origin filter
        // or a change to the viewer's maturity controls.
        if path == "/search/movie" || path == "/search/multi" || path == "/discover/movie"
            || ["/movie/popular", "/movie/top_rated", "/movie/now_playing", "/movie/upcoming"].contains(path) {
            localized["region"] = locale.region.rawValue
        }
        components.queryItems = localized.map { URLQueryItem(name: $0.key, value: $0.value) }
        if case .apiKeyQuery(let apiKey) = authentication {
            components.queryItems?.append(URLQueryItem(name: "api_key", value: apiKey))
        }

        guard let url = components.url else { throw TMDBError.invalidURL(path) }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if case .bearerToken(let token) = authentication {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else {
            // Legacy v3 API keys must ride in the query string for compatibility.
            // Mark those requests as non-cacheable so local/remote intermediaries
            // are less likely to retain full URLs containing the credential.
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        }

        let responseData = try await responseData(for: request, path: path)
        Self.logQAResponse(path: path, byteCount: responseData.count)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: responseData)
    }

    private static func logQAResponse(path: String, byteCount: Int) {
        guard QARuntimeOptions.isEnabled else { return }
        qaLogger.info("QA-TMDB path=\(path, privacy: .public) bytes=\(byteCount, privacy: .public)")
    }

    private func responseData(for request: URLRequest, path: String, attempt: Int = 0) async throws -> Data {
        let (data, response) = try await BoundedHTTPResponseLoader.data(
            for: request,
            session: session,
            redirectPolicy: .sameOrigin,
            isolatesSensitiveRequest: true,
            maximumBytes: HTTPResponseBudget.metadataProvider
        )
        guard let http = response as? HTTPURLResponse else { throw TMDBError.invalidResponse }

        switch http.statusCode {
        case 200...299:
            return data
        case 401:
            throw TMDBError.unauthorized
        case 404:
            throw TMDBError.notFound(path)
        case 429:
            guard attempt < Self.maximumRateLimitAttempts - 1 else {
                throw TMDBError.rateLimited
            }

            let delay = Self.retryDelayNanoseconds(
                from: http.value(forHTTPHeaderField: "Retry-After"),
                attempt: attempt
            )
            try await sleeper(delay)
            return try await responseData(for: request, path: path, attempt: attempt + 1)
        default:
            let body = String(data: data, encoding: .utf8) ?? ""
            throw TMDBError.httpError(http.statusCode, TMDBErrorRedactionPolicy.sanitized(body))
        }
    }

    private func authenticationMode() -> Authentication? {
        let trimmedCredential = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCredential.isEmpty else { return nil }

        if trimmedCredential.lowercased().hasPrefix("bearer ") {
            let token = trimmedCredential.dropFirst("bearer ".count).trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : .bearerToken(token)
        }

        if Self.looksLikeReadAccessToken(trimmedCredential) {
            return .bearerToken(trimmedCredential)
        }

        return .apiKeyQuery(trimmedCredential)
    }

    private static func looksLikeReadAccessToken(_ credential: String) -> Bool {
        let allowedJWTCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let segments = credential.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return false }

        return segments.allSatisfy { segment in
            !segment.isEmpty && segment.unicodeScalars.allSatisfy { allowedJWTCharacters.contains($0) }
        }
    }

    private static func retryDelayNanoseconds(from retryAfter: String?, attempt: Int) -> UInt64 {
        let exponentialDelay = min(
            maximumBackoffNanoseconds,
            initialBackoffNanoseconds * UInt64(1 << min(attempt, 3))
        )

        guard let parsedDelay = retryAfterDelay(from: retryAfter) else {
            return exponentialDelay
        }

        // Cap in Double space BEFORE converting — a hostile `Retry-After: 1e12` would make
        // UInt64(1e21) trap before the min() clamp runs.
        let cappedDelay = min(parsedDelay, Double(maximumBackoffNanoseconds) / 1_000_000_000)
        let retryAfterNanoseconds = UInt64((cappedDelay * 1_000_000_000).rounded())
        return min(maximumBackoffNanoseconds, max(exponentialDelay, retryAfterNanoseconds))
    }

    private static func retryAfterDelay(from headerValue: String?) -> TimeInterval? {
        guard let rawHeader = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHeader.isEmpty else {
            return nil
        }

        if let retryAfterSeconds = TimeInterval(rawHeader), retryAfterSeconds > 0 {
            return retryAfterSeconds
        }

        for format in [
            "EEE',' dd MMM yyyy HH':'mm':'ss zzz",
            "EEEE',' dd-MMM-yy HH':'mm':'ss zzz",
            "EEE MMM d HH':'mm':'ss yyyy",
        ] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format

            if let date = formatter.date(from: rawHeader) {
                let delay = date.timeIntervalSinceNow
                if delay > 0 {
                    return delay
                }
                return nil
            }
        }

        return nil
    }

    private func extractTMDBID(from id: String) -> String? {
        MetadataProviderIdentifierPolicy.tmdbID(from: id).map(String.init)
    }

    private func metadataSearchResult(from response: TMDBPagedResponse<TMDBSearchResult>) async -> MetadataSearchResult {
        let previews = response.results.compactMap { $0.toMediaPreview() }
        let items = await expandedImagePreviewsIfNeeded(previews)
        return MetadataSearchResult(
            items: items,
            page: response.page,
            totalPages: response.totalPages,
            totalResults: response.totalResults
        )
    }

    private func expandedImagePreviewsIfNeeded(_ previews: [MediaPreview]) async -> [MediaPreview] {
        guard plan.usesPaidResources, !previews.isEmpty else { return previews }

        let enrichmentLimit = min(previews.count, TMDBResponseLimits.expandedImagePreviewEnrichmentItems)
        let maxConcurrentEnrichments = 3
        var enriched = previews
        var startIndex = 0

        while startIndex < enrichmentLimit {
            let endIndex = min(startIndex + maxConcurrentEnrichments, enrichmentLimit)
            let batchResults = await withTaskGroup(of: (Int, MediaPreview).self) { group in
                for index in startIndex..<endIndex {
                    let preview = previews[index]
                    group.addTask { [self] in
                        let enrichedPreview = await expandedImagePreview(preview)
                        return (index, enrichedPreview)
                    }
                }

                var results: [(Int, MediaPreview)] = []
                results.reserveCapacity(endIndex - startIndex)
                for await item in group {
                    results.append(item)
                }
                return results
            }

            for (index, preview) in batchResults {
                enriched[index] = preview
            }
            startIndex = endIndex
        }

        return enriched
    }

    private func expandedImagePreview(_ preview: MediaPreview) async -> MediaPreview {
        guard let tmdbId = preview.tmdbId,
              let detail = try? await getDetail(id: "tmdb-\(tmdbId)", type: preview.type) else {
            return preview
        }

        var enriched = preview
        enriched.posterPath = detail.posterPath ?? preview.posterPath
        enriched.backdropPath = detail.backdropPath ?? preview.backdropPath
        return enriched
    }
}

// MARK: - TMDB Response Models

struct TMDBPagedResponse<T: Decodable & Sendable>: Sendable, Decodable {
    let page: Int; let results: [T]; let totalPages: Int; let totalResults: Int

    enum CodingKeys: String, CodingKey {
        case page
        case results
        case totalPages
        case totalResults
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        page = try container.decodeIfPresent(Int.self, forKey: .page) ?? 1
        results = Array((try container.decodeIfPresent([T].self, forKey: .results) ?? [])
            .prefix(TMDBResponseLimits.pageResults))
        totalPages = try container.decodeIfPresent(Int.self, forKey: .totalPages) ?? 1
        totalResults = try container.decodeIfPresent(Int.self, forKey: .totalResults) ?? results.count
    }
}

struct TMDBSearchResult: Sendable {
    let id: Int; let title: String?; let name: String?; let mediaType: String?
    let overview: String?; let posterPath: String?; let backdropPath: String?
    let releaseDate: String?; let firstAirDate: String?; let voteAverage: Double?
    var originalTitle: String? = nil
    var originalName: String? = nil

    nonisolated func toMediaPreview() -> MediaPreview? {
        let displayTitle = title ?? name ?? ""
        guard !displayTitle.isEmpty else { return nil }
        let type: MediaType
        if let mt = mediaType {
            switch mt { case "movie": type = .movie; case "tv": type = .series; default: return nil }
        } else { type = title != nil ? .movie : .series }
        let year = (releaseDate ?? firstAirDate).flatMap { $0.count >= 4 ? Int($0.prefix(4)) : nil }
        let original = id > 0
            ? MediaItem.normalizedCatalogOriginalTitle(type == .movie ? originalTitle : originalName) : nil
        return MediaPreview(
            id: "\(type.rawValue)-tmdb-\(id)",
            type: type,
            title: displayTitle,
            year: year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            // TMDb vote_average is not an IMDb rating. OMDb is the sole
            // authority for the app's `imdbRating` field.
            imdbRating: nil,
            tmdbId: id,
            catalogOriginalTitle: original == displayTitle ? nil : original,
            tmdbRating: MediaRatingPolicy.normalizedTMDBRating(voteAverage)
        )
    }
}
extension TMDBSearchResult: Decodable {}

struct TMDBDetailResponse: Sendable {
    let id: Int; let title: String?; let name: String?; let overview: String?
    let posterPath: String?; let backdropPath: String?; let releaseDate: String?
    let firstAirDate: String?; let voteAverage: Double?; let runtime: Int?
    let episodeRunTime: [Int]?; let status: String?; let genres: [TMDBGenre]?
    let externalIds: ExternalIds?; var images: TMDBImagesResponse? = nil
    var originalTitle: String? = nil
    var originalName: String? = nil

    nonisolated func toMediaItem(type: MediaType, prefersExpandedImages: Bool = false) -> MediaItem {
        let displayTitle = title ?? name ?? "Unknown"
        let year = (releaseDate ?? firstAirDate).flatMap { $0.count >= 4 ? Int($0.prefix(4)) : nil }
        let itemId = externalIds?.imdbId
            .flatMap { IMDbIdentifierPolicy.canonicalMediaID(imdbID: $0, type: type) }
            ?? "\(type.rawValue)-tmdb-\(id)"
        let rt = (runtime ?? 0) > 0 ? runtime : episodeRunTime?.first
        let expandedPosterPath = prefersExpandedImages ? (images?.preferredPosterPath ?? posterPath) : posterPath
        let expandedBackdropPath = prefersExpandedImages ? (images?.preferredBackdropPath ?? backdropPath) : backdropPath
        var item = MediaItem(id: itemId, type: type, title: displayTitle, year: year, posterPath: expandedPosterPath,
                             backdropPath: expandedBackdropPath, overview: overview, genres: genres?.map(\.name) ?? [],
                             imdbRating: nil, runtime: rt, status: status, tmdbId: id, lastFetched: Date())
        item.tmdbRating = MediaRatingPolicy.normalizedTMDBRating(voteAverage)
        return item
    }
}
extension TMDBDetailResponse: Decodable {}

struct TMDBImagesResponse: Sendable, Decodable {
    let backdrops: [TMDBImageAsset]?
    let posters: [TMDBImageAsset]?

    enum CodingKeys: String, CodingKey {
        case backdrops
        case posters
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backdrops = Array((try container.decodeIfPresent([TMDBImageAsset].self, forKey: .backdrops) ?? [])
            .prefix(TMDBResponseLimits.imageAssets))
        posters = Array((try container.decodeIfPresent([TMDBImageAsset].self, forKey: .posters) ?? [])
            .prefix(TMDBResponseLimits.imageAssets))
    }

    var preferredBackdropPath: String? {
        Self.preferredPath(from: backdrops)
    }

    var preferredPosterPath: String? {
        Self.preferredPath(from: posters)
    }

    private static func preferredPath(from assets: [TMDBImageAsset]?) -> String? {
        assets?
            .filter { $0.filePath?.isEmpty == false }
            .sorted {
                if $0.voteAverage != $1.voteAverage {
                    return ($0.voteAverage ?? 0) > ($1.voteAverage ?? 0)
                }
                return ($0.voteCount ?? 0) > ($1.voteCount ?? 0)
            }
            .first?
            .filePath
    }
}

struct TMDBImageAsset: Sendable, Decodable {
    let filePath: String?
    let voteAverage: Double?
    let voteCount: Int?
}

struct TMDBGenre: Sendable { let id: Int; let name: String }
extension TMDBGenre: Decodable {}

struct TMDBGenresResponse: Sendable { let genres: [TMDBGenre] }
extension TMDBGenresResponse: Decodable {}

struct TMDBTVDetailResponse: Sendable, Decodable {
    let id: Int
    let seasons: [TMDBSeason]?
    let externalIds: ExternalIds?

    var catalog: [Season] {
        seasons?.map { Season(
            id: $0.id, seasonNumber: $0.seasonNumber, name: $0.name, overview: $0.overview,
            posterPath: $0.posterPath, episodeCount: $0.episodeCount, airDate: $0.airDate
        ) } ?? []
    }
}

struct TMDBSeason: Sendable { let id: Int; let seasonNumber: Int; let name: String; let overview: String?; let posterPath: String?; let episodeCount: Int; let airDate: String? }
extension TMDBSeason: Decodable {}

struct TMDBSeasonResponse: Sendable, Decodable {
    let id: Int?
    let seasonNumber: Int?
    let episodes: [TMDBEpisode]
    let truncated: Bool

    enum CodingKeys: String, CodingKey {
        case id, seasonNumber, episodes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        seasonNumber = try container.decodeIfPresent(Int.self, forKey: .seasonNumber)
        let rows = try container.decodeIfPresent([TMDBEpisode].self, forKey: .episodes) ?? []
        truncated = rows.count > TMDBResponseLimits.seasonEpisodes
        episodes = Array(rows.prefix(TMDBResponseLimits.seasonEpisodes))
    }
}

struct TMDBEpisode: Sendable, Decodable {
    let id: Int
    let seasonNumber: Int?
    let showId: Int?
    let episodeNumber: Int
    let name: String?
    let overview: String?
    let airDate: String?
    let stillPath: String?
    let runtime: Int?
}

struct TMDBFindResponse: Sendable { let movieResults: [TMDBSearchResult]; let tvResults: [TMDBSearchResult] }
extension TMDBFindResponse: Decodable {}

struct TMDBPersonSearchResult: Sendable {
    let id: Int
    let name: String
    let knownFor: [TMDBPersonCredit]?
}
extension TMDBPersonSearchResult: Decodable {}

struct TMDBPersonCombinedCreditsResponse: Sendable, Decodable {
    let cast: [TMDBPersonCredit]
    let crew: [TMDBPersonCredit]

    enum CodingKeys: String, CodingKey {
        case cast
        case crew
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func credits(for key: CodingKeys) throws -> [TMDBPersonCredit] {
            guard container.contains(key), try !container.decodeNil(forKey: key) else { return [] }
            var rows = try container.nestedUnkeyedContainer(forKey: key)
            var result: [TMDBPersonCredit] = []
            while !rows.isAtEnd, rows.currentIndex < TMDBResponseLimits.personCredits {
                let row = try rows.superDecoder()
                if let credit = try? TMDBPersonCredit(from: row) { result.append(credit) }
            }
            return result
        }
        cast = try credits(for: .cast)
        crew = try credits(for: .crew)
    }

    var filmography: [MediaPreview] {
        var titles: [String: MediaPreview] = [:]
        for credit in cast + crew {
            guard credit.mediaType == "movie" || credit.mediaType == "tv",
                  let preview = credit.toMediaPreview() else { continue }
            guard var existing = titles[preview.id] else {
                titles[preview.id] = preview
                continue
            }
            // Cast and crew can describe the same title with different fields
            // populated. Fill gaps only within the exact typed title identity.
            if existing.catalogOriginalTitle == nil, let original = credit.typedOriginalTitle, original != existing.title {
                existing.catalogOriginalTitle = original
            }
            if existing.posterURL == nil, preview.posterURL != nil { existing.posterPath = preview.posterPath }
            if existing.backdropURL == nil, preview.backdropURL != nil { existing.backdropPath = preview.backdropPath }
            if existing.year == nil { existing.year = preview.year }
            titles[preview.id] = existing
        }
        return titles.values.sorted { lhs, rhs in
            let left = lhs.year ?? 0
            let right = rhs.year ?? 0
            return left == right ? lhs.id < rhs.id : left > right
        }
    }
}

struct TMDBPersonCredit: Sendable {
    let id: Int
    let title: String?
    let name: String?
    let mediaType: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let voteAverage: Double?
    let department: String?
    let job: String?
    let originalTitle: String?
    let originalName: String?

    var typedOriginalTitle: String? {
        switch mediaType {
        case "movie": MediaItem.normalizedCatalogOriginalTitle(originalTitle)
        case "tv": MediaItem.normalizedCatalogOriginalTitle(originalName)
        default: nil
        }
    }

    var isDirectorLikeCredit: Bool {
        let normalizedDepartment = department?.lowercased() ?? ""
        let normalizedJob = job?.lowercased() ?? ""
        return normalizedDepartment == "directing"
            || normalizedJob.contains("director")
            || normalizedJob.contains("creator")
            || normalizedJob.contains("showrunner")
    }

    func toMediaPreview() -> MediaPreview? {
        guard id > 0 else { return nil }
        let type: MediaType
        let localizedTitle: String?
        let date: String?
        let original = typedOriginalTitle
        switch mediaType {
        case "movie":
            type = .movie
            localizedTitle = title
            date = releaseDate
        case "tv":
            type = .series
            localizedTitle = name
            date = firstAirDate
        case nil:
            // Person search's legacy known_for rows may lack a media type.
            type = title != nil ? .movie : .series
            localizedTitle = title ?? name
            date = releaseDate ?? firstAirDate
        default:
            return nil
        }
        let localized = localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let displayTitle = localized.flatMap({ $0.isEmpty ? nil : String($0.prefix(250)) }) ?? original else { return nil }
        let year = date.flatMap { ReleaseCalendarDay(rawValue: $0)?.year }

        return MediaPreview(
            id: "\(type.rawValue)-tmdb-\(id)",
            type: type,
            title: displayTitle,
            year: year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            imdbRating: nil,
            tmdbId: id,
            catalogOriginalTitle: original == displayTitle ? nil : original,
            tmdbRating: MediaRatingPolicy.normalizedTMDBRating(voteAverage)
        )
    }
}
extension TMDBPersonCredit: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, title, name, mediaType, overview, posterPath, backdropPath
        case releaseDate, firstAirDate, voteAverage, department, job, originalTitle, originalName
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        name = try values.decodeIfPresent(String.self, forKey: .name)
        mediaType = try values.decodeIfPresent(String.self, forKey: .mediaType)
        overview = try values.decodeIfPresent(String.self, forKey: .overview)
        posterPath = try values.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try values.decodeIfPresent(String.self, forKey: .backdropPath)
        releaseDate = try values.decodeIfPresent(String.self, forKey: .releaseDate)
        firstAirDate = try values.decodeIfPresent(String.self, forKey: .firstAirDate)
        voteAverage = try values.decodeIfPresent(Double.self, forKey: .voteAverage)
        department = try values.decodeIfPresent(String.self, forKey: .department)
        job = try values.decodeIfPresent(String.self, forKey: .job)
        // Malformed optional aliases must not hide a valid localized credit.
        originalTitle = try? values.decodeIfPresent(String.self, forKey: .originalTitle)
        originalName = try? values.decodeIfPresent(String.self, forKey: .originalName)
    }
}

private enum TMDBErrorRedactionPolicy {
    private static let urlPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(https?):\/\/[^\s"']+"#,
        options: [.caseInsensitive]
    )

    private static let sensitiveAssignmentPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(?i)(?<![A-Za-z0-9_-])(?:"# + SensitiveURLQueryPolicy.assignmentNameAlternationPattern + #")=([^\s&]+)"#,
        options: []
    )

    static func sanitized(_ message: String) -> String {
        let urlRedacted = redactURLs(in: message)
        let assignmentRedacted = redactSensitiveAssignments(in: urlRedacted)
        return SensitiveURLQueryPolicy.redactedBearerTokens(in: assignmentRedacted)
    }

    private static func redactURLs(in message: String) -> String {
        guard let urlPattern else { return message }
        let nsRange = NSRange(message.startIndex..<message.endIndex, in: message)
        let matches = urlPattern.matches(in: message, options: [], range: nsRange)
        guard !matches.isEmpty else { return message }

        var redacted = message
        for match in matches.reversed() {
            guard let range = Range(match.range, in: redacted) else { continue }
            let candidate = String(redacted[range])
            redacted.replaceSubrange(range, with: redactedURLString(candidate))
        }
        return redacted
    }

    private static func redactedURLString(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return "<redacted-url>" }
        if components.user?.isEmpty == false {
            components.user = "REDACTED"
        }
        if components.password?.isEmpty == false {
            components.password = "REDACTED"
        }
        components.queryItems = components.queryItems?.map { item in
            URLQueryItem(
                name: item.name,
                value: SensitiveURLQueryPolicy.isSensitiveName(item.name) ? "REDACTED" : item.value
            )
        }
        components.fragment = nil
        return components.string ?? "<redacted-url>"
    }

    private static func redactSensitiveAssignments(in message: String) -> String {
        guard let sensitiveAssignmentPattern else { return message }
        let nsRange = NSRange(message.startIndex..<message.endIndex, in: message)
        let matches = sensitiveAssignmentPattern.matches(in: message, options: [], range: nsRange)
        guard !matches.isEmpty else { return message }

        var redacted = message
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let valueRange = Range(match.range(at: 1), in: redacted) else {
                continue
            }
            redacted.replaceSubrange(valueRange, with: "REDACTED")
        }
        return redacted
    }
}

enum TMDBError: LocalizedError, Equatable {
    case invalidURL(String), invalidResponse, unauthorized, notFound(String), rateLimited, httpError(Int, String)
    var errorDescription: String? {
        switch self {
        case .invalidURL(let p): return "Invalid TMDB URL: \(p)"
        case .invalidResponse: return "Invalid response"
        case .unauthorized: return "Invalid TMDb API key or read token"
        case .notFound(let id): return "Not found: \(id)"
        case .rateLimited: return "Rate limited"
        case .httpError(let c, let m): return "HTTP \(c): \(m)"
        }
    }
}

extension TMDBService {
    func streamingServices() async throws -> [StreamingService] {
        async let movies = watchProviders(.movie)
        async let series = watchProviders(.series)
        return try await StreamingService.directory(movies: movies, series: series)
    }

    private func watchProviders(_ type: MediaType) async throws -> [StreamingService.Provider] {
        struct List: Decodable { let results: [StreamingService.Provider] }
        let list: List = try await request(path: "/watch/providers/\(type.tmdbPath)",
            params: ["watch_region": locale.region.rawValue, "language": locale.language.rawValue])
        return list.results
    }

    func studios(matching text: String) async throws -> [CatalogStudio] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CatalogText.valid(query) else { return [] }
        let page: TMDBPagedResponse<CatalogStudio> = try await request(
            path: "/search/company", params: ["query": query, "page": "1"])
        var seen = Set<Int>()
        return page.results.filter { $0.id > 0 && CatalogText.valid($0.name) && seen.insert($0.id).inserted }
    }

    func serviceTitles(_ service: StreamingService, type: MediaType, page: Int,
                       sort: ServiceTitleSort, studio: CatalogStudio?,
                       universe: ServiceUniverse? = nil) async throws -> MetadataSearchResult {
        let ids = service.providers(for: type)
        guard (1...500).contains(page), (1...32).contains(ids.count), ids.allSatisfy({ $0 > 0 }) else {
            throw TMDBError.invalidResponse
        }
        var parameters = [
            "watch_region": locale.region.rawValue, "language": locale.language.rawValue,
            "with_watch_providers": ids.map(String.init).joined(separator: "|"),
            "with_watch_monetization_types": "flatrate|ads|free", "include_adult": "false",
            "sort_by": sort.parameter(type), "page": String(page)
        ]
        if let studio {
            guard studio.id > 0 else { throw TMDBError.invalidResponse }
            parameters["with_companies"] = String(studio.id)
        }
        if let universe {
            // A universe is a credit filter inside this service, never alongside a studio pick.
            guard studio == nil, universe.valid else { throw TMDBError.invalidResponse }
            if !universe.companies.isEmpty { parameters["with_companies"] = universe.companies.map(String.init).joined(separator: "|") }
            if !universe.keywords.isEmpty { parameters["with_keywords"] = universe.keywords.map(String.init).joined(separator: "|") }
        }
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(
            path: "/discover/\(type.tmdbPath)", params: parameters)
        guard response.page == page, response.totalPages >= 0 else { throw TMDBError.invalidResponse }
        let items = response.results.compactMap { $0.toMediaPreview() }.filter {
            $0.type == type && ($0.tmdbId ?? 0) > 0 && CatalogText.valid($0.title)
        }
        guard response.results.isEmpty || !items.isEmpty else { throw TMDBError.invalidResponse }
        return .init(items: items, page: page, totalPages: min(500, response.totalPages), totalResults: response.totalResults)
    }
    /// Card art only: the most popular title credited to a universe, wherever
    /// it streams. Its listing still comes from `serviceTitles`.
    func universeArtwork(_ universe: ServiceUniverse, type: MediaType) async throws -> MediaPreview? {
        guard universe.valid else { throw TMDBError.invalidResponse }
        var parameters = ["language": locale.language.rawValue, "include_adult": "false",
                          "sort_by": "popularity.desc", "page": "1"]
        if !universe.companies.isEmpty { parameters["with_companies"] = universe.companies.map(String.init).joined(separator: "|") }
        if !universe.keywords.isEmpty { parameters["with_keywords"] = universe.keywords.map(String.init).joined(separator: "|") }
        let response: TMDBPagedResponse<TMDBSearchResult> = try await request(path: "/discover/\(type.tmdbPath)", params: parameters)
        return response.results.compactMap { $0.toMediaPreview() }.first { $0.type == type && $0.backdropURL != nil }
    }

    /// How well `candidate` names the guide `query`, by whole words, ignoring
    /// case and accents: 0 exactly, 1 as "<query> Collection" (a leading
    /// "The" ignored for both), 2 when the name starts with the query ("Saw
    /// II", "Fate/Zero"), 3 as consecutive words inside a longer name when the
    /// query has two or more words. Nil when it only contains the letters:
    /// "The Fate of the Furious" for "Fate", "It's a Wonderful Life" for "It".
    nonisolated static func guideNameRank(_ candidate: String?, query: String) -> Int? {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        func core(_ words: [String]) -> [String] { words.first == "the" && words.count > 1 ? Array(words.dropFirst()) : words }
        guard let candidate else { return nil }
        let name = words(candidate), wanted = words(query)
        guard !wanted.isEmpty, name.count >= wanted.count else { return nil }
        if core(name) == core(wanted) { return 0 }
        if core(name) == core(wanted) + ["collection"] { return 1 }
        if Array(name.prefix(wanted.count)) == wanted { return 2 }
        guard core(wanted).count >= 2, name.count > wanted.count else { return nil }
        for start in 1...(name.count - wanted.count) where Array(name[start..<start + wanted.count]) == wanted {
            return 3
        }
        return nil
    }

    nonisolated static func bestGuideMatch<Item>(_ items: [Item], query: String,
                                                 name: (Item) -> String?) -> Item? {
        items.enumerated()
            .compactMap { offset, item in guideNameRank(name(item), query: query).map { ($0, offset, item) } }
            .min { ($0.0, $0.1) < ($1.0, $1.1) }?.2
    }

    /// A watch order's banner: its TMDB collection backdrop, else the best
    /// matching title's. Never a link to the guide publisher's own images.
    /// No banner beats a wrong one: a short guide name ("It", "Fate", "Saw")
    /// must name the collection or title, not merely appear inside it.
    func guideArtwork(named name: String) async throws -> URL? {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CatalogText.valid(query), query.count <= 120 else { return nil }
        struct Collection: Decodable, Sendable { let id: Int; let name: String?; let backdropPath: String?; let posterPath: String? }
        let collections: TMDBPagedResponse<Collection> = try await request(
            path: "/search/collection", params: ["query": query, "language": locale.language.rawValue, "page": "1"])
        let named = Self.bestGuideMatch(collections.results.filter { $0.id > 0 && $0.backdropPath != nil },
                                        query: query, name: \.name)
        if let url = MediaArtworkURLPolicy.url(for: named?.backdropPath, legacyTMDBSizePath: "w780") { return url }
        let titles: TMDBPagedResponse<TMDBSearchResult> = try await request(
            path: "/search/multi", params: ["query": query, "language": locale.language.rawValue, "include_adult": "false", "page": "1"])
        let preview = Self.bestGuideMatch(titles.results.compactMap { $0.toMediaPreview() }.filter { $0.backdropPath != nil },
                                          query: query, name: { Optional($0.title) })
        return MediaArtworkURLPolicy.url(for: preview?.backdropPath, legacyTMDBSizePath: "w780")
    }
}
