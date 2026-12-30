#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// The owner's rule: a TMDB key alone gives the whole catalog, with OMDb as
/// optional enrichment, and an OMDb key alone keeps everything it has today.
/// Written from that requirement only. Fixtures shaped like TMDB's and OMDb's
/// public replies; nothing contacts a provider.
@MainActor
@Suite("TMDB key alone", .serialized)
struct TMDBCatalogTests {
    private static let tmdbOnly = MetadataProviderConfiguration(tmdbApiKey: "fixture-tmdb")
    private static let omdbOnly = MetadataProviderConfiguration(omdbApiKey: "fixture-omdb")

    // MARK: Fixture

    /// One harness session for both hosts. TMDB lists answer every list
    /// endpoint; unknown TMDB paths get TMDB's own 404 body.
    private final class Catalog: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        let movieVote: Double?
        var reads: [String] { lock.withLock { paths } }

        init(movieVote: Double? = 8.2) { self.movieVote = movieVote }

        func session() -> URLSession { URLProtocolHarness.makeSession(handler: respond) }
        func tmdb() -> TMDBService { TMDBService(apiKey: "fixture-tmdb", session: session()) }
        func omdb() -> OMDbService { OMDbService(apiKey: "fixture-omdb", session: session()) }

        static let movieRow: [String: Any] = [
            "id": 693134, "media_type": "movie", "title": "Dune: Part Two", "original_title": "Dune: Part Two",
            "release_date": "2024-02-27", "poster_path": "/dune-poster.jpg", "backdrop_path": "/dune-backdrop.jpg",
            "vote_average": 8.2, "vote_count": 6200, "genre_ids": [878, 12]
        ]
        static let seriesRow: [String: Any] = [
            "id": 1399, "media_type": "tv", "name": "Game of Thrones", "original_name": "Game of Thrones",
            "first_air_date": "2011-04-17", "poster_path": "/got-poster.jpg", "backdrop_path": "/got-backdrop.jpg",
            "vote_average": 8.5, "vote_count": 25000, "genre_ids": [18]
        ]

        private func page(_ rows: [[String: Any]]) -> [String: Any] {
            ["page": 1, "total_pages": 1, "total_results": rows.count, "results": rows]
        }

