import Foundation
import Testing
@testable import VPStudio

@Suite("YAWF Discover Home and collections")
@MainActor
struct YAWFDiscoverCatalogTests {
    @Test func homeUsesOneServerHomeWithOrderedTypedRailsAndValidatedHero() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        #expect(model.isUsingYAWFCatalog)
        #expect(model.discoverySemantics == .live)
        #expect(model.yawfDiscoveryAudience == .full)
        #expect(model.trendingMovies.map(\.id) == ["movie-tmdb-94", "movie-tmdb-82"])
        #expect(model.trendingShows.map(\.id) == ["series-tmdb-32"])
        #expect(model.featuredBackdrops.first?.id == "movie-tmdb-82")
        #expect(model.featuredBackdrops.first?.title == "Second Horizon")
        #expect(model.upcomingMovies.map(\.title) == ["Next Horizon"])
        #expect(model.error == nil)
        #expect(backend.routes.sorted() == ["bootstrap", "home", "session"])
    }

    @Test func serverHeroWithOnlyAPortraitKeepsTheFirstSpotAheadOfWideArtwork() async throws {
        let backend = DiscoverWireFixture(mode: .posterHero)
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        #expect(model.featuredBackdrops.map(\.id) == ["movie-tmdb-82", "movie-tmdb-94", "series-tmdb-82"])
        #expect(model.featuredBackdrops.first?.title == "Second Horizon")
        #expect(model.featuredBackdrops.first?.posterURL?.lastPathComponent == "fixture-horizon-poster.jpg")
        #expect(model.featuredBackdrops.first?.backdropURL == nil)
        let lineup = model.visibleFeaturedTitles
        #expect(lineup == model.featuredBackdrops)
        #expect(DiscoverFeaturedStageLayout.stageHeight(preferred: 366, lineup: lineup) == 366)
        #expect(backend.routes.sorted() == ["bootstrap", "home", "session"])
        // Relay only the synthetic catalog rows to the separate visual runner.
        let visualRows = lineup.map { title in
            ["id": title.id, "type": title.type.rawValue, "title": title.title,
             "poster": title.posterPath ?? "", "backdrop": title.backdropPath ?? ""]
        }
        let snapshot = try JSONSerialization.data(withJSONObject: visualRows, options: [.sortedKeys])
        print("YAWF_FEATURED_FIXTURE " + String(decoding: snapshot, as: UTF8.self))
    }

    @Test func serverHeroWithRejectedArtStaysAValidTitleAndDoesNotPublishTheRawHeroCopy() async throws {
        let backend = DiscoverWireFixture(mode: .rejectedArtHero)
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        let leader = try #require(model.visibleFeaturedTitles.first)
        #expect(leader.id == "movie-tmdb-82" && leader.title == "Second Horizon")
        #expect(leader.posterURL == nil && leader.backdropURL == nil)
        #expect(leader == model.trendingMovies.last)
    }

    @Test func absentHeroUsesAuthorizedTrendingArtAndNeverPromotesAnUnrelatedRail() async throws {
        let backend = DiscoverWireFixture(mode: .noHero)
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        #expect(model.visibleFeaturedTitles.map(\.id) == ["movie-tmdb-82", "movie-tmdb-94", "series-tmdb-32"])
        #expect(model.visibleFeaturedTitles.first?.posterURL != nil && model.visibleFeaturedTitles.first?.backdropURL == nil)
        backend.setMode(.emptyTrending)
        await model.refresh()
        #expect(model.visibleFeaturedTitles.isEmpty && model.featuredBackdrops.isEmpty)
        #expect(model.popularMovies.map(\.id) == ["movie-tmdb-15"])
        #expect(model.error == nil)
    }

    @Test func featuredLimitIsAppliedAfterDeduplicationAndKeepsTheServerPick() throws {
        let titles = (1...7).map { MediaPreview(id: "movie-tmdb-\($0)", type: .movie, title: "Film \($0)") }
        let lead = try #require(titles.last)
        let home = YAWFDiscoveryHome(audience: .full, rails: [.trendingMovies: [titles[0]] + titles], hero: lead)
        #expect(home.featuredTitles.map(\.id) == [lead.id] + titles.prefix(4).map(\.id))
    }

    @Test func featuredChoiceSurvivesHealthyRefreshButNotANewCatalogAuthority() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        let lineup = model.visibleFeaturedTitles.map(\.id)
        let old = model.featuredWorkspace.attach(lineup: lineup)
        #expect(model.featuredWorkspace.select("movie-tmdb-94", in: lineup, owner: old))
        #expect(model.featuredWorkspace.setLineupPresented(true, owner: old))
        await model.refresh()
        #expect(model.featuredWorkspace.isLineupPresented(owner: old))
        #expect(model.featuredWorkspace.selectedTitle(in: lineup) == "movie-tmdb-94")

        let restrictedBackend = DiscoverWireFixture(mode: .capped)
        let next = try await restrictedBackend.configuration()
        await model.load(configuration: next)
        let restricted = model.visibleFeaturedTitles.map(\.id)
        #expect(model.yawfDiscoveryAudience == .moviesOnly)
        // The old title exists under both authorities but the old session
        // must not place it ahead of the new server's selected hero.
        #expect(restricted == ["movie-tmdb-82", "movie-tmdb-94"])
        #expect(model.featuredWorkspace.selectedTitle(in: restricted) == "movie-tmdb-82")
        #expect(!model.featuredWorkspace.isLineupPresented(owner: old))
        #expect(!model.featuredWorkspace.select("movie-tmdb-94", in: restricted, owner: old))
    }

    @Test func aChangedAudienceAndDeniedRefreshRetireTheOpenLineup() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        let full = model.visibleFeaturedTitles.map(\.id)
        let preceding = model.featuredWorkspace.attach(lineup: full)
        #expect(model.featuredWorkspace.select("movie-tmdb-94", in: full, owner: preceding))
        #expect(model.featuredWorkspace.setLineupPresented(true, owner: preceding))
        backend.setMode(.capped)
        await model.refresh()
        let capped = model.visibleFeaturedTitles.map(\.id)
        #expect(!model.featuredWorkspace.isLineupPresented(owner: preceding))
        #expect(capped == ["movie-tmdb-82", "movie-tmdb-94"])
        #expect(model.featuredWorkspace.selectedTitle(in: capped) == "movie-tmdb-82")
        let active = model.featuredWorkspace.attach(lineup: capped)
        #expect(model.featuredWorkspace.setLineupPresented(true, owner: active))
        backend.setMode(.denied)
        await model.refresh()
        #expect(model.visibleFeaturedTitles.isEmpty && model.discoverySemantics == .unavailable)
        #expect(!model.featuredWorkspace.isLineupPresented(owner: active))
    }

    @Test func removingTheConnectionWithoutANotificationAlsoClearsFeaturedSelection() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        await model.load(configuration: configuration)
        let lineup = model.visibleFeaturedTitles.map(\.id)
        let owner = model.featuredWorkspace.attach(lineup: lineup)
        #expect(model.featuredWorkspace.setLineupPresented(true, owner: owner))
        #expect(model.featuredWorkspace.select("movie-tmdb-94", in: lineup, owner: owner))
        await model.load(configuration: MetadataProviderConfiguration())
        #expect(model.error?.requiresMetadataSetupAction == true)
        #expect(model.visibleFeaturedTitles.isEmpty && model.yawfDiscoveryAudience == nil)
        #expect(model.featuredWorkspace.preferredTitleID == nil)
        #expect(!model.featuredWorkspace.isLineupPresented(owner: owner))
        #expect(backend.routes.sorted() == ["bootstrap", "home", "session"])
    }

    @Test func failedAuthorityClearsHomeAndKeepsLocalViewingHistory() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        let history = WatchHistory(id: UUID().uuidString, mediaId: "local", title: "Local", progress: 25,
            duration: 180, watchedAt: Date(), isCompleted: false)
        let preview = MediaPreview(id: "local", type: .movie, title: "Local")
        model.continueWatching = [(history, preview)]
        await model.load(configuration: configuration)
        backend.setMode(.denied)
        await model.refresh()
        #expect(model.continueWatching.map(\.preview.id) == ["local"])
        #expect(model.trendingMovies.isEmpty && model.trendingShows.isEmpty && model.featuredBackdrops.isEmpty)
        #expect(model.discoverySemantics == .unavailable)
        #expect(model.error?.errorDescription == YAWFCatalogError.accessDenied.errorDescription)
        #expect(backend.routes.filter { $0 == "bootstrap" }.count == 1)
    }

    @Test func cappedProfileUsesCuratedMoviesAndCorrectFamilyCollection() async throws {
        let backend = DiscoverWireFixture(mode: .capped)
        let configuration = try await backend.configuration()
        let home = DiscoverViewModel()
        await home.load(configuration: configuration)
        #expect(home.yawfDiscoveryAudience == .moviesOnly)
        #expect(home.trendingShows.isEmpty && home.upcomingMovies.isEmpty)
        #expect(!home.showsPersonalizedRecommendations)
        let collection = DiscoverCollectionViewModel()
        await collection.load(kind: .popularMovies, configuration: configuration)
        #expect(collection.title == "Family Movies")
        #expect(collection.filterGenres.isEmpty)
        #expect(collection.supportsFilters && !collection.allowsSeries)
        #expect(collection.items.map(\.id) == ["movie-tmdb-15"])
        #expect(backend.query(for: "discover").first?["with_genres"] == "10751")
        await #expect(throws: YAWFCatalogError.accessDenied) {
            try await collection.applyFilters(.init(type: .series))
        }
        await collection.load(kind: .trendingShows, configuration: configuration)
        #expect(collection.items.isEmpty && !collection.supportsFilters)
        #expect(collection.unavailableMessage?.contains("curated movies only") == true)
        #expect(backend.query(for: "category").isEmpty)
        #expect(backend.query(for: "discover").count == 1)
    }

    @Test func contradictoryCappedHomeAndOrphanHeroAreNotPublished() async throws {
        for mode in [DiscoverWireFixture.Mode.contradictory, .orphanHero] {
            let backend = DiscoverWireFixture(mode: mode)
            let configuration = try await backend.configuration()
            let model = DiscoverViewModel()
            await model.load(configuration: configuration)
            #expect(model.trendingMovies.isEmpty && model.featuredBackdrops.isEmpty)
            #expect(model.error != nil)
            #expect(model.discoverySemantics == .unavailable)
        }
    }

    @Test func realCollectionTransmitsAllFiltersAndRetainsExactPagesOnReturn() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverCollectionViewModel()
        await model.load(kind: .trendingMovies, configuration: configuration)
        let draft = DiscoverCollectionFilterDraft(type: .series, genreIDs: [16, 10765], yearFrom: 2020,
            yearTo: 2024, minimumRating: 7, minimumVotes: 500, originalLanguage: "ja", sort: .releaseDateDesc)
        try await model.applyFilters(draft)
        await model.loadNextPage()
        #expect(backend.query(for: "discover").map { $0["page"] } == ["1", "2"])
        #expect(backend.query(for: "discover").first == [
            "type": "series", "page": "1", "with_genres": "16,10765", "first_air_date.gte": "2020-01-01",
            "first_air_date.lte": "2024-12-31", "vote_average.gte": "7.0", "vote_count.gte": "500",
            "with_original_language": "ja", "sort_by": "first_air_date.desc",
        ])
        #expect(model.items.map(\.id) == ["series-tmdb-41", "series-tmdb-42"])
        model.visibleItemID = "series-tmdb-42"
        let count = backend.routes.count
        await model.load(kind: .trendingMovies, configuration: configuration)
        #expect(model.currentPage == 2 && model.visibleItemID == "series-tmdb-42")
        #expect(backend.routes.count == count)
        backend.setMode(.denied)
        await model.loadNextPage()
        #expect(model.items.isEmpty && model.visibleItemID == nil && !model.hasMore)
        #expect(model.errorMessage?.contains("does not have access") == true)
    }

    @Test func movieRuntimeAndReleaseDateFiltersAreNotSilentlyDropped() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let provider = MetadataProviderFactory.make(configuration: configuration)
        let draft = DiscoverCollectionFilterDraft(type: .movie, genreIDs: [18], yearFrom: 2018, yearTo: 2021,
            minimumRating: 6, maximumRuntime: 90, sort: .titleAsc)
        _ = try await provider.discover(type: .movie, filters: draft.request(page: 1))
        let query = try #require(backend.query(for: "discover").first)
        #expect(query["primary_release_date.gte"] == "2018-01-01")
        #expect(query["primary_release_date.lte"] == "2021-12-31")
        #expect(query["with_runtime.lte"] == "90")
        #expect(query["vote_count.gte"] == "50")
        #expect(query["sort_by"] == "title.asc")
    }

    @Test func disablingServerWhileAwayClearsItsRowsAndShowsSetupOnReturn() async throws {
        let backend = DiscoverWireFixture()
        let configuration = try await backend.configuration()
        let model = DiscoverViewModel()
        let attempt = try #require(model.beginInitialLoadAttempt())
        await model.load(configuration: configuration)
        model.finishInitialLoadAttempt(attempt, completed: true)
        model.invalidateYAWFCatalog()
        #expect(model.trendingMovies.isEmpty)
        #expect(!model.showsPersonalizedRecommendations)
        let count = backend.routes.count
        await model.refreshAfterBrowserReturn(configuration: MetadataProviderConfiguration())
        #expect(model.error?.requiresMetadataSetupAction == true)
        #expect(!model.isUsingYAWFCatalog && !model.isLoading)
        #expect(backend.routes.count == count)
    }
}

