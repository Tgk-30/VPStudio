import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Bare season search", .serialized)
struct SearchBareSeasonTests {
    @Test func aVerifiedSeriesSuggestsItsSeasonWithoutReplacingTheLiteralSearch() async throws {
        let provider = BareSeasonCatalog(mode: .single, holdsProbe: true)
        defer { Task { await provider.releaseProbe() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: "Harbor Lights Season 2")
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await provider.isHoldingProbe), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await provider.isHoldingProbe, "Exact series lookup did not start")
        #expect(!model.isSearching && model.spellingSuggestion == nil)
        #expect(model.submittedQuery == "Harbor Lights Season 2" && model.results.map(\.id) == ["related"])

        await provider.releaseProbe()
        try await waitUntil { model.spellingSuggestion != nil }
        let suggestion = try #require(model.spellingSuggestion)
        #expect(suggestion == "Harbor Lights (2022) · Season 2")
        #expect(model.canSubmitSpellingSuggestion(suggestion, generation: model.searchGeneration))
        #expect(await provider.calls == [.init("Harbor Lights Season 2"), .init("Harbor Lights", type: .series)])
        #expect(model.results.map(\.id) == ["related"])

        model.search(queryText: suggestion)
        try await waitUntil { !model.isSearching && model.results.map(\.id) == ["series-harbor"] }
        let row = try #require(model.results.first)
        let route = try #require(model.seasonGuideDestination(for: row, committedQuery: suggestion,
            generation: model.searchGeneration))
        #expect(route.id == row.id && route.seasonNumber == 2 && route.episodeNumber == nil && route.episodeId == nil)
        #expect(model.selectedType == nil && model.yearFilter == nil)
        #expect(await provider.calls.last == .init("Harbor Lights", type: .series, year: 2022))
    }

    @Test func aLiteralFilmWinsEvenOnALaterPage() async throws {
        let provider = BareSeasonCatalog(mode: .literalFilm)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: "Open Season 2")
        try await waitUntil { !model.isSearching && model.currentPage == 1 && model.hasMore }
        #expect(await provider.calls == [.init("Open Season 2")])
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        #expect(model.results.contains { $0.id == "movie-open-season-2" })
        #expect(model.spellingSuggestion == nil)
        #expect(await provider.calls == [.init("Open Season 2"), .init("Open Season 2", page: 2)])
    }

    @Test(arguments: [BareSeasonCatalog.Mode.competing, .incomplete])
    func anAmbiguousSeriesLookupDoesNotGuessARoute(_ mode: BareSeasonCatalog.Mode) async throws {
        let provider = BareSeasonCatalog(mode: mode)
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "Harbor Lights Season 2")
        try await waitUntil { await provider.calls.count == 2 }
        // Let the optional read publish, if it thinks the route was verified.
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.spellingSuggestion == nil && model.results.map(\.id) == ["related"])
    }

    @Test(arguments: ["Harbor Lights 2022 · Season 2", "Harbor Lights · Season 2 2022"])
    func aVerifiedYearCorrectionStillOpensTheRequestedSeason(_ query: String) async throws {
        let provider = BareSeasonCatalog(mode: .single)
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: query)
        try await waitUntil { await provider.finishedProbe && !model.isSearching }
        #expect(model.submittedQuery == query && model.results.map(\.id) == ["related"])
        try await waitUntil { model.spellingSuggestion != nil }
        let suggestion = try #require(model.spellingSuggestion)
        #expect(suggestion == "Harbor Lights (2022) · Season 2")
        #expect(model.canSubmitSpellingSuggestion(suggestion, generation: model.searchGeneration))
        model.search(queryText: suggestion)
        try await waitUntil { !model.isSearching && model.results.map(\.id) == ["series-harbor"] }
        let row = try #require(model.results.first)
        let route = try #require(model.seasonGuideDestination(for: row, committedQuery: suggestion,
            generation: model.searchGeneration))
        #expect(route.seasonNumber == 2 && route.episodeNumber == nil && route.requestsExactGuideSeason)
        #expect(await provider.calls.filter { $0.query == "Harbor Lights" } == Array(repeating:
            .init("Harbor Lights", type: .series, year: 2022), count: 2))
    }

    @Test(arguments: [false, true])
    func aSpellingCorrectionDoesNotDiscardAnExplicitSeasonBesideRelatedResults(dated: Bool) async throws {
        let provider = BareSeasonCatalog(mode: .single)
        let model = SearchViewModel(metadataService: provider)
        let year = dated ? " (2022)" : ""
        let query = "Harbor Lightkepeers\(year) · Season 3"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching && model.results.map(\.id) == ["related"] }
        try await waitUntil { model.spellingSuggestion != nil }
        let suggestion = try #require(model.spellingSuggestion)
        #expect(suggestion == "Harbor Lightkeepers\(year) · Season 3")
        #expect(model.submittedQuery == query && model.results.map(\.id) == ["related"])
        model.search(queryText: suggestion)
        try await waitUntil { !model.isSearching && model.results.map(\.id) == ["series-lightkeepers"] }
        let row = try #require(model.results.first)
        let route = try #require(model.seasonGuideDestination(for: row, committedQuery: suggestion,
            generation: model.searchGeneration))
        #expect(route.seasonNumber == 3 && route.episodeNumber == nil)
        let calls = await provider.calls
        #expect(calls == [
            .init("Harbor Lightkepeers", type: .series, year: dated ? 2022 : nil),
            .init("harbor lightkepeer", type: .series, year: dated ? 2022 : nil),
            .init("lightk", type: .series, year: dated ? 2022 : nil),
            .init("Harbor Lightkeepers", type: .series, year: dated ? 2022 : nil)
        ])
    }

    @Test(arguments: [BareSeasonCatalog.Mode.sameYear, .incomplete])
    func aYearCorrectionDoesNotSuggestAnUnverifiedSeason(_ mode: BareSeasonCatalog.Mode) async throws {
        let provider = BareSeasonCatalog(mode: mode)
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "Harbor Lights 2022 · Season 2")
        try await waitUntil { await provider.finishedProbe && !model.isSearching }
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.spellingSuggestion == nil && model.results.map(\.id) == ["related"])
        #expect(await provider.calls.filter { $0.query == "Harbor Lights" } == [.init("Harbor Lights", type: .series, year: 2022)])
    }

    @Test func anIMDbSeasonLinkKeepsItsGuideWhenReopenedFromRecentSearches() throws {
        let query = "https://www.imdb.com/title/tt14986406/?ref_=listing (2022) · Season 2"
        let intent = TitleSearchQueryPolicy.intent(for: query)
        #expect(intent.year == 2022 && intent.requestedSeason == 2 && intent.episode == nil)
        let recent = try #require(TitleSearchQueryPolicy.recentSearchText(for: query))
        #expect(recent == "tt14986406 (2022) · Season 2")
        let sequel = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series, title: "Bleach: Thousand-Year Blood War", year: 2022)
        let original = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
        #expect(TitleSearchQueryPolicy.seasonDestination(for: sequel, query: recent)?.seasonNumber == 2)
        #expect(TitleSearchQueryPolicy.seasonDestination(for: original, query: recent) == nil)
        for unverified in [
            "https://imdb.com.example.org/title/tt14986406/ · Season 2",
            "https://www.imdb.com/name/tt14986406/ · Season 2",
            "https://user@www.imdb.com/title/tt14986406/ · Season 2",
        ] {
            #expect(TitleSearchQueryPolicy.intent(for: unverified).requestedSeason == nil)
            #expect(TitleSearchQueryPolicy.recentSearchText(for: unverified) == nil)
        }
    }

    @Test func aLateSeasonSuggestionCannotReplaceNewTyping() async throws {
        let provider = BareSeasonCatalog(mode: .single, holdsProbe: true)
        defer { Task { await provider.releaseProbe() } }
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "Harbor Lights Season 2")
        try await waitUntil { await provider.isHoldingProbe }
        model.queryDraft = "Something else"
        await provider.releaseProbe()
        try await waitUntil { await provider.finishedProbe }
        await Task.yield()
        #expect(model.spellingSuggestion == nil && model.queryDraft == "Something else")
    }

    @Test func theOptionalParseDoesNotGuessPastAConflictingYearOrCoordinate() throws {
        func suggestion(_ text: String) -> TitleSearchQueryPolicy.Intent? {
            TitleSearchQueryPolicy.bareSeasonSuggestion(for: TitleSearchQueryPolicy.intent(for: text))
        }
        let probe = try #require(suggestion("Harbor Lights (2022) Season 2"))
        #expect(probe.title == "Harbor Lights" && probe.year == 2022 && probe.requestedSeason == 2)
        for query in ["Harbor Lights (2022) Season 2 (2011)", "Harbor Lights Season 2 Season 3",
                      "Harbor Lights S02E04 Season 3", "Harbor Lights Season 2–3",
                      "Harbor Lights · Season 2", "Season 2"] {
            #expect(suggestion(query) == nil, "Unexpected alternate for \(query)")
        }
        let movie = Fixtures.mediaPreview(id: "movie", title: "Harbor Lights", year: 2022)
        let remake = Fixtures.mediaPreview(id: "remake", type: .series, title: "Harbor Lights", year: 2011)
        #expect(TitleSearchQueryPolicy.verifiedBareSeasonSuggestion(for: probe, in: [movie, remake]) == nil)
    }

    #if canImport(UIKit)
    @Test(arguments: [false, true], [false, true])
    func theRealSeasonSuggestionFitsAtBothTextSizes(largest: Bool, yearCorrection: Bool) async throws {
        let model = SearchViewModel(metadataService: BareSeasonCatalog(mode: .single))
        model.search(queryText: yearCorrection ? "Harbor Lights 2022 · Season 2" : "Harbor Lights Season 2")
        try await waitUntil { model.spellingSuggestion != nil }
        let suggestion = try #require(model.spellingSuggestion)
        let width = largest ? 422.0 : 600.0
        let view = SearchSpellingSuggestionButton(suggestion: suggestion) { Issue.record("Render is not input") }
            .padding(16).frame(width: width, alignment: .leading)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
            .background(VPColor.abyss)
        let image = try #require(ImageRenderer(content: view).uiImage)
        #expect(image.cgImage?.width == Int(width))
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_SEASON_RENDER"] {
            let prefix = yearCorrection ? "year-season" : "season"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: root)
                .appendingPathComponent("\(prefix)-\(largest ? "largest" : "standard").png"))
        }
    }
    #endif

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition())
    }
}

