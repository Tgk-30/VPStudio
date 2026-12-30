import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Authenticated YAWF browser catalog")
struct YAWFCatalogProviderTests {
    @MainActor @Test func castSearchCanCloseWhileTheFieldIsStillMounted() {
        var query: String? = ""
        let browser = TitleCastBrowser(members: [], onSelect: nil,
            search: Binding(get: { query }, set: { query = $0 }))
        let field = browser.searchText
        field.wrappedValue = "Lane"
        #expect(query == "Lane")
        query = nil
        #expect(field.wrappedValue.isEmpty)
        field.wrappedValue = "Late edit"
        #expect(query == nil)
    }

    @MainActor @Test(arguments: [MediaType.movie, .series])
    func serverCreditsTravelWithTheExactTitleAndNoPersonLookup(_ type: MediaType) async throws {
        let detail = """
        {"item":{"id":"tt14986406","type":"\(type.rawValue)","title":"North","tmdbId":996542},
         "cast":[null,{"id":-2,"name":"Invalid"},{"id":8,"name":" "},
            {"id":32,"name":"  Renée Lane ","character":" The Captain ","profileURL":"https://image.tmdb.org/t/p/w185/Lk0.jpg"},
            {"id":32,"name":"Duplicate"},{"id":8,"name":"Renée Lane","character":"Helm","profileURL":"https://other.example.test/x.jpg"},
            {"id":7,"name":"柳","character":" ","profileURL":"https://image.tmdb.org/t/p/w185/face.jpg?extra=1"}],
         "related":[null,{"type":"\(type.rawValue)","id":"tmdb-43","tmdbId":44,"title":"Wrong"},
            {"type":"\(type.rawValue)","id":"tmdb-996542","tmdbId":996542,"title":"Self"},
            {"type":"\(type.rawValue)","id":"tmdb-43","tmdbId":43,"title":"South"},
            {"type":"\(type.rawValue)","id":"tmdb-43","tmdbId":43,"title":"Duplicate"}]}
        """
        let server = CatalogServer(guide: ["/server/api/media/detail": detail,
            "/server/api/auth/session": #"{"username":"viewer","userId":"viewer","profileId":"fixture-profile","role":"member"}"#])
        let (client, settings) = try await server.client()
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        #expect(!configuration.hasTMDb)
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        let model = DetailViewModel(appState: app, yawfStreamProvider: client)
        let target = MediaPreview(id: "\(type.rawValue)-tmdb-996542", type: type, title: "North", tmdbId: 996542,
            seasonNumber: type == .series ? 2 : nil)
        await model.loadDetail(preview: target, configuration: configuration)

        #expect(model.mediaItem?.title == "North")
        let cast = model.includedCast
        try #require(cast.map(\.id) == [32, 8, 7])
        #expect(cast.map(\.name) == ["Renée Lane", "Renée Lane", "柳"])
        #expect(cast.map(\.character) == ["The Captain", "Helm", nil])
        #expect(cast.compactMap(\.profileURL).map(\.absoluteString) == ["https://image.tmdb.org/t/p/w185/Lk0.jpg"])
        #expect(TitleCastBrowser.matches(in: cast, text: "  CAPTAIN renee ").map(\.id) == [32])
        #expect(TitleCastBrowser.matches(in: cast, text: "Lane").map(\.id) == [32, 8])
        #expect(TitleCastBrowser.matches(in: cast, text: "  ") == cast)
        #expect(TitleCastBrowser.matches(in: cast, text: "unlisted").isEmpty)
        #expect(model.relatedTitles.map(\.id) == ["\(type.rawValue)-tmdb-43"])
        #expect(server.catalogParameters("/media/detail").count == 1)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(app.activePlayerSession == nil && !model.torrentSearch.didSearch)
        await client.clearSession()
        await model.loadDetail(preview: target, configuration: configuration)
        #expect(model.includedCast.isEmpty && model.relatedTitles.isEmpty)
        #expect(server.catalogParameters("/media/detail").count == 1)
    }

    @Test func optionalRailsAreBoundedButNeverReplaceTheRequestedTitle() async throws {
        let rows = (1...30).map { #"{"id":\#($0),"name":"Actor \#($0)"}"# }.joined(separator: ",")
        let other = #"{"type":"movie","id":"tmdb-2","tmdbId":2,"title":"Two"}"#
        let tooMany = Array(repeating: other, count: 101).joined(separator: ",")
        for (extras, count) in [("", 0), (#","cast":null,"related":{}"#, 0),
                                (",\"cast\":[\(rows)],\"related\":[\(tooMany)]", 20)] {
            let response = """
            {"item":{"type":"movie","id":"tmdb-1","tmdbId":1,"title":"One"}\(extras)}
            """
            let server = CatalogServer(guide: ["/server/api/media/detail": response])
            let (client, _) = try await server.client()
            let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
            let page = try await provider.getDetailPage(id: "tmdb-1", type: .movie)
            #expect(page.item.title == "One" && page.related == [])
            #expect(page.cast.map(\.id) == Array((1...30).prefix(count)))
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await provider.getDetailPage(id: "tmdb-2", type: .movie)
            }
        }
    }

    @MainActor @Test func aTMDbSeasonLinkUsesTheSignedInCatalogAndStaysOnThatSeason() async throws {
        let server = CatalogServer()
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let model = SearchViewModel(metadataService: provider)
        model.sortOption = .titleAsc
        let query = "https://www.themoviedb.org/tv/996542-bleach/season/2?tracking=discard"
        model.search(queryText: query)
        try await waitForSearch(model)
        #expect(model.error == nil)
        let row = try #require(model.displayedTitleSpotlight)
        let destination = try #require(model.seasonGuideDestination(for: row, committedQuery: query,
            generation: model.searchGeneration))
        #expect(row.id == "series-omdb-tt14986406" && destination.id == row.id)
        #expect(destination.requestsExactGuideSeason && destination.seasonNumber == 2 && destination.episodeNumber == nil)
        #expect(server.requests.compactMap { $0.url?.path } == ["/server/api/bootstrap", "/server/api/media/detail"])
        #expect(server.catalogParameters("/media/detail") == [["id": "tmdb-996542", "type": "series"]])
    }

    @Test func realSearchPolicyFindsTheTypedSequelAndLoadsItsEpisodeGuide() async throws {
        let server = CatalogServer()
        let (client, settings) = try await server.client()
        var configuration = try await settings.getMetadataProviderConfiguration()
        #expect(!configuration.isConfigured)
        configuration.yawfCatalog = try await client.catalogAccess()
        #expect(configuration.isConfigured && !configuration.hasTMDb && !configuration.hasOMDb)
        let provider = MetadataProviderFactory.make(configuration: configuration)
        let lookup = try await TitleSearchQueryPolicy.search(service: provider,
            query: "Bleach Thousand Year Blood Wars", type: nil, page: 1, year: nil, language: nil)
        #expect(lookup.isExactIdentityMatch)
        let row = try #require(lookup.result.items.first)
        #expect(row.id == "series-omdb-tt14986406")
        #expect(row.imdbRating == nil)
        let tmdb = try #require(row.tmdbId)
        let seasons = try await provider.getSeasons(tmdbId: tmdb)
        #expect(seasons.map(\.seasonNumber) == [1, 2])
        #expect(seasons.map(\.episodeCount) == [2, 3])
        let episodes = try await provider.getEpisodes(tmdbId: tmdb, season: 2)
        #expect(episodes.first?.title == "The Next Chapter")
        #expect(episodes.first?.id == "996542-s2e3")
        let paths = server.requests.compactMap { $0.url?.path }
        #expect(paths == ["/server/api/bootstrap", "/server/api/search", "/server/api/media/detail", "/server/api/media/seasons", "/server/api/media/episodes"])
        #expect(server.requests.dropFirst().allSatisfy {
            $0.httpMethod == "GET" && $0.httpBody == nil && $0.url?.host == "catalog.example.test"
                && $0.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie"
                && $0.value(forHTTPHeaderField: "Authorization") == nil
        })
        #expect(server.requests.first(where: { $0.url?.path.hasSuffix("/detail") == true })?.url?.query?.contains("id=tt14986406") == true)
    }

    @Test func anExpiredConnectionMustBeReopenedBeforeAnotherQuery() async throws {
        let server = CatalogServer()
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        server.setStatus(401)
        await #expect(throws: (any Error).self) { try await provider.search(query: "Dune", type: nil, page: 1) }
        let count = server.requests.count
        await #expect(throws: YAWFCatalogError.connectionChanged) { try await provider.search(query: "Dune", type: nil, page: 1) }
        #expect(server.requests.count == count)
        server.setStatus(200)
        let updated = YAWFCatalogProvider(access: try await client.catalogAccess())
        _ = try await updated.search(query: "Dune", type: nil, page: 1)
        #expect(server.requests.filter { $0.url?.path.hasSuffix("/bootstrap") == true }.count == 2)
    }

    @MainActor @Test func duplicateSearchRowsFillTheBleachSequelBannerWithoutASecondCatalogRead() async throws {
        let server = CatalogServer(duplicatedArtwork: true)
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let model = SearchViewModel(metadataService: provider)
        let query = "bleach thousand year blood wars S02E04"
        model.search(queryText: query)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while model.isSearching, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isSearching)
        #expect(model.results.map(\.id) == ["series-tmdb-996542"])
        let result = try #require(model.displayedTitleSpotlight)
        #expect(result.title == "Bleach: Thousand-Year Blood War" && result.year == 2022)
        #expect(result.posterPath == "/verified-poster.jpg" && result.backdropPath == "/verified-banner.jpg")
        let episode = try #require(model.titleResultDestination(for: result, committedQuery: query))
        #expect(episode.id == result.id && episode.seasonNumber == 2 && episode.episodeNumber == 4)
        #expect(episode.posterPath == result.posterPath && episode.backdropPath == result.backdropPath)
        #expect(server.requests.compactMap { $0.url?.path } == ["/server/api/bootstrap", "/server/api/search"])
        #expect(server.catalogParameters("/search") == [
            ["q": "bleach thousand year blood wars", "type": "series", "page": "1"]
        ])
    }

    @Test func restrictedSearchUsesNoAliasOrLocalCatalogFallback() async throws {
        let server = CatalogServer()
        server.setStatus(403)
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        await #expect(throws: (any Error).self) {
            try await TitleSearchQueryPolicy.search(service: provider, query: "Bleach Thousand Year Blood Wars",
                type: nil, page: 1, year: nil, language: nil)
        }
        #expect(server.requests.compactMap { $0.url?.path } == ["/server/api/bootstrap", "/server/api/search"])
    }

    @Test func exactYearFiltersRawServerRowsWithoutRewritingItsCursor() async throws {
        let server = CatalogServer(releaseYears: true)
        let (client, _) = try await server.client()
        let provider: any MetadataProvider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let unfiltered = try await provider.search(query: "Night Flight", type: .movie, page: 1, year: nil, language: nil)
        let filtered = try await provider.search(query: "Night Flight", type: .movie, page: 1, year: 2022, language: nil)
        #expect(unfiltered.items.map(\.year) == [2004, nil])
        #expect(filtered.items.isEmpty)
        #expect(filtered.page == 1 && filtered.totalPages == 3 && filtered.totalResults == unfiltered.totalResults)
        let second = try await provider.search(query: "Night Flight", type: .movie, page: 2, year: 2022, language: nil)
        #expect(second.items.map(\.year) == [2022] && second.page == 2)
        #expect(server.catalogParameters("/search").map { $0["page"] } == ["1", "1", "2"])
        #expect(server.catalogParameters("/search").allSatisfy {
            Set($0.keys) == ["q", "type", "page"] && $0["type"] == "movie"
        })
    }

    @MainActor @Test(arguments: [false, true])
    func selectedYearAndDecadeReachTheRightReleaseAcrossServerPages(decade: Bool) async throws {
        let server = CatalogServer(releaseYears: true)
        let (client, _) = try await server.client()
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        let query = "Night Flight"
        let model = SearchViewModel(paginationCooldown: .zero)
        defer { model.cancelInFlightWork() }
        model.configure(configuration: configuration)
        #expect(model.metadataCapabilities.supportsYearFiltering)
        model.selectedType = .movie
        model.queryDraft = query
        model.applyFilterDraft(.init(selectedYear: decade ? nil : 2022,
            selectedYearRangePreset: decade ? .tens : nil))
        try await waitForSearch(model)
        #expect(model.isUsingYAWFCatalog && model.submittedQuery == query)
        #expect(model.yearFilter == (decade ? nil : 2022))
        #expect(model.yearRangePreset == (decade ? .tens : nil))
        #expect(model.results.map(\.year) == [decade ? 2011 : 2022])
        #expect(model.currentPage == (decade ? 3 : 2))
        let scrollRevision = model.scrollToTopTrigger
        if !decade {
            #expect(model.hasMore)
            model.loadMore()
            try await waitForSearch(model)
            #expect(model.results.map(\.year) == [2022, 2022])
            #expect(model.results.map(\.id) == ["movie-tmdb-2834", "movie-tmdb-2836"])
            #expect(model.scrollToTopTrigger == scrollRevision)
        }
        #expect(!model.hasMore && model.currentPage == 3)
        #expect(server.catalogParameters("/search").map { $0["page"] } == ["1", "2", "3"])
        #expect(server.requests.allSatisfy { $0.url?.host == "catalog.example.test" })
    }

    @MainActor @Test func releaseBrowseSendsExactYearAndDecadeDateBounds() async throws {
        let server = CatalogServer(releaseYears: true)
        let (client, _) = try await server.client()
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        let model = SearchViewModel()
        defer { model.cancelInFlightWork() }
        model.configure(configuration: configuration)
        let card = try #require(ExploreGenreCatalog.cards.first { $0.isNewReleases })
        model.selectMoodCard(card)
        try await waitForSearch(model)
        model.applyYearFilter(2026)
        try await waitForSearch(model)
        model.applyYearRangePreset(.twenties)
        try await waitForSearch(model)
        let queries = server.catalogParameters("/catalog/discover")
        try #require(queries.count == 3)
        #expect(model.metadataCapabilities.supportsReleaseDateRangeFiltering)
        #expect(model.activeMoodCard?.id == card.id && model.yearRangePreset == .twenties)
        let from = try #require(queries[0]["release_date.gte"])
        let through = try #require(queries[0]["release_date.lte"])
        #expect(queries[1]["primary_release_year"] == "2026")
        #expect(queries[2]["primary_release_year"] == nil)
        #expect(queries[2]["release_date.gte"] == max(from, "2020-01-01"))
        #expect(queries[2]["release_date.lte"] == min(through, "2029-12-31"))
        #expect(server.catalogParameters("/search").isEmpty)
    }

    @MainActor private func waitForSearch(_ model: SearchViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while (model.isSearching || model.isLoadingMore) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isSearching && !model.isLoadingMore)
    }

    @Test func mismatchedPageTitleAndEpisodeIdentitiesAreRejected() async throws {
        let server = CatalogServer()
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        await #expect(throws: YAWFStreamError.invalidResponse) { try await provider.search(query: "Dune", type: nil, page: 2) }
        await #expect(throws: YAWFStreamError.invalidResponse) { try await provider.getDetail(id: "tmdb-9", type: .series) }
        await #expect(throws: YAWFStreamError.invalidResponse) { try await provider.getEpisodes(tmdbId: 996542, season: 1) }
    }

    @MainActor @Test(arguments: [200, 403])
    func exactSearchEpisodeStaysWithTheSignedInCatalog(_ status: Int) async throws {
        let server = CatalogServer(episodeStatus: status)
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let item = MediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022, tmdbId: 996542)
        try await db.saveEpisodes([Episode(id: "local-s2e3", mediaId: item.id, seasonNumber: 2,
            episodeNumber: 3, title: "Local-only title", stillPath: "/local-only.jpg")])
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: "Bleach TYBW S02E03"))
        let model = SearchViewModel(metadataService: provider)
        let read = await model.loadExactEpisode(target, database: db, isCurrent: { true })
        #expect(read?.status == (status == 200 ? .found : .unavailable))
        let metadata = read?.metadata
        #expect(metadata?.title == (status == 200 ? "The Next Chapter" : nil))
        #expect(metadata?.still == nil)
        #expect(server.requests.compactMap { $0.url?.path } == ["/server/api/bootstrap", "/server/api/media/episodes"])
    }

    @Test func staleServerCapabilityCannotReadEvenIfOtherSettingsAreStillValid() async throws {
        let server = CatalogServer()
        let (client, settings) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://replacement.example.test")
        await #expect(throws: YAWFCatalogError.connectionChanged) { try await provider.search(query: "Dune", type: nil, page: 1) }
        #expect(server.requests.isEmpty)
    }

    @MainActor @Test func deniedRefreshClearsPreviouslyDeliveredRowsButKeepsTheQuery() async throws {
        let server = CatalogServer()
        let (client, _) = try await server.client()
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        let model = SearchViewModel()
        model.configure(configuration: configuration)
        let query = "Bleach Thousand Year Blood Wars"
        func finishSearch() async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while model.isSearching && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
            #expect(!model.isSearching)
        }
        model.search(queryText: query)
        try await finishSearch()
        #expect(model.results.map(\.id) == ["series-omdb-tt14986406"])
        server.setStatus(403)
        model.search(queryText: query)
        try await finishSearch()
        #expect(model.results.isEmpty)
        #expect(model.query == query)
        #expect(model.error?.errorDescription == YAWFCatalogError.accessDenied.errorDescription)
    }

    @MainActor @Test(arguments: [200, 403])
    func retryPageUsesTheCurrentFailureAndTheSameServerCursor(_ status: Int) async throws {
        let server = CatalogServer(paginatedSearch: true)
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        defer { model.cancelInFlightWork() }
        server.setStatus(503)
        model.search(queryText: "Night Flight")

        func whenIdle() async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while (model.isSearching || model.isLoadingMore) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!model.isSearching && !model.isLoadingMore)
        }
        func queries() -> [[String: String]] {
            server.requests.compactMap { request in
                guard let url = request.url, url.path == "/server/api/search" else { return nil }
                return Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                    .compactMap { item in item.value.map { (item.name, $0) } })
            }
        }
        try await whenIdle()
        let firstFailure = try #require(model.failedPage)
        #expect(model.results.isEmpty && model.currentPage == 2 && model.explorePhase == .error)
        #expect(model.isUsingYAWFCatalog && queries().compactMap { $0["page"] } == ["1", "2", "3"])
        let scrollTrigger = model.scrollToTopTrigger

        model.queryDraft = "Not submitted"
        let firstNotice = SearchPageFailureNotice(error: firstFailure.error, context: model.emptyStateQuery,
                                                   onRetry: { model.retryFailedPage(firstFailure) })
        firstNotice.onRetry()
        try await whenIdle()
        let secondFailure = try #require(model.failedPage)
        #expect(secondFailure.id != firstFailure.id && model.currentPage == 2)
        #expect(secondFailure.error == firstFailure.error)
        firstNotice.onRetry()
        #expect(!model.isLoadingMore && queries().compactMap { $0["page"] } == ["1", "2", "3", "3"])

        server.setStatus(status)
        model.retryFailedPage(secondFailure)
        try await whenIdle()
        #expect(model.failedPage == nil && model.queryDraft == "Not submitted" && model.submittedQuery == "Night Flight")
        if status == 200 {
            #expect(model.results.map(\.id) == ["movie-tmdb-2834"] && model.currentPage == 3)
            #expect(model.error == nil && model.scrollToTopTrigger == scrollTrigger && !model.hasMore)
        } else {
            #expect(model.results.isEmpty && !model.hasMore)
            #expect(model.error?.errorDescription == YAWFCatalogError.accessDenied.errorDescription)
        }
        model.retryFailedPage(secondFailure)
        let attempts = queries()
        #expect(!model.isLoadingMore && attempts.compactMap { $0["page"] } == ["1", "2", "3", "3", "3"])
        #expect(attempts.allSatisfy { $0["q"] == "Night Flight" })
        #expect(server.requests.filter { $0.url?.path.hasSuffix("/bootstrap") == true }.count == 1)
    }

    #if os(visionOS)
    @MainActor @Test(arguments: [false, true], [false, true])
    func pageFailureNoticeRendersWithoutDispatchingRetryOrDeviceSearch(empty: Bool, largest: Bool) throws {
        let width: CGFloat = largest ? 360 : 580
        var taps = 0
        let notice = SearchPageFailureNotice(error: .network(.transport("The catalog didn’t respond. Try the next page again.")),
            context: empty ? "Night Flight" : nil, onRetry: { taps += 1 },
            onSearchDevice: empty ? { taps += 1 } : nil)
            .padding(16).frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: notice)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 90 && taps == 0)
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_PAGE_RETRY_RENDER"] {
            let name = "search-page-\(empty ? "empty" : "inline")-\(largest ? "largest" : "standard").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
        }
    }
    #endif

    @MainActor @Test(arguments: [403, 503])
    func anOptionalSpellingProbeRespectsCatalogAuthority(_ probeStatus: Int) async throws {
        let server = CatalogServer(spellingProbeStatus: probeStatus)
        let (client, _) = try await server.client()
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        let model = SearchViewModel()
        model.configure(configuration: configuration)
        let query = "Bleach Thousand Year Blood Wra (2022) S02E04"
        model.search(queryText: query)
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let seenProbe = server.requests.count >= 3
            if probeStatus == 403 ? model.error != nil : seenProbe && !model.isSearching { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.submittedQuery == query && model.spellingSuggestion == nil)
        let searchTerms = server.requests.compactMap { request -> String? in
            guard let url = request.url, url.path.hasSuffix("/search") else { return nil }
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        }
        #expect(searchTerms == ["Bleach Thousand Year Blood Wra", "thousa"])
        if probeStatus == 403 {
            #expect(model.results.isEmpty)
            #expect(model.error?.errorDescription == YAWFCatalogError.accessDenied.errorDescription)
        } else {
            #expect(model.results.map(\.id) == ["series-tmdb-4567"] && model.error == nil)
        }
    }
}

