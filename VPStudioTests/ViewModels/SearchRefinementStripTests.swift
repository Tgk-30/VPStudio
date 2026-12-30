import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Search refinement strip")
struct SearchRefinementStripTests {
    @Test func removeYearWithoutLosingTheEpisodeQueryOrTitleLanguage() async throws {
        let catalog = RefinementFixtureCatalog()
        let model = SearchViewModel(metadataService: catalog)
        model.selectedType = .series
        model.applyFilterDraft(.init(sortOption: .titleAsc, selectedYear: 2022, selectedLanguages: ["fr-FR"]))
        let query = "Bleach Thousand Year Blood Wars S02E04"
        model.search(queryText: query)
        try await settle(model)
        #expect(model.visibleRefinements == [.sort(.titleAsc), .titleLanguage(["fr-FR"]), .year(2022)])
        let calls = await catalog.titleReads.count

        model.removeRefinement(.year(2022), generation: model.searchGeneration)
        try await settle(model)

        #expect(model.submittedQuery == query && model.queryDraft == query && model.selectedType == .series)
        #expect(model.results.map(\.id) == ["series-omdb-tt14986406"])
        #expect(model.visibleRefinements == [.sort(.titleAsc), .titleLanguage(["fr-FR"])])
        let reads = await catalog.titleReads
        #expect(reads.count == calls + 1)
        // The filter is gone, but this verified sequel still needs its own
        // release year at the catalog boundary, not the original series.
        #expect(reads.last?.year == 2022 && reads.last?.language == "fr-FR" && reads.last?.type == .series)
    }