private final class DiscoverWireFixture: @unchecked Sendable {
    enum Mode { case full, posterHero, rejectedArtHero, noHero, emptyTrending, capped, denied, contradictory, orphanHero }
    private let lock = NSLock()
    private var requests: [(String, [String: String])] = []
    private var mode: Mode
    init(mode: Mode = .full) { self.mode = mode }
    func setMode(_ mode: Mode) { lock.withLock { self.mode = mode } }
    var routes: [String] { lock.withLock { requests.map(\.0) } }
    func query(for route: String) -> [[String: String]] {
        lock.withLock { requests.filter { $0.0 == route }.map(\.1) }
    }

    func configuration() async throws -> MetadataProviderConfiguration {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://discover.example.test/server")
        let client = YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond))
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        return configuration
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        try lock.withLock {
            let url = try #require(request.url)
            let route = url.lastPathComponent
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") })
            requests.append((route, query))
            #expect(url.host == "discover.example.test" && url.path.hasPrefix("/server/api/"))
            #expect(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == nil)
            if route != "bootstrap" { #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie") }
            var headers = ["Content-Type": "application/json"]
            let body: [String: Any]
            var status = 200
            switch route {
            case "bootstrap":
                headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/server; Secure; HttpOnly"
                body = ["setupRequired": false, "session": ["profileId": "fixture"], "csrfToken": "fixture-csrf"]
            case "session":
                // Exercise capped non-kid profiles as well as kid movies-only.
                let maturity: Any = mode == .capped ? "PG" : NSNull()
                body = ["session": ["isKid": mode == .contradictory, "maturityMax": maturity]]
            case "home":
                if mode == .denied { status = 403; body = ["error": "Profile restricted"]; break }
                var second = title(82, "Second Horizon", art: ![.posterHero, .noHero, .rejectedArtHero].contains(mode))
                if mode == .posterHero || mode == .noHero { second["posterPath"] = "/fixture-horizon-poster.jpg" }
                if mode == .rejectedArtHero {
                    second["posterPath"] = "https://unapproved.example/portrait.jpg"
                    second["backdropPath"] = "https://unapproved.example/wide.jpg"
                }
                let movies = [title(94, "First Horizon", art: mode != .noHero), second, title(94, "Duplicate")]
                let shows = [title(mode == .posterHero ? 82 : 32, "Far Shores", type: "series")]
                let hero: Any = [.noHero, .emptyTrending].contains(mode)
                    ? NSNull() : title(mode == .orphanHero ? 99 : 82, "Hero wire copy", art: true)
                body = [
                    "hero": hero,
                    "trendingMovies": mode == .emptyTrending ? [] : movies,
                    "trendingTV": mode == .capped || mode == .emptyTrending ? [] : shows,
                    "popularMovies": [title(15, "Family Flight")],
                    "topRatedMovies": [title(23, "Chasing Dawn")],
                    "nowPlayingMovies": [title(25, "Ink Skies")],
                    "upcomingMovies": mode == .capped ? [] : [title(50, "Next Horizon")],
                ]
            case "category", "discover":
                if mode == .denied { status = 403; body = ["error": "Profile restricted"]; break }
                let page = Int(query["page"] ?? "") ?? 1
                let series = query["type"] == "series"
                let row = series ? title(40 + page, "Northern Story \(page)", type: "series") : title(15, "Family Flight")
                body = ["items": [row], "page": page, "totalPages": 3, "totalResults": 3]
            default:
                Issue.record("Unexpected Discover route")
                status = 404
                body = [:]
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                    try JSONSerialization.data(withJSONObject: body))
        }
    }

    private func title(_ id: Int, _ name: String, type: String = "movie", art: Bool = false) -> [String: Any] {
        var result: [String: Any] = ["id": "tmdb-\(id)", "type": type, "tmdbId": id, "title": name]
        if art { result["backdropPath"] = "/fixture-\(id).jpg" }
        return result
    }
}
