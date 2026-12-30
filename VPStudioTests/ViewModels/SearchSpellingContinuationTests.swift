import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Explore spelling continuation")
@MainActor
struct SearchSpellingContinuationTests {
    @Test func unbracketedYearSuggestionRequiresEvidenceAndKeepsTheOriginalSearch() async throws {
        let provider = BareReleaseSearchCatalog(first: .related)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Dune 2021")
        try await settle(model)
        let deadline = ContinuousClock.now + .seconds(2)
        while model.spellingSuggestion == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let suggestion = try #require(model.spellingSuggestion)
        #expect(suggestion == "Dune (2021)")
        #expect(model.canSubmitSpellingSuggestion(suggestion, generation: model.searchGeneration))
        #expect(model.queryDraft == "Dune 2021" && model.submittedQuery == "Dune 2021" && model.yearFilter == nil)
        #expect(model.results.map(\.id) == ["related"])
        #expect(await provider.recorded() == [.init(query: "Dune 2021", year: nil, page: 1),
                                              .init(query: "Dune", year: 2021, page: 1)])

        model.search(queryText: suggestion)
        try await settle(model)
        #expect(model.results.map(\.id) == ["release"])
        #expect(model.selectedType == .movie && model.yearFilter == nil)
        #expect(await provider.recorded().last == .init(query: "Dune", year: 2021, page: 1))
    }

    @Test(arguments: [BareReleaseSearchCatalog.First.literal, .laterLiteral, .unverifiedYear, .denied, .unrelated])
    func aLiteralNumberOrUnverifiedAlternativeNeverChangesTheSearch(_ first: BareReleaseSearchCatalog.First) async throws {
        let provider = BareReleaseSearchCatalog(first: first)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Dune 2021")
        try await settle(model)
        if first == .laterLiteral {
            #expect(await provider.recorded() == [.init(query: "Dune 2021", year: nil, page: 1)])
            model.loadMore()
            try await settle(model)
        }
        let expected: [BareReleaseSearchCatalog.Call] = switch first {
        case .literal: [.init(query: "Dune 2021", year: nil, page: 1)]
        case .laterLiteral: [.init(query: "Dune 2021", year: nil, page: 1), .init(query: "Dune 2021", year: nil, page: 2)]
        default: [.init(query: "Dune 2021", year: nil, page: 1), .init(query: "Dune", year: 2021, page: 1)]
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await provider.recorded().count < expected.count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(await provider.recorded() == expected)
        #expect(model.spellingSuggestion == nil && model.submittedQuery == "Dune 2021")
        if first == .literal || first == .laterLiteral { #expect(model.results.contains { $0.id == "literal" }) }
    }

    @Test func releaseYearAlternativeDoesNotOverrideTheActiveYearFilter() async throws {
        let provider = BareReleaseSearchCatalog(first: .related)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.yearFilter = 1984
        model.search(queryText: "Dune 2021")
        try await settle(model)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await provider.recorded() == [.init(query: "Dune 2021", year: 1984, page: 1)])
        #expect(model.spellingSuggestion == nil && model.yearFilter == 1984)
    }

    #if canImport(UIKit)
    @Test(arguments: [false, true])
    func verifiedReleaseActionShowsTheYearAtBothTextSizes(largest: Bool) async throws {
        let provider = BareReleaseSearchCatalog(first: .related)
        let model = SearchViewModel(metadataService: provider)
        model.selectedType = .movie
        model.search(queryText: "Dune 2021")
        let deadline = ContinuousClock.now + .seconds(2)
        while model.spellingSuggestion == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let suggestion = try #require(model.spellingSuggestion)
        let content = SearchSpellingSuggestionButton(suggestion: suggestion) {
            Issue.record("Rendering does not submit a search")
        }
        .padding(16).frame(width: largest ? 422 : 600, alignment: .leading)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        .background(VPColor.abyss)
        let rendered = try #require(ImageRenderer(content: content).uiImage)
        #expect(rendered.cgImage?.width == (largest ? 422 : 600))
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_YEAR_RENDER"] {
            try #require(rendered.pngData()).write(to: URL(fileURLWithPath: root)
                .appendingPathComponent("verified-release-\(largest ? "largest" : "standard").png"))
        }
    }
    #endif

    @Test func alternateSpellingKeepsItsProviderAndExplicitYearThroughEmptyPages() async throws {
        let catalog = SpellingCursorCatalog(matchPage: 3, latePage: true)
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "The-Fabelmans (2022)")
        try await settle(model)

        #expect(model.results.map(\.id) == ["movie-fabelmans-2022", "movie-fabelmans-extra"])
        #expect(model.exactTitleSpotlight?.id == "movie-fabelmans-2022")
        #expect(model.currentPage == 3 && model.hasMore)
        #expect(model.queryDraft == "The-Fabelmans (2022)" && model.matchedTitleQuery == "the fabelmans")
        #expect(model.yearFilter == nil && model.selectedType == .movie)
        #expect(model.error == nil)

        model.loadMore()
        try await settle(model)
        #expect(model.results.last?.id == "movie-fabelmans-later")
        #expect(model.currentPage == 4 && !model.hasMore)
        let calls = await catalog.recorded()
        #expect(calls.map(\.query) == ["The-Fabelmans", "the fabelmans", "the fabelman",
                                        "the fabelmans", "the fabelmans", "the fabelmans"])
        #expect(calls.map(\.page) == [1, 1, 1, 2, 3, 4])
        #expect(calls.map(\.source) == [nil, nil, nil, .imdbFallback, .imdbFallback, .imdbFallback])
        #expect(calls.allSatisfy { $0.type == .movie && $0.year == 2022 })
    }

    @Test(arguments: [false, true], [SpellingCursorCatalog.Competition.related, .relatedOnBoth])
    func filteredTitleKeepsTheCursorThatProvedTheTitleRatherThanRelatedRows(
        typedYear: Bool, competition: SpellingCursorCatalog.Competition
    ) async throws {
        let catalog = SpellingCursorCatalog(matchPage: 2, competition: competition)
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.selectedType = .movie
        if !typedYear { model.yearRangePreset = .twenties }
        let query = typedYear ? "The-Fabelmans (2022)" : "The-Fabelmans"
        model.search(queryText: query)
        try await settle(model)
        try #require(model.matchedTitleQuery == "the fabelmans")
        if competition == .relatedOnBoth {
            #expect(model.results.map(\.id) == ["eligible-on-proven-cursor"])
            #expect(model.hasMore && model.currentPage == 1)
            model.loadMore()
            try await settle(model)
            #expect(model.results.first?.id == "eligible-on-proven-cursor")
        }
        #expect(model.results.contains { $0.id == "movie-fabelmans-2022" })
        #expect(!model.results.contains { $0.id == "literal-related" || $0.year == 1990 })
        #expect(model.currentPage == 2 && !model.hasMore && model.error == nil)
        #expect(model.queryDraft == query && model.submittedQuery == query && model.yearFilter == nil)
        let calls = await catalog.recorded()
        #expect(calls.map(\.query) == ["The-Fabelmans", "the fabelmans", "the fabelman", "the fabelmans"])
        #expect(calls.map(\.page) == [1, 1, 1, 2])
        #expect(calls.map(\.source) == [nil, nil, nil, .imdbFallback])
        #expect(calls.allSatisfy { $0.type == .movie && $0.year == (typedYear ? 2022 : nil) })
    }

    @Test(arguments: [false, true])
    func aSameNameInTheWrongMediaTypeDoesNotChooseTheAlternateCursor(hasLeadingPhrase: Bool) async throws {
        let catalog = SpellingCursorCatalog(matchPage: 2, competition: .wrongType,
                                          hasLiteralLeadingPhrase: hasLeadingPhrase)
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.selectedType = .movie
        model.yearRangePreset = .twenties
        model.search(queryText: "The-Fabelmans")
        try await settle(model)
        #expect(model.results.map(\.id) == ["literal-related"])
        #expect(model.matchedTitleQuery == "The-Fabelmans" && !model.hasMore)
        #expect(await catalog.recorded().map(\.page) == [1, 1, 1])
    }

    @Test func spellingRecoveryCanRunOnceTheMatchingCursorIsExhausted() async throws {
        let catalog = SpellingCursorCatalog(matchPage: 2, competition: .relatedWithoutEligibleMatch)
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "The-Fabelmans (2022)")
        try await settle(model)
        #expect(model.matchedTitleQuery == "the fabelmans" && model.hasMore)
        #expect(await catalog.recorded().map(\.query) == ["The-Fabelmans", "the fabelmans", "the fabelman"])

        model.loadMore()
        try await settle(model)
        let deadline = ContinuousClock.now + .seconds(2)
        while await catalog.recorded().count < 5 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let calls = await catalog.recorded()
        #expect(calls.map(\.query) == ["The-Fabelmans", "the fabelmans", "the fabelman", "the fabelmans", "fabelm"])
        let continued = try #require(calls.dropFirst(3).first)
        #expect(continued.page == 2 && continued.source == .imdbFallback)
        #expect(!model.hasMore && model.results.map(\.id) == ["eligible-on-proven-cursor"])
    }

    @Test func emptyAlternatePagesReachTheBoundAndOfferContinuationWithoutAYearFilter() async throws {
        let catalog = SpellingCursorCatalog(matchPage: 4, returnsIneligibleRows: false)
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.search(queryText: "The-Fabelmans")
        try await settle(model)
        #expect(model.results.isEmpty && model.error == nil && model.hasMore)
        #expect(model.currentPage == 3 && model.needsExplicitPageContinuation)
        #expect(await catalog.recorded().map(\.page) == [1, 1, 1, 2, 3])

        model.loadMore()
        try await settle(model)
        #expect(model.results.map(\.id) == ["movie-fabelmans-2022", "movie-fabelmans-extra"])
        #expect(model.currentPage == 4 && !model.hasMore)
        #expect(await catalog.recorded().last?.source == .imdbFallback)
    }

    @Test func allSpellingsExhaustedDoNotInventAnotherPage() async throws {
        let catalog = SpellingCursorCatalog(matchPage: nil, returnsIneligibleRows: false)
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.search(queryText: "The-Fabelmans")
        try await settle(model)
        #expect(model.results.isEmpty && model.error == nil && !model.hasMore)
        #expect(model.currentPage == 1 && !model.needsExplicitPageContinuation)
        #expect(model.matchedTitleQuery == "The-Fabelmans")
        // Exhaustion starts one separate spelling-suggestion probe. It does
        // not change the accepted query or advance the pagination cursor.
        let deadline = ContinuousClock.now + .seconds(5)
        while await catalog.recorded().count < 4 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let calls = await catalog.recorded()
        #expect(calls.map(\.query) == ["The-Fabelmans", "the fabelmans", "the fabelman", "fabelm"])
        #expect(calls.allSatisfy { $0.page == 1 && $0.source == nil })
    }

    @Test func anAuthenticationDenialDoesNotFallBackToTheRetainedCursor() async throws {
        let catalog = SpellingCursorCatalog(matchPage: 3, denyFinalSpelling: true)
        await #expect(throws: YAWFCatalogError.accessDenied) {
            try await TitleSearchQueryPolicy.search(service: catalog, query: "The-Fabelmans (2022)",
                type: .movie, page: 1, year: nil, language: nil)
        }
        #expect(await catalog.recorded().map(\.page) == [1, 1, 1])
    }

    private func settle(_ model: SearchViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while (model.isSearching || model.isLoadingMore) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isSearching && !model.isLoadingMore)
    }
}