    @Test func resettingOrderUsesTheSameReleaseFeedDefault() async throws {
        let catalog = RefinementFixtureCatalog()
        let model = SearchViewModel(metadataService: catalog)
        let releases = try #require(ExploreGenreCatalog.cards.first { $0.isNewReleases })
        model.selectMoodCard(releases)
        try await settle(model)
        #expect(model.visibleRefinements.isEmpty)
        model.applyFilterDraft(.init(sortOption: .popularityDesc, selectedYearRangePreset: .twenties,
                                     selectedOriginalLanguage: "ja", selectedMinimumRating: 7.5))
        try await settle(model)
        #expect(model.visibleRefinements == [.sort(.popularityDesc), .originalLanguage("ja"),
                                            .yearRange(.twenties), .rating(7.5)])
        model.removeRefinement(.sort(.popularityDesc), generation: model.searchGeneration)
        try await settle(model)
        let filters = try #require(await catalog.discoveryReads.last)
        #expect(model.activeMoodCard?.id == releases.id && filters.sortBy == .releaseDateDesc)
        #expect(filters.originalLanguage == "ja" && filters.minRating == 7.5)
        #expect(model.visibleRefinements == [.originalLanguage("ja"), .yearRange(.twenties), .rating(7.5)])
    }

    @Test func removingOneBrowseRefinementChangesOnlyThatProviderArgument() async throws {
        let catalog = RefinementFixtureCatalog()
        let model = SearchViewModel(metadataService: catalog)
        let releases = try #require(ExploreGenreCatalog.cards.first { $0.isNewReleases })
        model.selectMoodCard(releases)
        try await settle(model)
        model.applyFilterDraft(.init(sortOption: .titleAsc, selectedLanguages: ["fr-FR"],
                                     selectedOriginalLanguage: "ja", selectedMinimumRating: 7))
        try await settle(model)
        let count = await catalog.discoveryReads.count
        model.removeRefinement(.rating(7), generation: model.searchGeneration)
        try await settle(model)
        let reads = await catalog.discoveryReads
        let filters = try #require(reads.last)
        #expect(reads.count == count + 1 && filters.minRating == nil)
        #expect(filters.sortBy == .titleAsc && filters.originalLanguage == "ja" && filters.language == "fr-FR")
        #expect(model.visibleRefinements == [.sort(.titleAsc), .titleLanguage(["fr-FR"]), .originalLanguage("ja")])
        model.removeRefinement(.originalLanguage("ja"), generation: model.searchGeneration)
        try await settle(model)
        let afterLanguage = try #require(await catalog.discoveryReads.last)
        #expect(afterLanguage.originalLanguage == nil && afterLanguage.language == "fr-FR")
    }

    @Test func staleGenerationAndOldValueCannotRemoveTheCurrentFilter() {
        let model = SearchViewModel(metadataService: RefinementFixtureCatalog())
        model.applyYearFilter(2024)
        let generation = model.searchGeneration
        model.removeRefinement(.year(2023), generation: generation)
        model.removeRefinement(.year(2024), generation: generation - 1)
        #expect(model.visibleRefinements == [.year(2024)])
        model.removeRefinement(.year(2024), generation: generation)
        #expect(model.visibleRefinements.isEmpty)
    }

    @Test func unsupportedOrNonExecutingFiltersDoNotAppearAsActive() {
        let model = SearchViewModel()
        model.yearFilter = 2022
        model.minimumRating = 8
        model.sortOption = .releaseDateDesc
        #expect(model.visibleRefinements.isEmpty)
        let idle = SearchViewModel(metadataService: RefinementFixtureCatalog())
        idle.minimumRating = 7
        #expect(idle.visibleRefinements.isEmpty)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func narrowStripLeavesRoomForResultsWhileThePanelWrapsLongLabels(size: DynamicTypeSize) throws {
        let values: [SearchActiveRefinement] = [
            .genre(.init(id: 18, name: "International crime documentaries")),
            .originalLanguage("ja"), .titleLanguage(["fr-FR"]), .yearRange(.twenties), .rating(7.5),
        ]
        #expect(Set(values.map(\.id)).count == values.count)
        #expect(values[1].removalLabel.contains("Original") && values[2].label == "Titles: French")
        func capture<V: View>(_ content: V, width: CGFloat, name: String) throws -> CGSize {
            let stage = content.frame(width: width, alignment: .leading)
                .padding(16)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: stage)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_REFINEMENT_RENDER"] {
                let suffix = size.isAccessibilitySize ? "largest" : "standard"
                let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(suffix).png")
                try #require(image.pngData()).write(to: url)
            }
            return image.size
        }
        let strip = SearchRefinementStrip(refinements: values, onRemove: { _ in }, onClear: {}) { EmptyView() }
        let chips = SearchRefinementChips(refinements: values, onRemove: { _ in }, onClear: {}) { EmptyView() }
        let narrow = try capture(strip, width: 360, name: "narrow")
        let panel = try capture(chips, width: 360, name: "panel")
        #expect(narrow.width == 392 && narrow.height <= 128)
        #expect(panel.width == 392 && panel.height > 2 * narrow.height)
        let wide = SearchRefinementStrip(refinements: [.year(2022), .titleLanguage(["fr-FR"])],
                                         onRemove: { _ in }, onClear: {}) { EmptyView() }
        let wideSize = try capture(wide, width: 840, name: "wide")
        #expect(wideSize.width == 872 && wideSize.height <= 128)
    }

    private func settle(_ model: SearchViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while model.isSearching, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isSearching)
        #expect(model.error == nil)
    }
}

private actor RefinementFixtureCatalog: MetadataProvider {
    struct TitleRead: Sendable { let type: MediaType?; let year: Int?; let language: String? }
    private(set) var titleReads: [TitleRead] = []
    private(set) var discoveryReads: [DiscoverFilters] = []
    nonisolated var capabilities: MetadataProviderCapabilities {
        var result = MetadataProviderCapabilities.conservative
        result.supportsYearFiltering = true
        result.supportsOriginalLanguageFiltering = true
        result.supportsGenreFiltering = true
        result.supportsReleaseDateRangeFiltering = true
        result.discoverySemantics = .live
        return result
    }

    private static let row = MediaPreview(id: "series-omdb-tt14986406", type: .series,
        title: "Bleach: Thousand-Year Blood War", year: 2022, posterPath: nil, backdropPath: nil,
        imdbRating: 8.6, tmdbId: nil)
    private static let result = MetadataSearchResult(items: [row], page: 1, totalPages: 1, totalResults: 1)
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.result }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        titleReads.append(.init(type: type, year: year, language: language))
        return Self.result
    }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        discoveryReads.append(filters)
        return Self.result
    }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        .init(id: id, type: type, title: Self.row.title, year: Self.row.year)
    }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { Self.result }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { Self.result }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}