final class CatalogServer: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var searchStatus = 200
    private let spellingProbeStatus: Int?
    private let episodeStatus: Int
    private let paginatedSearch: Bool
    private let duplicatedArtwork: Bool
    private let releaseYears: Bool
    private let guide: [String: String]
    var requests: [URLRequest] { lock.withLock { recorded } }
    func setStatus(_ code: Int) { lock.withLock { searchStatus = code } }

    init(spellingProbeStatus: Int? = nil, episodeStatus: Int = 200, paginatedSearch: Bool = false,
         duplicatedArtwork: Bool = false, releaseYears: Bool = false, guide: [String: String] = [:]) {
        self.guide = guide
        self.spellingProbeStatus = spellingProbeStatus
        self.episodeStatus = episodeStatus
        self.paginatedSearch = paginatedSearch
        self.duplicatedArtwork = duplicatedArtwork
        self.releaseYears = releaseYears
    }

    func catalogParameters(_ endpoint: String) -> [[String: String]] {
        requests.compactMap { request in
            guard let url = request.url, url.path == "/server/api\(endpoint)" else { return nil }
            return Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item in item.value.map { (item.name, $0) } })
        }
    }

    func client() async throws -> (YAWFStreamClient, SettingsManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://catalog.example.test/server")
        return (YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond)), settings)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        try lock.withLock {
            recorded.append(request)
            let url = try #require(request.url)
            var headers = ["Content-Type": "application/json"]
            var status = 200
            let body: String
            let season = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "season" }?.value
            let fixture = season.flatMap { guide[url.path + "?season=" + $0] } ?? guide[url.path]
            switch url.path {
            case _ where fixture != nil:
                body = try #require(fixture)
            case let path where !guide.isEmpty && path.hasSuffix("/conditional-progress"):
                status = 404
                body = #"{"error":"Unsupported history route"}"#
            case "/server/api/bootstrap":
                headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/server; Secure; HttpOnly"
                body = #"{"setupRequired":false,"session":{"username":"viewer","displayName":"Fixture","profileId":"fixture-profile","role":"member"},"csrfToken":"fixture-csrf"}"#
            case "/server/api/search":
                if releaseYears {
                    let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first { $0.name == "page" }?.value
                    switch page {
                    case "1":
                        body = #"{"items":[{"id":"tmdb-2832","tmdbId":2832,"type":"movie","title":"Night Flight","year":2004},{"id":"tmdb-2833","tmdbId":2833,"type":"movie","title":"Night Flight"}],"page":1,"totalPages":3,"totalResults":5}"#
                    case "2":
                        body = #"{"items":[{"id":"tmdb-2834","tmdbId":2834,"type":"movie","title":"Night Flight","year":2022}],"page":2,"totalPages":3,"totalResults":5}"#
                    case "3":
                        body = #"{"items":[{"id":"tmdb-2835","tmdbId":2835,"type":"movie","title":"Night Flight","year":2011},{"id":"tmdb-2836","tmdbId":2836,"type":"movie","title":"Night Flight Returns","year":2022}],"page":3,"totalPages":3,"totalResults":5}"#
                    default:
                        Issue.record("Unexpected release fixture page")
                        status = 400
                        body = "{}"
                    }
                } else if duplicatedArtwork {
                    body = #"""
                    {"items":[
                      {"id":"tmdb-996542","tmdbId":996542,"type":"series","title":"Bleach: Thousand-Year Blood War","year":2022},
                      {"id":"tmdb-45","tmdbId":45,"type":"series","title":"Bleach","year":2004,"posterPath":"/original.jpg"},
                      {"id":"tmdb-996542","tmdbId":996542,"type":"series","title":"Wrong release","year":2004,"posterPath":"/wrong.jpg","backdropPath":"/wrong-banner.jpg"},
                      {"id":"tmdb-996542","tmdbId":996542,"type":"series","title":"Bleach: Thousand-Year Blood War","year":2022,"posterPath":"/verified-poster.jpg","backdropPath":"/verified-banner.jpg"}
                    ],"page":1,"totalPages":1,"totalResults":2}
                    """#
                } else if paginatedSearch {
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let page = try #require(Int(query.first { $0.name == "page" }?.value ?? ""))
                    if page == 3 {
                        status = searchStatus
                        body = status == 200
                            ? #"{"items":[{"id":"tmdb-2834","tmdbId":2834,"type":"movie","title":"Night Flight","year":2024}],"page":3,"totalPages":3,"totalResults":1}"#
                            : #"{"error":"Page unavailable"}"#
                    } else {
                        body = #"{"items":[],"page":\#(page),"totalPages":3,"totalResults":1}"#
                    }
                } else if let spellingProbeStatus {
                    let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
                    if term == "thousa" {
                        status = spellingProbeStatus
                        body = #"{"error":"Search unavailable"}"#
                    } else {
                        body = #"{"items":[{"id":"tmdb-4567","tmdbId":4567,"type":"series","title":"Behind the Scenes of Bleach","year":2022}],"page":1,"totalPages":1,"totalResults":1}"#
                    }
                } else {
                    status = searchStatus
                    body = status == 200 ? #"{"items":[],"page":1,"totalPages":0,"totalResults":0}"# : #"{"error":"Search unavailable"}"#
                }
            case "/server/api/catalog/discover" where releaseYears:
                body = #"{"items":[],"page":1,"totalPages":1,"totalResults":0}"#
            case "/server/api/media/detail":
                body = #"{"item":{"id":"tt14986406","type":"series","title":"Bleach: Thousand-Year Blood War","year":2022,"tmdbId":996542,"imdbRating":8.9},"cast":[],"related":[]}"#
            case "/server/api/media/seasons":
                body = #"{"seasons":[{"id":4521,"seasonNumber":1,"name":"Season One","episodeCount":2},{"id":4522,"seasonNumber":2,"name":"Season Two","episodeCount":3}]}"#
            case "/server/api/media/episodes":
                status = episodeStatus
                body = status == 200
                    ? #"{"episodes":[{"id":"996542-s2e3","mediaId":"tmdb-996542","seasonNumber":2,"episodeNumber":3,"title":"The Next Chapter"}]}"#
                    : #"{"error":"Episode catalog unavailable"}"#
            default:
                Issue.record("Unexpected catalog route")
                status = 404
                body = "{}"
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                headerFields: headers)), Data(body.utf8))
        }
    }
}