actor BareReleaseSearchCatalog: MetadataProvider {
    enum First: Sendable { case literal, laterLiteral, related, unverifiedYear, denied, unrelated }
    struct Call: Equatable, Sendable {
        let query: String
        let year: Int?
        let page: Int
    }

    let first: First
    private var calls: [Call] = []

    init(first: First) { self.first = first }
    func recorded() -> [Call] { calls }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        calls.append(.init(query: query, year: year, page: page))
        if query == "Dune 2021" {
            let isLiteral = first == .literal || (page > 1 && first == .laterLiteral)
            let row = MediaPreview(id: isLiteral ? "literal" : "related", type: .movie,
                title: isLiteral ? "Dune 2021" : "Dune: A Retrospective", year: 2022)
            return .init(items: [row], page: page, totalPages: first == .laterLiteral ? 2 : 1, totalResults: 1)
        }
        guard query == "Dune", year == 2021 else { return empty(page) }
        if first == .denied { throw YAWFCatalogError.accessDenied }
        let wrong = MediaPreview(id: "wrong-release", type: .movie, title: "Dune", year: 1984)
        let candidate = MediaPreview(id: "release", type: .movie, title: first == .unrelated ? "Dune: Another Story" : "Dune",
            year: first == .unverifiedYear ? nil : 2021)
        return .init(items: [wrong, candidate], page: 1, totalPages: 1, totalResults: 2)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
    private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
}