actor BareSeasonCatalog: MetadataProvider {
    enum Mode: Sendable { case single, literalFilm, competing, sameYear, incomplete }
    struct Call: Equatable {
        let query: String
        let type: MediaType?
        let year: Int?
        let page: Int
        init(_ query: String, type: MediaType? = nil, year: Int? = nil, page: Int = 1) {
            self.query = query; self.type = type; self.year = year; self.page = page
        }
    }

    let mode: Mode
    let holdsProbe: Bool
    private var probe: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var calls: [Call] = []
    private(set) var finishedProbe = false
    var isHoldingProbe: Bool { probe != nil }

    init(mode: Mode, holdsProbe: Bool = false) {
        self.mode = mode; self.holdsProbe = holdsProbe
    }

    func releaseProbe() { released = true; probe?.resume(); probe = nil }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        calls.append(.init(query, type: type, year: year, page: page))
        let related = Fixtures.mediaPreview(id: "related", type: .series, title: "Beyond Harbor Lights", year: 2022)
        if query == "Open Season 2", mode == .literalFilm {
            let literal = Fixtures.mediaPreview(id: "movie-open-season-2", title: "Open Season 2", year: 2008)
            return .init(items: [page == 1 ? related : literal], page: page, totalPages: 2, totalResults: 2)
        }
        if ["Harbor Lights Season 2", "Harbor Lights 2022", "Harbor Lights · Season 2 2022",
            "Harbor Lightkepeers"].contains(query) {
            return .init(items: [related], page: page, totalPages: 1, totalResults: 1)
        }
        if (query == "lightk" || query == "Harbor Lightkeepers"), type == .series {
            let series = Fixtures.mediaPreview(id: "series-lightkeepers", type: .series, title: "Harbor Lightkeepers", year: 2022)
            return .init(items: [series], page: page, totalPages: 1, totalResults: 1)
        }
        if query == "Harbor Lights", type == .series {
            if holdsProbe, year == nil, !released { await withCheckedContinuation { probe = $0 } }
            finishedProbe = true
            let match = Fixtures.mediaPreview(id: "series-harbor", type: .series, title: "Harbor Lights", year: 2022)
            let other = Fixtures.mediaPreview(id: "series-revival", type: .series, title: "Harbor Lights",
                year: mode == .sameYear ? 2022 : 2011)
            return .init(items: mode == .competing || mode == .sameYear ? [match, other] : [match], page: page,
                         totalPages: mode == .incomplete ? 2 : 1, totalResults: mode == .single ? 1 : 2)
        }
        return .init(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        .init(items: [], page: page, totalPages: 1, totalResults: 0)
    }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        .init(items: [], page: page, totalPages: 1, totalResults: 0)
    }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        .init(items: [], page: filters.page, totalPages: 1, totalResults: 0)
    }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
}