        private func tmdbBody(path: String, query: [String: String]) -> Any? {
            let movieLists = ["popular", "top_rated", "now_playing", "upcoming"]
            let tvLists = ["popular", "top_rated", "on_the_air", "airing_today"]
            switch path {
            case "/3/trending/movie/week", "/3/trending/movie/day": return page([Self.movieRow])
            case "/3/trending/tv/week", "/3/trending/tv/day": return page([Self.seriesRow])
            case "/3/trending/all/week", "/3/trending/all/day": return page([Self.movieRow, Self.seriesRow])
            case _ where movieLists.contains { path == "/3/movie/\($0)" }: return page([Self.movieRow])
            case _ where tvLists.contains { path == "/3/tv/\($0)" }: return page([Self.seriesRow])
            case "/3/discover/movie": return page([Self.movieRow])
            case "/3/discover/tv": return page([Self.seriesRow])
            case "/3/search/movie", "/3/search/multi", "/3/search/tv":
                let title = query["query"] ?? ""
                return page([["id": 329865, "media_type": "movie", "title": title, "original_title": title,
                              "release_date": "2016-11-11", "poster_path": "/arrival.jpg", "vote_average": 7.6]])
            case "/3/genre/movie/list", "/3/genre/tv/list": return ["genres": [["id": 878, "name": "Science Fiction"]]]
            case "/3/find/tt15239678": return ["movie_results": [Self.movieRow], "tv_results": []]
            case "/3/find/tt0944947": return ["movie_results": [], "tv_results": [Self.seriesRow]]
            case "/3/movie/693134":
                var movie: [String: Any] = [
                    "id": 693134, "title": "Dune: Part Two", "original_title": "Dune: Part Two",
                    "release_date": "2024-02-27", "runtime": 166, "status": "Released",
                    "overview": "Paul Atreides unites with Chani and the Fremen.",
                    "genres": [["id": 878, "name": "Science Fiction"]],
                    "poster_path": "/dune-poster.jpg", "backdrop_path": "/dune-backdrop.jpg",
                    "external_ids": ["imdb_id": "tt15239678"], "credits": ["cast": []],
                    "images": ["logos": [], "backdrops": [], "posters": []], "release_dates": ["results": []]
                ]
                if let movieVote { movie["vote_average"] = movieVote; movie["vote_count"] = 6200 }
                else { movie["vote_average"] = 0; movie["vote_count"] = 0 }
                return movie
            case "/3/tv/1399":
                return [
                    "id": 1399, "name": "Game of Thrones", "original_name": "Game of Thrones",
                    "first_air_date": "2011-04-17", "status": "Ended", "episode_run_time": [60],
                    "overview": "Nine noble families fight for control of Westeros.",
                    "genres": [["id": 18, "name": "Drama"]], "number_of_seasons": 2,
                    "poster_path": "/got-poster.jpg", "backdrop_path": "/got-backdrop.jpg",
                    "vote_average": 8.5, "vote_count": 25000,
                    "external_ids": ["imdb_id": "tt0944947"], "credits": ["cast": []],
                    "images": ["logos": [], "backdrops": [], "posters": []], "content_ratings": ["results": []],
                    "seasons": [
                        ["id": 3624, "season_number": 1, "name": "Season 1", "episode_count": 2, "air_date": "2011-04-17"],
                        ["id": 3625, "season_number": 2, "name": "Season 2", "episode_count": 1, "air_date": "2012-04-01"]
                    ]
                ]
            case "/3/tv/1399/external_ids": return ["id": 1399, "imdb_id": "tt0944947"]
            case "/3/movie/693134/external_ids": return ["id": 693134, "imdb_id": "tt15239678"]
            case "/3/tv/1399/season/1":
                return ["id": 3624, "season_number": 1, "episodes": [
                    ["id": 63056, "season_number": 1, "show_id": 1399, "episode_number": 1, "name": "Winter Is Coming",
                     "air_date": "2011-04-17", "still_path": "/still-s1e1.jpg", "runtime": 62],
                    ["id": 63057, "season_number": 1, "show_id": 1399, "episode_number": 2, "name": "The Kingsroad",
                     "air_date": "2011-04-24", "still_path": "/still-s1e2.jpg", "runtime": 56]
                ]]
            case "/3/tv/1399/season/2":
                return ["id": 3625, "season_number": 2, "episodes": [
                    ["id": 63066, "season_number": 2, "show_id": 1399, "episode_number": 1, "name": "The North Remembers",
                     "air_date": "2012-04-01", "still_path": "/still-s2e1.jpg", "runtime": 53]
                ]]
            default:
                if path.hasSuffix("/recommendations") || path.hasSuffix("/similar") { return page([]) }
                if path.hasSuffix("/credits") { return ["cast": []] }
                if path.hasSuffix("/videos") { return ["results": []] }
                return nil
            }
        }

