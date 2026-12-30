import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Exact episode query from Search")
struct SearchEpisodeQueryTests {
    #if os(visionOS)
    /// On the real page, the banner for a requested episode opens that
    /// title's episode guide at the episode, and starts no playback.
    @Test func theRequestedEpisodeBannerOpensTheGuideNotPlayback() async throws {
        let query = "Bleach Thousand Year Blood Wars 2022 Season 2, Episode 4"
        let search = SearchViewModel(metadataService: EpisodesProvider(acceptsAlias: true), paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        let database = try DatabaseManager(inMemoryNamed: "search-episode-banner-\(UUID().uuidString)")
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        app.isBootstrapping = false
        app.selectedTab = .search
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: search, initialSearchDraft: query, disablesAutomaticTasks: true)
        }.environment(app).environment(\.scenePhase, .active), width: 1_100, height: 1_200)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(800))
        let banner = SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            ($0.accessibilityLabel ?? "").hasPrefix("Browse \(Self.series.title)")
        }
        #expect(banner?.accessibilityHint == "Opens the episode guide without starting playback.", "\(host.accessibleText())")
        #expect(banner?.accessibilityActivate() == true)
        var opened = app.searchDetailSelection
        for _ in 0..<20 where opened == nil {
            try await Task.sleep(for: .milliseconds(100))
            opened = app.searchDetailSelection
        }
        let action = app.searchDetailInitialAction, session = app.activePlayerSession?.mediaId
        #expect(opened?.id == Self.series.id)
        #expect(opened?.seasonNumber == 2 && opened?.episodeNumber == 4)
        #expect(action == .browseEpisodes)
        #expect(session == nil)
    }

    /// Hosts the real page for `query` with the given provider and text size.
    /// `automaticTasks` lets the page run its own reads (the episode check is one); with no
    /// keys saved, the view model keeps the injected catalog, so nothing reaches the network.
    private func hostedSearch(_ search: SearchViewModel, query: String, typeSize: DynamicTypeSize = .large,
                              height: CGFloat = 1_200, automaticTasks: Bool = false) async throws -> SwiftUIViewDiagnosticHost.LiveHost {
        let database = try DatabaseManager(inMemoryNamed: "search-episode-hosted-\(UUID().uuidString)")
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        app.isBootstrapping = false
        app.selectedTab = .search
        return SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: search, initialSearchDraft: query, disablesAutomaticTasks: !automaticTasks)
        }.environment(app).environment(\.scenePhase, .active).environment(\.dynamicTypeSize, typeSize),
            width: 1_100, height: height)
    }

    private func banner(in host: SwiftUIViewDiagnosticHost.LiveHost) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            ($0.accessibilityLabel ?? "").hasPrefix("Browse \(Self.series.title)")
        }
    }

    private func poll(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while await !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// The banner loads the requested episode from the catalog on its own
    /// (it is not saved progress): once the read lands, it names the episode
    /// and says it was found. Replaces the source check on
    /// `.task(id: episodeMetadataRequest)` → `loadExactEpisode` → banner fields.
    @Test func theBannerLoadsTheRequestedEpisodesNameFromTheCatalog() async throws {
        let query = "Bleach Thousand Year Blood Wars 2022 Season 2, Episode 4"
        let named = Episode(id: "catalog-s02e04", mediaId: Self.series.id, seasonNumber: 2, episodeNumber: 4,
                            title: "The Blood Warfare")
        let provider = EpisodesProvider(acceptsAlias: true, artworkRows: [named])
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        let host = try await hostedSearch(search, query: query, automaticTasks: true)
        defer { host.close() }
        let loaded = try await poll { (self.banner(in: host)?.accessibilityValue ?? "").contains(named.title ?? "-") }
        let value = banner(in: host)?.accessibilityValue ?? ""
        #expect(loaded, "the banner never named the episode: \(host.accessibleText())")
        #expect(value.hasPrefix(SearchExactEpisodeStatus.found.label), "\(value)")
        #expect(value.contains("The Blood Warfare"), "\(value)")
        // The catalog read for the requested season was made by the page itself.
        let reads = await provider.episodeReads()
        #expect(!reads.isEmpty && reads.allSatisfy { $0 == "\(Self.series.id)|series|2" }, "\(reads)")
    }

    /// The exact-episode action comes before the other matches at every text
    /// size. At standard sizes it stays pinned above the results while they
    /// scroll; at accessibility sizes it becomes the first row of the scrolling
    /// results, so a tall banner can't use up the browse viewport.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theExactEpisodeActionComesBeforeOtherMatches(typeSize: DynamicTypeSize) async throws {
        let query = "Bleach Thousand Year Blood Wars 2022 Season 2, Episode 4"
        let others = (1...8).map {
            MediaPreview(id: "series-other-\($0)", type: .series, title: "Bleach Other \($0)", year: 2022)
        }
        let provider = EpisodesProvider(acceptsAlias: true, knownTitlePages: [[Self.series] + others])
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        try #require(search.displayedTitleSpotlight == Self.series)
        try #require(search.results.count == 1 + others.count, "fixture: \(search.results.map(\.title))")
        let host = try await hostedSearch(search, query: query, typeSize: typeSize, height: 800)
        defer { host.close() }
        let labels = { SwiftUIViewDiagnosticHost.elements(host.rootView).map { $0.accessibilityLabel ?? "" } }
        #expect(try await poll { labels().contains("Other matches") && labels().contains { $0.contains("Bleach Other") } },
                "\(labels())")
        let order = labels()
        let action = order.firstIndex { $0.hasPrefix("Browse \(Self.series.title)") }
        let heading = order.firstIndex(of: "Other matches")
        let firstOther = order.firstIndex { $0.contains("Bleach Other") }
        #expect(action != nil && heading != nil && firstOther != nil, "\(order)")
        if let action, let heading, let firstOther {
            #expect(action < heading && action < firstOther, "the exact action is not first: \(order)")
        }

        // Scroll the results and see whether the action moves with them.
        func scrollViews(_ view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        let results = try #require(scrollViews(host.rootView)
            .filter { $0.contentSize.height > $0.bounds.height + 40 }
            .max { $0.contentSize.height < $1.contentSize.height }, "the results don't scroll")
        let before = try #require(banner(in: host)).accessibilityFrame
        let distance = min(150, results.contentSize.height - results.bounds.height)
        results.setContentOffset(CGPoint(x: 0, y: results.contentOffset.y + distance), animated: false)
        host.rootView.layoutIfNeeded()
        let pinned = !typeSize.isAccessibilitySize
        let settled = try await poll(timeout: .seconds(2)) {
            guard let after = self.banner(in: host)?.accessibilityFrame else { return !pinned }
            return pinned ? false : after.minY < before.minY - distance / 2
        }
        let after = banner(in: host)?.accessibilityFrame
        if pinned {
            #expect(after.map { abs($0.minY - before.minY) < 2 } == true,
                    "the action scrolled away at standard size: \(before) → \(String(describing: after))")
        } else {
            #expect(settled, "the action stayed pinned at \(typeSize): \(before) → \(String(describing: after))")
        }
    }
    #endif

    @Test func reportedBleachQueryOpensAnExactGuideAndLeavesThePagedSearchIntact() async throws {
        let query = "Bleach Thousand Year Blood Wars 2022 Season 2, Episode 4"
        let provider = EpisodesProvider(acceptsAlias: true)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        let item = try #require(search.displayedTitleSpotlight)
        let generation = search.searchGeneration
        #expect(item == Self.series)
        #expect(search.hasMore && search.currentPage == 1)
        #expect(search.episodeGuideDestination(for: item, committedQuery: query, generation: generation)?.episodeNumber == 4)
        search.loadMore()
        try await finish { search.isLoadingMore }
        let visible = search.results
        let calls = await provider.recorded()
        try #require(visible == [Self.series, Self.other])
        let destination = try #require(search.episodeGuideDestination(for: item, committedQuery: query,
                                                                      generation: generation))
        #expect(destination.id == Self.series.id && destination.year == 2022)
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(destination.episodeId == nil, "The Guide must verify the requested coordinate against its catalog.")

        let app = AppState(testHooks: .init())
        app.selectedTab = .search
        app.openSearchDetail(item, initialAction: .playBestCached)
        #expect(app.searchDetailPlaybackRequest != nil)
        app.openSearchDetail(destination, initialAction: .browseEpisodes)
        #expect(app.searchDetailSelection == destination && app.searchDetailInitialAction == .browseEpisodes)
        #expect(app.searchDetailPlaybackRequest == nil && app.activePlayerSession == nil)
        let selection = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        selection.wrappedValue = nil
        search.restoreAfterNavigation(configuration: .init())
        #expect(app.searchDetailInitialAction == .none)
        #expect(search.submittedQuery == query && search.queryDraft == query)
        #expect(search.results == visible && search.searchGeneration == generation)
        #expect(await provider.recorded() == calls)
    }

    @Test func verifiedSequelSearchKeepsItsInferredReleaseOnEveryPage() async throws {
        let original = MediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
        for (query, catalogQuery) in [
            ("bleach thousand year blood wars", "bleach thousand year blood wars"),
            ("Bleach TYBW S02E04", "Bleach TYBW")
        ] {
            let provider = EpisodesProvider(acceptsReportedSpelling: true,
                knownTitlePages: [[original, Self.wrongType, Self.series], [original, Self.other]])
            let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
            #expect(TitleSearchQueryPolicy.intent(for: query).year == nil)
            search.search(queryText: query)
            try await finish { search.isSearching }
            let sequel = try #require(search.displayedTitleSpotlight)
            #expect(sequel == Self.series && search.results == [Self.series] && search.hasMore)
            search.loadMore()
            try await finish { search.isLoadingMore }
            #expect(search.results == [Self.series, Self.other] && search.currentPage == 2)
            #expect(search.submittedQuery == query && search.queryDraft == query)
            #expect(await provider.recorded() == [
                .init(title: catalogQuery, type: .series, year: 2022, page: 1),
                .init(title: catalogQuery, type: .series, year: 2022, page: 2)
            ])
            let guide = search.episodeGuideDestination(for: sequel, committedQuery: query,
                generation: search.searchGeneration)
            if catalogQuery == "Bleach TYBW" {
                #expect(guide?.seasonNumber == 2 && guide?.episodeNumber == 4 && guide?.episodeId == nil)
            } else {
                #expect(guide == nil)
            }
        }
    }

    #if !VPSTUDIO_INFERRED_RELEASE_BASELINE
    @Test func inferredReleaseDoesNotRewriteLiteralQueriesOrOverrideExplicitFilters() {
        for query in ["Bleach", "Open Season 2", "1917"] {
            let parsed = TitleSearchQueryPolicy.intent(for: query)
            let filters = TitleSearchQueryPolicy.catalogFilters(for: parsed, type: nil, year: nil)
            #expect(parsed.title == query && filters.type == nil && filters.year == nil)
        }
        let explicit = TitleSearchQueryPolicy.intent(for: "Bleach TYBW [2004]")
        #expect(TitleSearchQueryPolicy.catalogFilters(for: explicit, type: nil, year: nil).year == 2004)
        let implied = TitleSearchQueryPolicy.intent(for: "Bleach TYBW")
        let overriddenType = TitleSearchQueryPolicy.catalogFilters(for: implied, type: .movie, year: nil)
        #expect(overriddenType.type == .movie && overriddenType.year == nil)
        #expect(TitleSearchQueryPolicy.catalogFilters(for: implied, type: .series, year: 2004).year == 2004)
        #expect(SearchTitleFilterConflict(intent: implied, selectedType: .movie,
            selectedYear: 2004, selectedRange: nil)?.requestedYear == 2022)
    }

    @Test func verifiedSequelRejectsContradictoryYearEvenWhenTheIdentifierMatches() {
        var contradictory = Self.series
        contradictory.year = 2004
        var undated = Self.series
        undated.year = nil
        let exact = TitleSearchQueryPolicy.exactPresentationMatcher(for: "bleach thousand year blood wars")
        #expect(!exact(contradictory))
        #expect(exact(undated) && exact(Self.series))
    }
    #endif

    @Test func bleachSeasonSearchFindsTheSequelWithoutInventingAnEpisode() async throws {
        let provider = EpisodesProvider(acceptsAlias: true)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        let query = "Bleach TYBW Season 2"
        search.search(queryText: query)
        try await finish { search.isSearching }
        let result = try #require(search.displayedTitleSpotlight)
        #expect(result == Self.series && search.hasMore)
        #expect(await provider.recorded().first?.type == .series)
        #expect(await provider.recorded().first?.year == 2022)
        #if !VPSTUDIO_SEASON_SEARCH_BASELINE
        let generation = search.searchGeneration
        let destination = try #require(search.seasonGuideDestination(for: result, committedQuery: query, generation: generation))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == nil && destination.episodeId == nil)
        #expect(destination.requestsExactGuideSeason)
        #expect(search.seasonGuideDestination(for: Self.wrongType, committedQuery: query, generation: generation) == nil)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.queryDraft == query && search.currentPage == 2 && search.results.contains(Self.other))
        #expect(search.seasonGuideDestination(for: result, committedQuery: query, generation: generation) == destination)
        search.queryDraft = "Bleach TYBW Season 3"
        #expect(search.seasonGuideDestination(for: result, committedQuery: query, generation: generation) == nil)
        #endif
    }

    #if !VPSTUDIO_SEASON_SEARCH_BASELINE
    @Test func seasonQualifierPreservesLiteralFilmTitlesAndExplicitEpisodeQueries() {
        let literal = TitleSearchQueryPolicy.intent(for: "Open Season 2")
        #expect(literal.title == "Open Season 2" && !literal.requestsSeriesGuide)
        #expect(literal.searchType(respecting: nil) == nil)
        let season = TitleSearchQueryPolicy.intent(for: "North Pier · Season ２ (2022)")
        #expect(season.title == "North Pier" && season.requestedSeason == 2 && season.year == 2022 && season.episode == nil)
        #expect(SearchTitleFilterConflict(intent: season, selectedType: .movie, selectedYear: nil, selectedRange: nil)?.requestedType == .series)
        let exact = TitleSearchQueryPolicy.intent(for: "Bleach TYBW Season 2 Episode 4")
        #expect(exact.requestedSeason == nil && exact.episodeLabel == "S02E04")
        for text in ["Bleach TYBW Season 2 Season 3", "North Pier · Season 0", "North Pier · Season 2-3"] {
            #expect(!TitleSearchQueryPolicy.intent(for: text).requestsSeriesGuide)
        }
    }

    @Test(arguments: [false, true])
    func seasonSearchSpotlightHasAnAccessibleBrowseActionWithoutPlaying(largest: Bool) throws {
        let stage = SearchResultStage(spotlight: Self.series, hasOtherResults: false,
            onSpotlightSelect: { _ in Issue.record("Rendering cannot open the guide") }, requestedSeason: 2) { EmptyView() }
            .frame(width: 460)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        #if canImport(UIKit)
        let image = try #require(ImageRenderer(content: stage.background(Color(white: 0.06))).uiImage)
        #expect(image.size.width == 460 && (100...380).contains(image.size.height))
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_SEASON_SEARCH_RENDER"] {
            let url = URL(fileURLWithPath: directory).appending(path: largest ? "largest.png" : "standard.png")
            try #require(image.pngData()).write(to: url)
        }
        #endif
    }
    #endif

    @Test func episodeGuideAcceptsLateArtworkButRejectsADifferentDeliveredScopeOrGeneration() async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        let query = Self.query
        search.search(queryText: query)
        try await finish { search.isSearching }
        let item = try #require(search.displayedTitleSpotlight)
        let originalGeneration = search.searchGeneration
        search.results[0].backdropPath = "/late-art.jpg"
        let enriched = search.episodeGuideDestination(for: item, committedQuery: query, generation: originalGeneration)
        #expect(enriched?.backdropPath == "/late-art.jpg" && enriched?.episodeNumber == 4)
        #expect(search.episodeGuideDestination(for: Self.other, committedQuery: query, generation: originalGeneration) == nil)

        search.yearFilter = 2022
        #expect(search.episodeGuideDestination(for: item, committedQuery: query, generation: originalGeneration) == nil)
        search.yearFilter = nil
        search.search(queryText: query)
        try await finish { search.isSearching }
        let refreshed = try #require(search.displayedTitleSpotlight)
        #expect(search.searchGeneration != originalGeneration)
        #expect(search.episodeGuideDestination(for: refreshed, committedQuery: query, generation: originalGeneration) == nil)
        #expect(search.episodeGuideDestination(for: refreshed, committedQuery: query,
                                               generation: search.searchGeneration)?.episodeNumber == 4)

        let otherRequest = "Bleach TYBW [2022] S03E01"
        search.search(queryText: otherRequest)
        try await finish { search.isSearching }
        let sameTitle = try #require(search.displayedTitleSpotlight)
        #expect(search.episodeGuideDestination(for: sameTitle, committedQuery: query, generation: search.searchGeneration) == nil)
        let current = search.episodeGuideDestination(for: sameTitle, committedQuery: otherRequest, generation: search.searchGeneration)
        #expect(current?.id == item.id && current?.seasonNumber == 3 && current?.episodeNumber == 1)
    }

    @Test func aLaterCompetingExactMatchRetiresTheEpisodeBannerWithoutDroppingEitherTitle() async throws {
        var competitor = Self.series
        competitor.id = "series-tmdb-987654"
        let provider = EpisodesProvider(secondPageSeries: competitor)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: Self.query)
        try await finish { search.isSearching }
        let spotlight = try #require(search.displayedTitleSpotlight)
        let generation = search.searchGeneration
        #expect(search.hasMore && spotlight == Self.series)
        #expect(search.episodeGuideDestination(for: spotlight, committedQuery: Self.query, generation: generation) != nil)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results.map(\.id) == [Self.series.id, competitor.id])
        #expect(search.displayedTitleSpotlight == nil)
        #expect(search.episodeGuideDestination(for: spotlight, committedQuery: Self.query, generation: generation) == nil)
    }

    @Test func aPlainSingleExactTitleIsFeaturedWithoutInventingAnEpisodeAction() async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.selectedType = .series
        let plain = "Bleach TYBW [2022]"
        search.search(queryText: plain)
        try await finish { search.isSearching }
        #expect(search.results == [Self.series] && search.hasMore)
        #expect(search.displayedTitleSpotlight == Self.series)
        #expect(search.episodeGuideDestination(for: Self.series, committedQuery: plain,
                                               generation: search.searchGeneration) == nil)
    }

    @Test func explicitTitleSortKeepsTheRequestedEpisodeAboveTheSortedAlternatives() async throws {
        let first = MediaPreview(id: "series-a", type: .series, title: "Bleach Archive", year: 2022)
        let last = MediaPreview(id: "series-z", type: .series, title: "Zanpakutō Stories", year: 2022)
        var competitor = Self.series
        competitor.id = "series-tmdb-987654"
        let provider = EpisodesProvider(acceptsAlias: true, knownTitlePages: [[last, Self.series, first], [competitor]])
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.sortOption = .titleAsc
        let query = "Bleach Thousand Year Blood Wars 2022 Season 2, Episode 4"
        search.search(queryText: query)
        try await finish { search.isSearching }
        try #require(search.results == [Self.series, first, last] || search.results == [first, Self.series, last])
        let featured = search.displayedTitleSpotlight
        #expect(featured == Self.series)
        #expect(search.searchGridRows(excluding: featured?.id).map(\.id) == [first.id, last.id])
        let generation = search.searchGeneration
        let destination = search.episodeGuideDestination(for: Self.series, committedQuery: query, generation: generation)
        #expect(destination?.id == Self.series.id && destination?.seasonNumber == 2 && destination?.episodeNumber == 4)
        #expect(search.episodeGuideDestination(for: first, committedQuery: query, generation: generation) == nil)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(Set(search.results.map(\.id)) == [first.id, Self.series.id, last.id, competitor.id])
        #expect(search.displayedTitleSpotlight == nil)
        #expect(search.episodeGuideDestination(for: Self.series, committedQuery: query, generation: generation) == nil)
    }

    #if !VPSTUDIO_SORTED_EXACT_EPISODE_BASELINE
    @Test func theLateExactEpisodeCardOpensItsGuideWithoutInsertingASpotlight() async throws {
        let exact = MediaPreview(id: "series-exact", type: .series, title: "Lumen", year: 2024)
        let related = MediaPreview(id: "series-other", type: .series, title: "Lumen Stories", year: 2024)
        let query = "Lumen (2024) S02E04"
        let provider = EpisodesProvider(secondPageSeries: exact, originalWidthSeries: exact, genericFirstPage: [related])
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.sortOption = .titleAsc
        search.search(queryText: query)
        try await finish { search.isSearching }
        try #require(search.results == [related] && search.hasMore)
        #expect(search.displayedTitleSpotlight == nil)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results == [exact, related] && search.displayedTitleSpotlight == nil)
        let generation = search.searchGeneration
        let destination = search.episodeGuideDestination(for: exact, committedQuery: query,
                                                         generation: generation, entry: .resultCard)
        #expect(destination?.id == exact.id && destination?.seasonNumber == 2 && destination?.episodeNumber == 4)
        #expect(search.episodeGuideDestination(for: related, committedQuery: query,
                                              generation: generation, entry: .resultCard) == nil)
        search.sortOption = .releaseDateAsc
        #expect(search.episodeGuideDestination(for: exact, committedQuery: query,
                                              generation: generation, entry: .resultCard) == nil)
    }
    #endif

    #if os(visionOS)
    @Test(arguments: ["standard", "narrow", "largest"])
    func guideActionRendersWithoutClippingTheRequestedEpisode(_ variant: String) throws {
        var activations = 0
        let width: CGFloat = variant == "standard" ? 650 : 400
        let banner = SearchEpisodeMatchRow(item: Self.series, episodeLabel: "S02E04",
            episodeName: "The Selected Episode", onOpen: { activations += 1 })
            .frame(width: width)
            .padding(12)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, variant == "largest" ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: banner)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width + 24 && image.size.height > 100 && activations == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_EPISODE_GUIDE_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent("episode-guide-\(variant).png"))
        }
    }
    #endif

    private static let query = "Bleach TYBW [2022] S02E04"
    private static let series = MediaPreview(id: "series-omdb-tt14986406", type: .series,
        title: "Bleach: Thousand-Year Blood War", year: 2022)
    private static let wrongType = MediaPreview(id: "movie-same-title", type: .movie, title: series.title, year: 2022)
    private static let other = MediaPreview(id: "series-related", type: .series, title: "Bleach", year: 2022)

    @Test(arguments: ["Bleach TYBW 2022 S02E04", "Bleach TYBW S2 · E4 2022",
                      "Bleach TYBW 2022 Season 2, Episode 4"])
    func recognizedTitleWithAnUnbracketedYearKeepsItsEpisodeAndCursor(_ query: String) async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.queryDraft == query && search.yearFilter == nil)
        try #require(search.results == [Self.series] && search.hasMore)
        let destination = try #require(search.titleResultDestination(for: Self.series, committedQuery: query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results == [Self.series, Self.other])
        #expect(await provider.recorded() == [
            .init(title: "Bleach TYBW", type: .series, year: 2022, page: 1),
            .init(title: "Bleach TYBW", type: .series, year: 2022, page: 2)
        ])
    }

    @Test func fullReportedBleachAliasCanResolveAReleaseYearAndEpisode() async throws {
        let query = "Bleach Thousand Year Blood Wars 2022 Season 2, Episode 4"
        let provider = EpisodesProvider(acceptsAlias: true)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.results == [Self.series])
        #expect(search.submittedQuery == query)
        let destination = try #require(search.titleResultDestination(for: Self.series, committedQuery: query))
        #expect(destination.year == 2022 && destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(await provider.recorded().allSatisfy { $0.year == 2022 && $0.type == .series })
        #expect(await provider.personLookups() == 0)
    }

    @Test func fullwidthBleachQueryKeepsTheTypedTextAndExactEpisodeAcrossPages() async throws {
        let query = "Ｂｌｅａｃｈ　ＴＹＢＷ［２０２２］　Ｓ０２Ｅ０４"
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.queryDraft == query && search.submittedQuery == query)
        let item = try #require(search.displayedTitleSpotlight)
        #expect(item.id == Self.series.id && item.year == 2022)
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: query))
        #expect(Optional(target.coordinate) == EpisodePlaybackCoordinate(season: 2, episode: 4))
        let destination = search.episodeGuideDestination(for: item, committedQuery: query, generation: search.searchGeneration)
        #expect(destination?.id == item.id && destination?.seasonNumber == 2 && destination?.episodeNumber == 4)
        try #require(search.hasMore)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results.map(\.id) == [Self.series.id, Self.other.id])
        #expect(await provider.recorded() == [
            .init(title: "Bleach TYBW", type: .series, year: 2022, page: 1),
            .init(title: "Bleach TYBW", type: .series, year: 2022, page: 2)
        ])
        #expect(await provider.personLookups() == 0)

        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_WIDTH_RENDER"] {
            for (name, size, width) in [("standard", DynamicTypeSize.large, 650.0),
                                        ("largest", DynamicTypeSize.accessibility5, 400.0)] {
                let row = SearchEpisodeMatchRow(item: item,
                    episodeLabel: String(format: "S%02dE%02d", target.coordinate.season, target.coordinate.episode),
                    onOpen: { Issue.record("Rendering must not activate the guide") })
                    .frame(width: width)
                    .padding(12)
                    .background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: row)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 24 && image.size.height > 100)
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("wide-query-episode-\(name).png"))
            }
        }
        #endif
    }

    @Test func anOriginalWidthProviderMatchKeepsItsOwnNextPage() async throws {
        let title = MediaPreview(id: "series-tmdb-419", type: .series, title: "怪獣８号", year: 2024)
        let related = MediaPreview(id: "series-tmdb-923", type: .series, title: "怪獣８号 特集", year: 2024)
        let query = "怪獣８号 （２０２４） ０１ｘ０４"
        let provider = EpisodesProvider(secondPageSeries: related, originalWidthSeries: title)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        let found = try #require(search.displayedTitleSpotlight)
        #expect(found == title && search.submittedQuery == query)
        let target = try #require(SearchExactEpisodeTarget(item: found, committedQuery: query))
        #expect(Optional(target.coordinate) == EpisodePlaybackCoordinate(season: 1, episode: 4))
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results == [title, related])
        #expect(await provider.recorded() == [
            .init(title: "怪獣8号", type: .series, year: 2024, page: 1),
            .init(title: "怪獣８号", type: .series, year: 2024, page: 1),
            .init(title: "怪獣８号", type: .series, year: 2024, page: 2)
        ])
    }

    @Test func wideSyntaxDoesNotGuessAReleaseOrTurnALinkIntoAProviderQuery() async throws {
        let unqualified = TitleSearchQueryPolicy.intent(for: "Blade Runner ２０４９")
        #expect(unqualified.title == "Blade Runner 2049" && unqualified.year == nil)
        #expect(TitleSearchQueryPolicy.intent(for: "Show ４ｘ４").episode == nil)
        #expect(TitleSearchQueryPolicy.intent(for: "Show ［Ｓ０２Ｅ０４）").episode == nil)
        #expect(TitleSearchQueryPolicy.standaloneEpisodeCoordinate("（Ｓ０２：Ｅ０４）") == .init(season: 2, episode: 4))
        let roman = MediaPreview(id: "roman", type: .movie, title: "Chapter Ⅳ", year: 2024)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [roman], query: "Chapter ＩＶ") == nil)

        let provider = EpisodesProvider()
        for link in ["ｈｔｔｐｓ：／／private.invalid/share", "https:／／private.invalid/share",
                     "ｈｔｔｐｓ：／／www.imdb.com/title/tt14986406/"] {
            #expect(TitleSearchQueryPolicy.recentSearchText(for: link) == nil)
            #expect(TitleSearchQueryPolicy.imdbTitleID(in: TitleSearchQueryPolicy.intent(for: link).title) == nil)
            await #expect(throws: AppError.self) {
                try await TitleSearchQueryPolicy.search(service: provider, query: link, type: nil,
                                                       page: 1, year: nil, language: nil)
            }
        }
        #expect(await provider.recorded().isEmpty)
    }

    @Test func unbracketedYearsDoNotReinterpretLiteralNumbersOrTwoDifferentYears() {
        for title in ["1917", "Blade Runner 2049", "Class of 1984", "Bleach TYBW (2022) 2024",
                      "Bleach TYBW (2022) S2E4 2024"] {
            let intent = TitleSearchQueryPolicy.intent(for: title)
            #expect(intent.title == title && intent.year == nil && intent.episode == nil)
        }
        let title = TitleSearchQueryPolicy.intent(for: "Bleach TYBW Season 1 Episode 2022")
        #expect(title.title == "Bleach TYBW" && title.year == nil && title.episodeLabel == "S01E2022")
        let ambiguous = "Bleach TYBW (2022) S2E4 2024"
        #expect(TitleSearchQueryPolicy.bareReleaseYearSuggestion(for: ambiguous,
            literal: TitleSearchQueryPolicy.intent(for: ambiguous)) == nil)
    }

    @Test(arguments: ["Bleach TYBW [2022] S02E04", "Bleach TYBW (2022) season 2 episode 4",
                      "Bleach TYBW Season 2, Episode 4 [2022]", "Bleach TYBW S2 E4 (2022)",
                      "Bleach TYBW (2022) · Season 2, Episode 4", "Bleach TYBW (2022) · S2 · E4",
                      "Bleach TYBW [S02:E04] [2022]", "Bleach TYBW Season 2 · Episode 4 (2022)"])
    func aSearchWithYearAndEpisodeUsesTheSeriesCatalogAcrossPages(_ query: String) async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.submittedQuery == query && search.queryDraft == query)
        #expect(search.results == [Self.series])
        #expect(search.hasMore)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results == [Self.series, Self.other])
        let calls = await provider.recorded()
        #expect(calls == [
            .init(title: "Bleach TYBW", type: .series, year: 2022, page: 1),
            .init(title: "Bleach TYBW", type: .series, year: 2022, page: 2),
        ])
        #expect(await provider.personLookups() == 0)
    }

    @Test(arguments: ["Bleach TYBW [2022] S02E04", "Bleach TYBW season 2 episode 4 (2022)",
                      "Bleach TYBW S2 · E4 (2022)"])
    func anEpisodeQueryDoesNotSilentlyChangeAnExplicitMovieFilter(_ query: String) async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.selectedType = .movie
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.selectedType == .movie)
        #expect(search.results.isEmpty && !search.hasMore)
        #expect(await provider.recorded().isEmpty)
        #expect(await provider.personLookups() == 0)
        search.selectedType = .series
        search.handleSelectedTypeChange()
        try await finish { search.isSearching }
        #expect(search.results == [Self.series])
    }

    @Test func aYearRangeOutsideTheTypedReleaseDoesNotSearchUnusablePages() async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.yearRangePreset = .tens
        search.search(queryText: Self.query)
        try await finish { search.isSearching }

        #expect(search.submittedQuery == Self.query)
        #expect(search.yearRangePreset == .tens)
        #expect(search.results.isEmpty && !search.hasMore)
        #expect(await provider.recorded().isEmpty)
    }

    @Test func resolvingAFilterConflictPreservesExactEpisodeAndUnrelatedPreferences() async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.selectedType = .movie
        search.yearFilter = 2024
        search.languageFilters = ["fr-FR"]
        search.sortOption = .releaseDateDesc
        search.search(queryText: Self.query)

        let conflict = try #require(search.titleSearchFilterConflict)
        #expect(conflict.requestedType == .series && conflict.episodeLabel == "S02E04")
        #expect(conflict.requestedYear == 2022 && conflict.conflictingYear == 2024)
        #expect(await provider.recorded().isEmpty)
        #expect(search.explorePhase == .empty && !search.isSearching && search.error == nil)
        search.resolveTitleSearchFilterConflict(conflict, for: Self.query)
        try await finish { search.isSearching }

        #expect(search.titleSearchFilterConflict == nil && search.yearFilter == nil)
        #expect(search.selectedType == .series && search.languageFilters == ["fr-FR"])
        #expect(search.sortOption == .releaseDateDesc && search.queryDraft == Self.query)
        #expect(search.results == [Self.series])
        let destination = try #require(search.titleResultDestination(for: Self.series, committedQuery: Self.query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(await provider.recorded() == [.init(title: "Bleach TYBW", type: .series, year: 2022, page: 1)])
    }

    @Test func staleConflictActionCannotModifyFiltersForAnEditedQuery() async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.selectedType = .movie
        search.yearRangePreset = .tens
        search.search(queryText: Self.query)
        let conflict = try #require(search.titleSearchFilterConflict)

        search.queryDraft = "Dune [2021]"
        search.resolveTitleSearchFilterConflict(conflict, for: Self.query)
        #expect(search.queryDraft == "Dune [2021]")
        #expect(search.selectedType == .movie && search.yearRangePreset == .tens)
        #expect(await provider.recorded().isEmpty)
        search.clearSearchText()
        #expect(search.titleSearchFilterConflict == nil)
    }

    @Test func aliasesCarryKnownConstraintsWithoutInferringThemForOrdinaryKeywords() throws {
        func conflict(_ query: String, type: MediaType?, year: Int?, range: YearRangePreset? = nil)
            -> SearchTitleFilterConflict? {
            SearchTitleFilterConflict(intent: TitleSearchQueryPolicy.intent(for: query), selectedType: type,
                selectedYear: year, selectedRange: range)
        }
        let alias = try #require(conflict("bleach thousand year blood wars", type: .movie, year: 2004))
        #expect(alias.requestedType == .series && alias.requestedYear == 2022 && alias.episodeLabel == nil)
        #expect(conflict("Bleach TYBW [2022]", type: .series, year: nil, range: .twenties) == nil)
        #expect(conflict("Blade Runner 2049", type: .series, year: 2024) == nil)
        let exactYear = try #require(conflict("Dune [2021]", type: .movie, year: 1984))
        #expect(exactYear.requestedType == nil && exactYear.requestedYear == 2021)
    }

    @Test func onlyAnUnambiguousEpisodeSuffixChangesSearchIntent() {
        for query in ["Show S2E4", "Show [S02E04]", "Show (s02e04)", "Show S02E04",
                      "Show s2 e4", "Show  season 02  episode 04", "Show Season 2, Episode 4",
                      "Show, season 2 episode 4", "Show — Season 2, Episode 4",
                      "Show [Season 2 Episode 4]", "Show (Season 2, Episode 4)", "Show season ２ episode 4"] {
            let intent = TitleSearchQueryPolicy.intent(for: query)
            #expect(intent.title == "Show" && intent.episodeLabel == "S02E04")
        }
        for title in ["Blade Runner 2049", "S02E04", "Show S02E00", "Show S1000E01",
                      "Show S02E04-S02E05", "Show S02E04 S03E04", "ShowS02E04", "Show S02E04 review",
                      "Show S02E04 [2022] season 3 episode 4", "Show 2x4", "Show Season 2",
                      "Show season 2 episodes 3-4", "Show season ٢ episode 4", "Season 2 Episode 4",
                      "Show season 2 episode 00", "Show season 0000 episode 4",
                      "Show season 2 episode 4 S03E01", "Show (Season 2 Episode 4]"] {
            let intent = TitleSearchQueryPolicy.intent(for: title)
            #expect(intent.episode == nil && intent.title == title)
        }
        let special = TitleSearchQueryPolicy.intent(for: "Show [2022] S00E01")
        #expect(special.title == "Show" && special.year == 2022 && special.episodeLabel == "S00E01")
        let specialWords = TitleSearchQueryPolicy.intent(for: "Show season 0 episode 1 (2022)")
        #expect(specialWords == special)
        let ambiguousYear = TitleSearchQueryPolicy.intent(for: "Show (2022) S02E04 [2024]")
        #expect(ambiguousYear.episode == nil)
    }

    @Test func acceptsCompactDisplayedEpisodeLabelsWithoutInterpretingOrdinaryPunctuation() {
        for suffix in ["S2 · E4", "S02:E04", "s2:e4", "S2.E4", "s2·e4", "S2: E4", "[S2 · E4]",
                       "(S2 E4)", "[Season 2 · Episode 4]", "Season 2 · Episode 4", "Season 2: Episode 4"] {
            let intent = TitleSearchQueryPolicy.intent(for: "Show · \(suffix)")
            #expect(intent.title == "Show" && intent.episodeLabel == "S02E04")
        }
        for literal in ["S2 · E4", "Show S2 · E0", "Show (S2 · E4]", "Show S2 · E4)",
                        "Show S2 · · E4", "Show S2: · E4", "Show S2..E4", "Show Season 2, · Episode 4",
                        "Show S2 . E4–E5", "Show S2 · E4 S3:E5", "Show Season 2. Episode 4 S3·E5",
                        "Cinema 2 · 4", "S2 Episode 4", "Jeep 4x4", "Show 2x4", "Show E4"] {
            let intent = TitleSearchQueryPolicy.intent(for: literal)
            #expect(intent.title == literal && intent.episode == nil)
        }
    }

    @Test func paddedCrossNotationTargetsOneEpisodeWithoutAcceptingDimensionsOrRanges() {
        for suffix in ["2x04", "02X004", "(2x04)", "[2X04]", "２x04"] {
            let intent = TitleSearchQueryPolicy.intent(for: "Show (2022) \(suffix)")
            #expect(intent.title == "Show" && intent.year == 2022 && intent.episodeLabel == "S02E04")
        }
        for literal in ["2x04", "Jeep 4x4", "Show 3840x2160", "Show 2x00", "Show 2x04-05",
                        "Show 2x04 3x05", "Show (2x04]", "Show 2x04 review", "Show ٢x04"] {
            let intent = TitleSearchQueryPolicy.intent(for: literal)
            #expect(intent.title == literal && intent.episode == nil)
        }
    }

    @Test(arguments: [
        "Bleach Thousand-Year Blood Wars (2022) S02E04 — Headless Star",
        "Bleach TYBW 2022 S2 · E4 - A Title That Looks Like a Release (2024)",
        "Bleach TYBW Season 2, Episode 4 [2022] – The Storm - Part 1",
        "Bleach TYBW (2022) - S02E04 — Name"
    ])
    func pastedEpisodeCardFindsTheSeriesAndKeepsItsRealPagination(_ query: String) async throws {
        let provider = EpisodesProvider(acceptsAlias: true)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.submittedQuery == query && search.queryDraft == query)
        #expect(search.results == [Self.series] && search.hasMore)
        let destination = try #require(search.titleResultDestination(for: Self.series, committedQuery: query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4 && destination.episodeId == nil)
        #expect(TitleSearchQueryPolicy.episodeDestination(for: Self.other, query: query) == nil)
        let first = await provider.recorded()
        #expect(first.allSatisfy { $0.type == .series && $0.year == 2022 })
        let winning = try #require(search.matchedTitleQuery)
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results == [Self.series, Self.other])
        #expect(await provider.recorded() == first + [.init(title: winning, type: .series, year: 2022, page: 2)])
    }

    @Test func episodeNameDashesDoNotReinterpretARangeOrASecondCoordinate() {
        let copied = TitleSearchQueryPolicy.intent(for: "A - B (2022) S02E04 — A story - told twice")
        #expect(copied.title == "A - B" && copied.year == 2022 && copied.episodeLabel == "S02E04")
        for literal in ["A - B", "A 2x4 - Cast", "A S02E04 — 05", "A S02E04 - S02E05",
                        "A S02E04 - S2 · E5 Extra", "A S02E04 - Guest S03E05",
                        "A S02E04 — https://example.invalid/other"] {
            let intent = TitleSearchQueryPolicy.intent(for: literal)
            #expect(intent.title == literal && intent.episode == nil && intent.year == nil)
        }
        let link = "https://lookalike.imdb.com/title/tt14986406/"
        let intent = TitleSearchQueryPolicy.intent(for: "\(link) S02E04 - Headless Star")
        #expect(intent.title == link && TitleSearchQueryPolicy.imdbTitleID(in: intent.title) == nil)
    }

    @Test(arguments: ["bleach thousand year blood wars season 2 episode 4 [2022]",
                      "bleach thousand year blood wars S2 · E4 [2022]",
                      "bleach thousand year blood wars 2x04 [2022]"])
    func reportedBleachSpellingStillFindsTheSequelWithAnEpisodeLabel(_ query: String) async throws {
        let provider = EpisodesProvider(acceptsAlias: true)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.results == [Self.series])
        #expect(search.submittedQuery == query && search.queryDraft == query)
        #expect(search.titleResultDestination(for: Self.series, committedQuery: query)?.episodeNumber == 4)
        #expect(await provider.recorded() == [
            .init(title: "bleach thousand year blood wars", type: .series, year: 2022, page: 1),
            .init(title: "Bleach Thousand-Year Blood War", type: .series, year: 2022, page: 1)
        ])
        #expect(await provider.personLookups() == 0)
    }

    @Test func aTitleSearchFromDramaKeepsTheEpisodeActionWithoutDiscardingBrowseState() async throws {
        let provider = EpisodesProvider(acceptsAlias: true)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        let drama = Genre(id: 18, name: "Drama")
        search.selectGenre(drama)
        try await finish { search.isSearching }
        #expect(search.isGenreBrowsing && !search.isShowingTitleSearch)
        #expect(search.emptyStateQuery == "Drama")

        let query = "bleach thousand year blood wars season 2 episode 4 [2022]"
        search.search(queryText: query)
        try await finish { search.isSearching }
        #expect(search.isShowingTitleSearch && !search.isGenreBrowsing)
        #expect(search.selectedGenre == drama)
        #expect(search.emptyStateQuery == query)
        #expect(search.results == [Self.series])
        let episode = try #require(search.titleResultDestination(for: Self.series, committedQuery: query))
        #expect(episode.seasonNumber == 2 && episode.episodeNumber == 4)

        search.clearSearchText()
        try await finish { search.isSearching }
        #expect(search.isGenreBrowsing && !search.isShowingTitleSearch)
        #expect(search.selectedGenre == drama && search.emptyStateQuery == "Drama")
        #expect(search.titleResultDestination(for: Self.series, committedQuery: query) == nil)
    }

    @Test func episodeArtworkWillNotUseAnotherSeasonsStillOrAForeignTitle() throws {
        var title = Self.series
        title.backdropPath = "/show-backdrop.jpg"
        title.posterPath = "/show-poster.jpg"
        var selected = title
        selected.episodeId = "opaque-04"
        selected.episodeStillPath = "/episode04-still.jpg"
        selected.seasonNumber = 2
        selected.episodeNumber = 4
        let art = SearchEpisodeMatchArtwork(item: title, episodeLabel: "S02E04", savedEpisode: selected)
        #expect(art.still == selected.episodeStillURL && art.still != nil)
        #expect(art.backdrop == title.backdropURL && art.poster == title.posterURL)
        #expect(SearchEpisodeMatchArtwork(item: title, episodeLabel: "S03E04", savedEpisode: selected).still == nil)
        #expect(SearchEpisodeMatchArtwork(item: Self.other, episodeLabel: "S02E04", savedEpisode: selected).still == nil)
        #expect(SearchEpisodeMatchArtwork(item: title, episodeLabel: "S02E05", savedEpisode: selected).still == nil)
        #expect(SearchEpisodeMatchArtwork(item: title, episodeLabel: "garbled", savedEpisode: selected).still == nil)
        selected.episodeStillPath = "file:///private/unauthorized.png"
        #expect(SearchEpisodeMatchArtwork(item: title, episodeLabel: "S02E04", savedEpisode: selected).still == nil)
        let sameURL = try #require(title.posterURL)
        title.backdropPath = sameURL.absoluteString
        selected.episodeStillPath = sameURL.absoluteString
        let duplicate = SearchEpisodeMatchArtwork(item: title, episodeLabel: "S02E04", savedEpisode: selected)
        #expect(duplicate.still == nil && duplicate.backdrop == nil && duplicate.poster == sameURL)
    }

    @Test func unseenExactEpisodeUsesItsCachedStillInGuestModeWithoutQueryingTheCatalog() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await db.saveEpisodes([
            Self.artEpisode(id: "cached-unwatched", path: "/cached-unwatched.jpg"),
            Self.artEpisode(id: "neighbor", episode: 5, path: "/neighbor.jpg"),
            Self.artEpisode(id: "foreign", media: Self.other.id, path: "/foreign.jpg"),
            Self.artEpisode(id: "s03e04", path: "/contradictory.jpg")
        ])
        let provider = EpisodesProvider(artworkRows: [Self.artEpisode(id: "server-wrong", path: "/not-needed.jpg")])
        let search = SearchViewModel(metadataService: provider)
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        let metadata = await search.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata
        #expect(metadata?.still?.path == "/t/p/w500/cached-unwatched.jpg")
        #expect(await provider.episodeReads().isEmpty)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test func episodeArtworkDoesNotChangePageDemandAndRejectsARetiredRead() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var correct = Self.artEpisode(id: "unwatched-target", path: "/catalog-unwatched.jpg")
        correct.title = "Verified episode"
        let provider = EpisodesProvider(artworkRows: [
            correct, Self.artEpisode(id: "other-season", season: 3, path: "/other-season.jpg"),
            Self.artEpisode(id: "other-show", media: Self.other.id, path: "/other-show.jpg")
        ], artworkHold: hold)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: Self.query)
        try await finish { search.isSearching }
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        var owns = true
        let retired = Task { await search.loadExactEpisode(target, database: db, isCurrent: { owns }) }
        for _ in 0..<100 {
            if await !provider.episodeReads().isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await provider.episodeReads() == ["\(Self.series.id)|series|2"])
        // The still lookup is still held. The real search has no dependency on it.
        search.loadMore()
        try await finish { search.isLoadingMore }
        #expect(search.results == [Self.series, Self.other])
        let before = search.results
        let requestCount = await provider.recorded().count
        owns = false
        release.finish()
        #expect(await retired.value == nil)
        let current = await search.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata
        #expect(current?.still?.path == "/t/p/w500/catalog-unwatched.jpg")
        #expect(current?.title == "Verified episode")
        #expect(await provider.recorded().count == requestCount)
        #expect(search.results == before)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test func remoteStillRequiresTheExactSeriesAndAnUnambiguousCoordinate() throws {
        var result = Self.series
        result.tmdbId = 151
        let target = try #require(SearchExactEpisodeTarget(item: result, committedQuery: Self.query))
        let safe = Self.artEpisode(id: "151-s2e4", media: "series-tmdb-151", path: "/correct.jpg")
        let foreign = Self.artEpisode(id: "151-s2e4", media: "movie-tmdb-151", path: "/wrong-kind.jpg")
        let contradiction = Self.artEpisode(id: "151-s1e4", media: "series-tmdb-151", path: "/wrong-id.jpg")
        #expect(target.metadata(inCatalog: [foreign, contradiction, safe])?.still?.path.hasSuffix("/correct.jpg") == true)
        #expect(target.metadata(inCatalog: [foreign, contradiction]) == nil)
        #expect(target.metadata(inCatalog: [safe, Self.artEpisode(id: "another", path: "/competing.jpg")]) == nil)
        #expect(SearchExactEpisodeTarget(item: Self.other, committedQuery: Self.query) == nil)
        #expect(SearchExactEpisodeTarget(item: Self.series, committedQuery: "Bleach TYBW") == nil)
    }

    @Test func aCachedNameSurvivesAnArtOnlyCatalogResultForTheSameEpisode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveEpisodes([.init(id: "s02e04", mediaId: Self.series.id, seasonNumber: 2,
            episodeNumber: 4, title: "The Light Before Dawn")])
        var unnamed = Self.artEpisode(id: "catalog-target", path: "/guide.jpg")
        unnamed.title = " Episode 4 "
        let provider = EpisodesProvider(artworkRows: [unnamed])
        let search = SearchViewModel(metadataService: provider)
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        let metadata = await search.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata
        #expect(metadata?.title == "The Light Before Dawn")
        #expect(metadata?.still?.path == "/t/p/w500/guide.jpg")
        #expect(await provider.episodeReads() == ["\(Self.series.id)|series|2"])
    }

    @Test func anIMDbCatalogCanNameAnEpisodeEvenWhenItsSeriesCardHasANumericCrossReference() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var item = Self.series
        item.tmdbId = 151
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: Self.query))
        let row = Episode(id: "catalog-episode", mediaId: item.id, seasonNumber: 2, episodeNumber: 4,
            title: "The Verified Episode")
        let provider = EpisodesProvider(artworkRows: [row])
        let model = SearchViewModel(metadataService: provider)
        let metadata = await model.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata
        #expect(metadata?.title == row.title)
        #expect(metadata?.still == nil)
        #expect(await provider.episodeReads() == ["\(item.id)|series|2"])
        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_EPISODE_CATALOG_RENDER"] {
            for (name, width, type) in [("standard", 615.0, DynamicTypeSize.large),
                                        ("largest-text", 410.0, .accessibility5)] {
                let banner = SearchEpisodeMatchRow(item: item, episodeLabel: "S02E04",
                    episodeName: metadata?.title, onOpen: { Issue.record("Detached preview invoked navigation") })
                    .frame(width: width).padding(16).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, type).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: banner)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(Int(image.size.width.rounded()) == Int(width + 32))
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
            }
        }
        #endif
    }

    @Test(arguments: ["empty", "wrong-title", "timeout", "matched", "unnamed"])
    func aNumericArtworkLookupDoesNotHideTheSelectedSeriesEpisode(_ reply: String) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var item = Self.series
        item.tmdbId = 151
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: Self.query))
        var numeric = Self.artEpisode(id: "151-s2e4",
            media: ["matched", "unnamed"].contains(reply) ? "series-tmdb-151" : "series-tmdb-999",
            path: "/numeric-art.jpg")
        if reply == "unnamed" { numeric.stillPath = nil }
        numeric.title = reply == "unnamed" ? "Episode 4" : "Verified Numeric Episode"
        let stable = Episode(id: "catalog-episode", mediaId: item.id, seasonNumber: 2, episodeNumber: 4,
            title: "The Verified Episode")
        let provider = EpisodesProvider(artworkRows: [stable], supportsNumeric: true,
            numericRows: reply == "empty" ? [] : [numeric], numericTimesOut: reply == "timeout")
        let model = SearchViewModel(metadataService: provider)
        let metadata = await model.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata
        if reply == "matched" {
            #expect(metadata?.title == numeric.title)
            #expect(metadata?.still?.path == "/t/p/w500/numeric-art.jpg")
            #expect(await provider.episodeReads() == ["numeric|151|2"])
        } else {
            #expect(metadata?.title == stable.title)
            #expect(metadata?.still == nil)
            #expect(await provider.episodeReads() == ["numeric|151|2", "\(item.id)|series|2"])
        }
    }

    @Test func aStalledCrossReferenceCannotSpendTheSelectedSeriesCatalogBudget() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var item = Self.series
        item.tmdbId = 151
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: Self.query))
        let hold = HeldNumericEpisodeRead()
        var selected = Self.artEpisode(id: "exact-catalog-row", path: "/selected-episode.jpg")
        selected.title = "The Selected Series Episode"
        var late = Self.artEpisode(id: "151-s2e4", media: "series-tmdb-151", path: "/late-cross-reference.jpg")
        late.title = "Late Cross-Reference"
        let provider = EpisodesProvider(artworkRows: [selected], supportsNumeric: true, numericRows: [late], numericGate: hold)
        let model = SearchViewModel(metadataService: provider)
        let metadata = await model.loadExactEpisode(target, database: db, budget: .seconds(1), isCurrent: { true })?.metadata
        let reads = await provider.episodeReads()
        await hold.release()
        let observed = [metadata?.title ?? "<no episode name>", metadata?.still?.absoluteString ?? "<no still>"] + reads
        let expected = [try #require(selected.title), try #require(selected.stillURL).absoluteString,
            "numeric|151|2", "\(item.id)|series|2"]
        #expect(observed == expected)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test(arguments: [false, true])
    func anEmptySeriesCatalogDoesNotHideAnUnavailableCrossReference(_ numericTimesOut: Bool) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var item = Self.series
        item.tmdbId = 151
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: Self.query))
        let provider = EpisodesProvider(supportsNumeric: true, numericTimesOut: numericTimesOut)
        let model = SearchViewModel(metadataService: provider)
        let read = await model.loadExactEpisode(target, database: db, isCurrent: { true })
        #expect(read == (numericTimesOut ? .unavailable : .unconfirmed))
        #expect(await provider.episodeReads() == ["numeric|151|2", "\(item.id)|series|2"])
    }

    @Test func retryFetchesTheSelectedSeasonRatherThanReplayingItsCachedEmptyReply() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var item = Self.series
        item.tmdbId = 151
        let upstream = EpisodesProvider(acceptsAlias: true, supportsNumeric: true, numericTimesOut: true,
            knownTitlePages: [[item], [Self.other]])
        let provider = CachingMetadataProvider(wrapping: upstream, configuration: MetadataProviderConfiguration(),
            cache: MetadataResponseCache())
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: Self.query)
        try await finish { search.isSearching }
        try #require(search.displayedTitleSpotlight?.id == item.id)
        search.loadMore()
        try await finish { search.isLoadingMore }
        try #require(search.currentPage == 2)
        let results = search.results
        let generation = search.searchGeneration
        let revision = search.resultsRevision
        let titleQueries = await upstream.recorded()
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: Self.query))
        for season in [1, 2] {
            #expect(try await provider.getEpisodes(id: item.id, type: .series, season: season).isEmpty)
        }
        var appeared = Self.artEpisode(id: "new-exact-s02e04", path: "/now-available.jpg")
        appeared.title = "Newly Available Episode"
        await upstream.replaceArtworkRows(with: [appeared])

        let check = SearchEpisodeCheck<String>()
        func load(_ request: SearchEpisodeCheck<String>.Request) async {
            #if VPSTUDIO_EPISODE_RETRY_CACHE_BASELINE
            await check.load(request, ownsRequest: { search.searchGeneration == generation }) { owns in
                await search.loadExactEpisode(target, database: db, isCurrent: owns)
            }
            #else
            await check.load(request, season: target.coordinate.season,
                ownsRequest: { search.searchGeneration == generation }) { owns in
                await search.loadExactEpisode(target, database: db, isCurrent: owns)
            }
            #endif
        }
        let first = try #require(check.request(for: item.id))
        await load(first)
        #expect(check.value(for: item.id) == .unavailable && check.recovery(for: item.id) == .unavailable)
        #expect(await upstream.episodeReads() == ["\(item.id)|series|1", "\(item.id)|series|2", "numeric|151|2"])
        check.retryCheck(in: item.id)
        let retry = try #require(check.request(for: item.id))
        await load(retry)

        // Both ordinary reads below must use the correct per-season cache entry.
        #expect(try await provider.getEpisodes(id: item.id, type: .series, season: 1).isEmpty)
        let warmed = try await provider.getEpisodes(id: item.id, type: .series, season: 2)
        let updated = check.value(for: item.id)?.metadata
        let observed = [updated?.title ?? "<no episode name>", updated?.still?.absoluteString ?? "<no still>",
            warmed.first?.title ?? "<cache still empty>"] + (await upstream.episodeReads())
        let expected = [try #require(appeared.title), try #require(appeared.stillURL).absoluteString, try #require(appeared.title),
            "\(item.id)|series|1", "\(item.id)|series|2", "numeric|151|2", "numeric|151|2", "\(item.id)|series|2"]
        #expect(observed == expected)
        #expect(await upstream.recorded() == titleQueries)
        #expect(search.currentPage == 2 && search.results == results && search.resultsRevision == revision)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test func theSelectedNumericCatalogKeepsTheWholeDeadlineWithoutAnAliasRead() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let item = MediaPreview(id: "series-tmdb-151", type: .series, title: "Night Shift", tmdbId: 999)
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: "Night Shift S02E04"))
        let row = Self.artEpisode(id: "151-s2e4", media: item.id, path: "/selected-numeric.jpg")
        let hold = HeldNumericEpisodeRead()
        let provider = EpisodesProvider(supportsNumeric: true, numericRows: [row], numericGate: hold)
        let model = SearchViewModel(metadataService: provider)
        let release = Task {
            try? await Task.sleep(for: .milliseconds(900))
            await hold.release()
        }
        let read = await model.loadExactEpisode(target, database: db, budget: .milliseconds(1_500), isCurrent: { true })
        release.cancel()
        await release.value
        #expect(read?.metadata?.still == row.stillURL)
        #expect(await provider.episodeReads() == ["numeric|151|2"])
    }

    @Test(arguments: [false, true])
    func aCanonicalNumericSeriesDoesNotReadAnotherShowOrRepeatTheSameSeason(returnsEpisode: Bool) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let item = MediaPreview(id: "series-tmdb-151", type: .series, title: "Night Shift", tmdbId: 999)
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: "Night Shift S02E04"))
        let wrong = Self.artEpisode(id: "999-s2e4", media: "series-tmdb-999", path: "/wrong-show.jpg")
        #expect(target.metadata(inCatalog: [wrong]) == nil)
        let correct = Self.artEpisode(id: "151-s2e4", media: item.id, path: "/right-show.jpg")
        let provider = EpisodesProvider(supportsNumeric: true, numericRows: returnsEpisode ? [correct] : [])
        let model = SearchViewModel(metadataService: provider)
        let metadata = await model.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata
        #expect(metadata?.still?.path == (returnsEpisode ? "/t/p/w500/right-show.jpg" : nil))
        #expect(await provider.episodeReads() == ["numeric|151|2"])
    }

    @Test func retiringTheExactResultStopsASecondCatalogRequest() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var item = Self.series
        item.tmdbId = 151
        let target = try #require(SearchExactEpisodeTarget(item: item, committedQuery: Self.query))
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let provider = EpisodesProvider(artworkRows: [Self.artEpisode(id: "would-match", path: "/retired.jpg")],
            supportsNumeric: true, numericHold: hold)
        let model = SearchViewModel(metadataService: provider)
        var visible = true
        let read = Task { await model.loadExactEpisode(target, database: db, isCurrent: { visible }) }
        for _ in 0..<100 {
            if await !provider.episodeReads().isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await provider.episodeReads() == ["numeric|151|2"])
        visible = false
        release.finish()
        #expect(await read.value == nil)
        #expect(await provider.episodeReads() == ["numeric|151|2"])
    }

    #if os(visionOS)
    @Test func aTitleOnlyEpisodeRendersWithoutMovingTheStandardBanner() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let episodeName = "The Light Before Dawn"
        try await db.saveEpisodes([
            .init(id: "s02e04", mediaId: Self.series.id, seasonNumber: 2, episodeNumber: 4,
                  title: "  The Light  Before Dawn  "),
            .init(id: "s03e04", mediaId: Self.series.id, seasonNumber: 2, episodeNumber: 4, title: "Wrong season"),
            .init(id: "other", mediaId: Self.other.id, seasonNumber: 2, episodeNumber: 4, title: "Another series"),
        ])
        let search = SearchViewModel()
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        let metadata = try #require(await search.loadExactEpisode(target, database: db, isCurrent: { true })?.metadata)
        #expect(metadata.title == episodeName && metadata.still == nil)
        #expect(try await db.fetchWatchHistory().isEmpty)
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_NAMED_EPISODE_OUTPUT"]
        let profiles: [(String, CGFloat, DynamicTypeSize)] = [
            ("standard", 600, .large), ("narrow", 400, .large), ("largest", 460, .accessibility5),
        ]
        var opens = 0
        for (profile, width, size) in profiles {
            func capture(_ name: String?, file: String) throws -> CGSize {
                let banner = SearchEpisodeMatchRow(item: Self.series, episodeLabel: "S02E04", episodeName: name,
                    onOpen: { opens += 1 })
                    .frame(width: width).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: banner).uiImage)
                if let output {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: "\(file).png"))
                }
                return image.size
            }
            let pending = try capture(nil, file: "episode-\(profile)-pending")
            let named = try capture(metadata.title, file: "episode-\(profile)")
            #expect(named.width == width && pending.width == width)
            if !size.isAccessibilitySize { #expect(named.height == pending.height) }
            else { #expect(named.height > pending.height) }
        }
        #expect(opens == 0)
    }
    #endif

    private static func artEpisode(id: String, media: String? = nil, season: Int = 2, episode: Int = 4, path: String) -> Episode {
        .init(id: id, mediaId: media ?? series.id, seasonNumber: season, episodeNumber: episode, stillPath: path)
    }

    @Test func episodeNavigationUsesOnlyAResultForTheCommittedTitle() async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: Self.query)
        try await finish { search.isSearching }
        let exact = try #require(search.titleResultDestination(for: Self.series, committedQuery: Self.query))
        #expect(exact.id == Self.series.id && exact.episodeId == nil)
        #expect(exact.seasonNumber == 2 && exact.episodeNumber == 4)
        #expect(search.titleResultDestination(for: Self.wrongType, committedQuery: Self.query) == nil)
        #expect(TitleSearchQueryPolicy.episodeDestination(for: Self.other, query: Self.query) == nil)
        let earlierEdition = MediaPreview(id: "series-omdb-tt0434665", type: .series, title: Self.series.title, year: 2004)
        #expect(TitleSearchQueryPolicy.episodeDestination(for: earlierEdition, query: Self.query) == nil)

        // Draft text is not the authority for a still-visible result.
        let sameTitleDifferentEpisode = "Bleach TYBW [2022] S01E04"
        search.queryDraft = sameTitleDifferentEpisode
        #expect(search.titleResultDestination(for: Self.series, committedQuery: Self.query) == exact)
        search.search(queryText: sameTitleDifferentEpisode)
        try await finish { search.isSearching }
        #expect(search.results == [Self.series])
        #expect(search.titleResultDestination(for: Self.series, committedQuery: Self.query) == nil)
        #expect(search.titleResultDestination(for: Self.series, committedQuery: sameTitleDifferentEpisode)?.seasonNumber == 1)
    }

    @Test(arguments: [true, false], ["Bleach TYBW [2022] S02E04", "Bleach TYBW season 2 episode 4 (2022)",
                                    "Bleach TYBW 2x04 (2022)", "Bleach TYBW (2022) S02E04 — Unverified pasted episode name"])
    func detailVerifiesTheRequestedEpisodeInsteadOfReusingTheSavedSeason(episodeExists: Bool, query: String) async throws {
        let provider = EpisodesProvider()
        let search = SearchViewModel(metadataService: provider)
        search.search(queryText: query)
        try await finish { search.isSearching }
        let destination = try #require(search.titleResultDestination(for: Self.series, committedQuery: query))
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.saveSeriesViewingPosition(.init(seasonNumber: 1, episodeNumber: 4,
            episodeID: "opaque-saved", updatedAt: Date()), mediaId: Self.series.id)
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
            settingsManager: SettingsManager(database: database, secretStore: secrets))
        let metadata = EpisodeDetailCatalog(series: Self.series, episodeExists: episodeExists)
        let detail = DetailViewModel(appState: app, metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager())
        app.openSearchDetail(destination, initialAction: .none)
        let selection = try #require(app.searchDetailSelection)
        await detail.loadDetail(preview: selection, apiKey: "fixture")
        #expect(detail.selectedSeason == 2)
        #expect(app.searchDetailInitialAction == .none && app.activePlayerSession == nil)
        if episodeExists {
            #expect(detail.selectedEpisode?.id == "opaque-catalog-target")
            #expect(detail.primaryPlaybackIdentity?.episodeID == "opaque-catalog-target")
        } else {
            #expect(detail.selectedEpisode == nil && detail.primaryPlaybackIdentity == nil)
            #expect(detail.unavailableEpisodeTarget?.coordinate == .init(season: 2, episode: 4))
        }
    }

    private func finish(_ isRunning: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while isRunning(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!isRunning())
    }

    private actor HeldNumericEpisodeRead {
        private var pending: CheckedContinuation<Void, Never>?
        private var released = false

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { pending = $0 }
        }

        func release() {
            released = true
            pending?.resume()
            pending = nil
        }
    }

    private actor EpisodesProvider: MetadataProvider {
        struct Call: Sendable, Equatable {
            let title: String
            let type: MediaType?
            let year: Int?
            let page: Int
        }
        private var calls: [Call] = []
        private var personCalls = 0
        private var requestedEpisodes: [String] = []
        private let acceptsAlias: Bool
        private let acceptsReportedSpelling: Bool
        private var artworkRows: [Episode]
        private let artworkHold: AsyncStream<Void>?
        private let secondPageSeries: MediaPreview?
        private let originalWidthSeries: MediaPreview?
        private let knownTitlePages: [[MediaPreview]]?
        private let genericFirstPage: [MediaPreview]?
        private let numericRows: [Episode]
        private let numericHold: AsyncStream<Void>?
        private let numericTimesOut: Bool
        private let numericGate: HeldNumericEpisodeRead?
        init(acceptsAlias: Bool = false, acceptsReportedSpelling: Bool = false,
             artworkRows: [Episode] = [], artworkHold: AsyncStream<Void>? = nil,
             secondPageSeries: MediaPreview? = nil, originalWidthSeries: MediaPreview? = nil,
             supportsNumeric: Bool = false, numericRows: [Episode] = [],
             numericHold: AsyncStream<Void>? = nil, numericTimesOut: Bool = false,
             numericGate: HeldNumericEpisodeRead? = nil,
             knownTitlePages: [[MediaPreview]]? = nil, genericFirstPage: [MediaPreview]? = nil) {
            self.acceptsAlias = acceptsAlias
            self.acceptsReportedSpelling = acceptsReportedSpelling
            self.artworkRows = artworkRows
            self.artworkHold = artworkHold
            self.secondPageSeries = secondPageSeries
            self.originalWidthSeries = originalWidthSeries
            self.knownTitlePages = knownTitlePages
            self.genericFirstPage = genericFirstPage
            self.numericRows = numericRows
            self.numericHold = numericHold
            self.numericTimesOut = numericTimesOut
            self.numericGate = numericGate
            var capabilities = MetadataProviderCapabilities.conservative
            capabilities.acceptsLegacyNumericIdentifiers = supportsNumeric
            self.capabilities = capabilities
        }
        nonisolated let capabilities: MetadataProviderCapabilities
        nonisolated let supportsPersonCreditSearch = true
        func recorded() -> [Call] { calls }
        func personLookups() -> Int { personCalls }
        func episodeReads() -> [String] { requestedEpisodes }
        func replaceArtworkRows(with rows: [Episode]) { artworkRows = rows }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            requestedEpisodes.append("\(id)|\(type.rawValue)|\(season)")
            if let artworkHold {
                var iterator = artworkHold.makeAsyncIterator()
                _ = await iterator.next()
            }
            return artworkRows
        }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            try await search(query: query, type: type, page: page, year: nil, language: nil)
        }
        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
            calls.append(.init(title: query, type: type, year: year, page: page))
            if let originalWidthSeries, query == originalWidthSeries.title, type == .series, year == originalWidthSeries.year {
                let items = page == 1 ? (genericFirstPage ?? [originalWidthSeries]) : secondPageSeries.map { [$0] } ?? []
                return .init(items: items, page: page, totalPages: 2, totalResults: 2)
            }
            guard query == "Bleach TYBW" || (acceptsAlias && query == "Bleach Thousand-Year Blood War")
                    || (acceptsReportedSpelling && query == "bleach thousand year blood wars"),
                  type == .series, year == 2022 else { return empty(page) }
            if let knownTitlePages, knownTitlePages.indices.contains(page - 1) {
                return .init(items: knownTitlePages[page - 1], page: page, totalPages: knownTitlePages.count,
                             totalResults: knownTitlePages.reduce(0) { $0 + $1.count })
            }
            let items = page == 1 ? [SearchEpisodeQueryTests.wrongType, SearchEpisodeQueryTests.series] :
                [SearchEpisodeQueryTests.wrongType, secondPageSeries ?? SearchEpisodeQueryTests.other]
            return MetadataSearchResult(items: items, page: page, totalPages: 2, totalResults: 2)
        }
        func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            personCalls += 1
            return empty(page)
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
            requestedEpisodes.append("numeric|\(tmdbId)|\(season)")
            await numericGate?.wait()
            if let numericHold {
                var iterator = numericHold.makeAsyncIterator()
                _ = await iterator.next()
            }
            if numericTimesOut { throw URLError(.timedOut) }
            return numericRows
        }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0) }
    }

    private struct EpisodeDetailCatalog: DetailMetadataProviding {
        let series: MediaPreview
        let episodeExists: Bool
        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            MediaItem(id: series.id, type: series.type, title: series.title, year: series.year)
        }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] {
            (1...2).map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 4) }
        }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            if season == 1 {
                return [Episode(id: "opaque-saved", mediaId: series.id, seasonNumber: 1, episodeNumber: 4)]
            }
            guard season == 2 else { return [] }
            let neighbor = Episode(id: "opaque-neighbor", mediaId: series.id, seasonNumber: 2, episodeNumber: 3)
            let target = Episode(id: "opaque-catalog-target", mediaId: series.id, seasonNumber: 2, episodeNumber: 4)
            return episodeExists ? [neighbor, target] : [neighbor]
        }
        func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
        }
    }
}