actor SpellingCursorCatalog: MetadataProvider {
    enum Competition: Sendable {
        case none, related, relatedOnBoth, wrongType, relatedWithoutEligibleMatch
    }

    struct Call: Sendable {
        let query: String
        let type: MediaType?
        let page: Int
        let year: Int?
        let source: MetadataTitleSearchSource?
    }

    private var calls: [Call] = []
    private let matchPage: Int?
    private let latePage: Bool
    private let returnsIneligibleRows: Bool
    private let denyFinalSpelling: Bool
    private let competition: Competition
    private let hasLiteralLeadingPhrase: Bool

    init(matchPage: Int?, latePage: Bool = false, returnsIneligibleRows: Bool = true, denyFinalSpelling: Bool = false,
         competition: Competition = .none, hasLiteralLeadingPhrase: Bool = true) {
        self.matchPage = matchPage
        self.latePage = latePage
        self.returnsIneligibleRows = returnsIneligibleRows
        self.denyFinalSpelling = denyFinalSpelling
        self.competition = competition
        self.hasLiteralLeadingPhrase = hasLiteralLeadingPhrase
    }

    func recorded() -> [Call] { calls }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        calls.append(.init(query: query, type: type, page: page, year: year, source: nil))
        if denyFinalSpelling && query == "the fabelman" { throw YAWFCatalogError.accessDenied }
        return response(query: query, page: page)
    }

    func continueTitleSearch(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                             source: MetadataTitleSearchSource) async throws -> MetadataSearchResult {
        calls.append(.init(query: query, type: type, page: page, year: year, source: source))
        guard source == .imdbFallback else { return empty(page) }
        return response(query: query, page: page)
    }

    private func response(query: String, page: Int) -> MetadataSearchResult {
        if competition != .none, query == "The-Fabelmans", page == 1 {
            let title = hasLiteralLeadingPhrase ? "The Fabelmans: Archives" : "Family Archives"
            return .init(items: [preview("literal-related", title, 2022)],
                         page: 1, totalPages: 1, totalResults: 1, titleSearchSource: .catalog)
        }
        guard query == "the fabelmans", let matchPage else { return empty(page) }
        var items: [MediaPreview]
        if page == matchPage, competition != .relatedWithoutEligibleMatch {
            items = [preview("movie-fabelmans-2022", "The Fabelmans", 2022),
                     preview("movie-fabelmans-extra", "The Fabelmans: Behind the Scenes", 2022)]
        } else if latePage && page == matchPage + 1 {
            items = [preview("movie-fabelmans-later", "The Fabelmans: Interviews", 2022)]
        } else if returnsIneligibleRows {
            if competition == .wrongType {
                items = [.init(id: "series-fabelmans", type: .series, title: "The Fabelmans", year: 1990)]
            } else {
                items = [preview("movie-fabelmans-other-\(page)", "The Fabelmans", 1990)]
            }
            if page == 1, competition == .relatedOnBoth || competition == .relatedWithoutEligibleMatch {
                items.append(preview("eligible-on-proven-cursor", "The Fabelmans: Making Of", 2022))
            }
        } else {
            items = []
        }
        return .init(items: items, page: page, totalPages: matchPage + (latePage ? 1 : 0),
                     totalResults: matchPage + 2, titleSearchSource: .imdbFallback)
    }

    private func preview(_ id: String, _ title: String, _ year: Int) -> MediaPreview {
        MediaPreview(id: id, type: .movie, title: title, year: year,
                     posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
    private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
}