        private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            let url = try #require(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            var status = 200
            let payload: Any
            if url.host == "api.themoviedb.org" {
                lock.withLock { paths.append(url.path) }
                if let body = tmdbBody(path: url.path, query: query) { payload = body } else {
                    status = 404
                    payload = ["success": false, "status_code": 34,
                               "status_message": "The resource you requested could not be found."]
                }
            } else {
                lock.withLock { paths.append("omdb:" + (query["i"] ?? query["s"] ?? query["t"] ?? "")) }
                if query["i"] == "tt0133093" {
                    payload = ["Title": "The Matrix", "Year": "1999", "Rated": "R", "Runtime": "136 min",
                               "Genre": "Action, Sci-Fi", "Plot": "A hacker learns what reality is.", "Poster": "N/A",
                               "imdbRating": "8.7", "Metascore": "73", "imdbID": "tt0133093", "Type": "movie",
                               "Ratings": [["Source": "Internet Movie Database", "Value": "8.7/10"],
                                           ["Source": "Rotten Tomatoes", "Value": "83%"],
                                           ["Source": "Metacritic", "Value": "73/100"]],
                               "Response": "True"]
                } else {
                    payload = ["Response": "False", "Error": "Incorrect IMDb ID."]
                }
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)),
                    try JSONSerialization.data(withJSONObject: payload))
        }
    }

    private func detailModel(_ provider: any DetailMetadataProviding) async throws -> DetailViewModel {
        let database = try DatabaseManager(inMemoryNamed: "tmdb-alone-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
                           settingsManager: SettingsManager(database: database, secretStore: secrets))
        return DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in provider },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
    }

    // MARK: Configuration and status

    @Test func aTMDBKeyAloneConfiguresTheCatalogAndAnOMDbKeyAloneStillDoes() async throws {
        #expect(Self.tmdbOnly.isConfigured, "a TMDB key alone must configure the catalog")
        #expect(Self.omdbOnly.isConfigured)
        #expect(MetadataProviderConfiguration(omdbApiKey: "omdb", tmdbApiKey: "tmdb").isConfigured)
        #expect(!MetadataProviderConfiguration().isConfigured)

        let database = try DatabaseManager(inMemoryNamed: "tmdb-alone-status-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-tmdb")
        #expect(try await state.settingsManager.hasMetadataProviderConfiguration())
        let snapshot = try await SettingsStatusReader.read(in: state, experience: .advanced, includingDetails: false)
        let status = SettingsStatusFormatter.status(for: .metadata, snapshot: snapshot)
        #expect(status.kind == .positive, "\(status.message)")
        #expect(!status.message.localizedCaseInsensitiveContains("required"), "\(status.message)")
    }

    @Test func noSetupCopyAsksForOMDbWhenOnlyTMDBIsSaved() {
        let notice = MetadataSettingsPolicy.saveNotice(for: Self.tmdbOnly)
        #expect(notice.tone == .success, "\(notice.message)")
        #expect(!notice.message.contains("OMDb"), "\(notice.message)")
        #expect(SetupWizardValidationPolicy.canContinueFromMetadataStep(omdbApiKey: "", tmdbApiKey: "fixture-tmdb"))
        let plan = SetupWizardPersistencePolicy.metadataSavePlan(omdbApiKey: " ", tmdbApiKey: "fixture-tmdb",
                                                                 selectedAIProvider: .none, aiApiKey: "")
        if case .invalid(let message) = plan { Issue.record("the wizard refuses a TMDB key alone: \(message)") }
    }

    // MARK: Home and Search

    @Test func homeLoadsFeaturedAndRowsFromTMDBAlone() async {
        let catalog = Catalog()
        let service = catalog.tmdb()
        let model = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in service })
        await model.load(configuration: Self.tmdbOnly)
        #expect(model.error == nil, "\(String(describing: model.error))")
        #expect(model.trendingMovies.contains { $0.title == "Dune: Part Two" }, "reads: \(catalog.reads)")
        #expect(!model.featuredBackdrops.isEmpty)
        #expect(!model.trendingShows.isEmpty || !model.popularMovies.isEmpty)
        #expect(!catalog.reads.contains { $0.hasPrefix("omdb:") })
    }

    @Test func searchReturnsTMDBResultsWithTheTMDBKeyAlone() async throws {
        let catalog = Catalog()
        let session = catalog.session()
        let model = SearchViewModel(metadataConfigurationServiceFactory: { configuration in
            TMDBService(apiKey: "fixture-tmdb", locale: configuration.catalogLocale, session: session)
        })
        defer { model.cancelInFlightWork() }
        model.configure(configuration: Self.tmdbOnly)
        #expect(model.catalogAccess == .ready)
        model.search(queryText: "Arrival")
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (model.isSearching || model.results.isEmpty) && model.error == nil && .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.error == nil, "\(String(describing: model.error))")
        #expect(model.results.first?.title == "Arrival", "reads: \(catalog.reads)")
    }

    // MARK: Title pages

    @Test func aMoviePageLoadsFromTMDBAloneWithTheIMDbIdentityFromExternalIDs() async throws {
        let catalog = Catalog()
        let provider = try #require(catalog.tmdb() as Any as? any DetailMetadataProviding)
        let model = try await detailModel(provider)
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "movie-tmdb-693134", type: .movie, title: "Dune: Part Two",
                                              year: 2024, tmdbId: 693134), configuration: Self.tmdbOnly)
        #expect(model.error == nil, "\(String(describing: model.error))")
        let item = try #require(model.mediaItem, "reads: \(catalog.reads)")
        #expect(item.title == "Dune: Part Two" && item.runtime == 166)
        #expect(item.overview == "Paul Atreides unites with Chani and the Fremen.")
        // Source search, sync and ratings key off this identity.
        #expect(TitleExternalRatingsLookup.imdbID(for: item) == "tt15239678")
        #expect(!catalog.reads.contains { $0.hasPrefix("omdb:") })
    }

    @Test func aSeriesPageLoadsSeasonsAndEpisodesFromTMDBAlone() async throws {
        let catalog = Catalog()
        let provider = try #require(catalog.tmdb() as Any as? any DetailMetadataProviding)
        let model = try await detailModel(provider)
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "series-tmdb-1399", type: .series, title: "Game of Thrones",
                                              year: 2011, tmdbId: 1399), configuration: Self.tmdbOnly)
        #expect(model.error == nil, "\(String(describing: model.error))")
        let item = try #require(model.mediaItem, "reads: \(catalog.reads)")
        #expect(TitleExternalRatingsLookup.imdbID(for: item) == "tt0944947")
        #expect(model.seasons.map(\.seasonNumber) == [1, 2])
        await model.loadSeason(1, configuration: Self.tmdbOnly)
        #expect(model.episodes.map(\.episodeNumber) == [1, 2], "reads: \(catalog.reads)")
        #expect(model.episodes.map(\.stillPath) == ["/still-s1e1.jpg", "/still-s1e2.jpg"])
        #expect(model.episodes.map(\.airDate) == ["2011-04-17", "2011-04-24"])
        #expect(model.episodes.map(\.runtime) == [62, 56])
    }

    // MARK: Ratings

    /// Without OMDb the title page never presents a score as IMDb's and has
    /// no empty rating chip, whether or not TMDB has a score. (Showing TMDB's
    /// score, named as TMDB's, is TMDBRatingLabelTests.)
    @Test(arguments: [8.2, nil] as [Double?])
    func withoutOMDbTheTitlePageNeverShowsAnIMDbOrEmptyRating(vote: Double?) async throws {
        let catalog = Catalog(movieVote: vote)
        let provider = try #require(catalog.tmdb() as Any as? any DetailMetadataProviding)
        let model = try await detailModel(provider)
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "movie-tmdb-693134", type: .movie, title: "Dune: Part Two",
                                              year: 2024, tmdbId: 693134), configuration: Self.tmdbOnly)
        try #require(model.mediaItem != nil, "the page did not load: \(String(describing: model.error))")
        // The title page's facts row, with the arguments it passes.
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: model.mediaItem, seasons: model.seasons, contentRating: nil,
                           ratingsSource: TitleExternalRatingsLookup.source(for: Self.tmdbOnly)) { EmptyView() },
            width: 900, height: 200)
        #expect(!text.contains { $0.contains("IMDb") }, "\(text)")
        #expect(!text.contains { ["TMDB", "TMDb", "IMDb", "N/A", "—", "-"].contains($0.trimmingCharacters(in: .whitespaces)) },
                "an empty rating chip: \(text)")
        if vote == nil {
            #expect(!text.contains { $0.localizedCaseInsensitiveContains("tmdb") }, "\(text)")
        }
    }

    /// With OMDb the title page has IMDb, Rotten Tomatoes and Metacritic.
    @Test func withOMDbTheTitlePageShowsIMDbRottenTomatoesAndMetacritic() async throws {
        let catalog = Catalog()
        let service = catalog.omdb()
        let item = try await service.getDetail(id: "movie-omdb-tt0133093", type: .movie)
        let ratings = try await service.getExternalRatings(imdbID: "tt0133093")
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: item, seasons: [], contentRating: nil,
                           externalRatings: ratings) { EmptyView() },
            width: 900, height: 200)
        #expect(text.contains { $0.contains("IMDb") && $0.contains("8.7") }, "\(text)")
        #expect(text.contains { $0.contains("Rotten Tomatoes") && $0.contains("83%") }, "\(text)")
        #expect(text.contains { $0.contains("Metacritic") && $0.contains("73") }, "\(text)")
    }
}
#endif
