import Foundation
import Testing
@testable import VPStudio

@Suite("Browsing presentation and page continuity")
struct BrowsingPresentationTests {
    @Test func continueWatchingUsesARealLandscapeFrameWithoutChangingPosterCards() {
        #expect(MediaCardPresentation.poster.width == 170)
        #expect(MediaCardPresentation.poster.height == 255)
        #expect(abs(MediaCardPresentation.continueWatching.width / MediaCardPresentation.continueWatching.height - 16.0 / 9.0) < 0.0001)
        #expect(MediaCardPresentation.poster.maximumPixelSize == 512)
        #expect(MediaCardPresentation.continueWatching.maximumPixelSize == 768)
        for value: Double in [.nan, .infinity, -1, 2] {
            let progress = MediaCardPresentation.clampedProgress(value)
            #expect(progress.isFinite && progress >= 0 && progress <= 1)
        }
    }

    @Test func ascendingPopularityDoesNotFlipEarlierPagesOnEveryAppend() {
        let first = (1...3).map { Fixtures.mediaPreview(id: "item-\($0)") }
        let second = (4...6).map { Fixtures.mediaPreview(id: "item-\($0)") }
        let third = (7...9).map { Fixtures.mediaPreview(id: "item-\($0)") }
        var presented = MetadataSearchResultSortPolicy.sort(first, by: .popularityAsc)
        presented = MetadataSearchResultSortPolicy.appendingPage(second, to: presented, by: .popularityAsc)
        presented = MetadataSearchResultSortPolicy.appendingPage(third, to: presented, by: .popularityAsc)
        #expect(presented.map(\.id) == (1...9).reversed().map { "item-\($0)" })
        let descending = MetadataSearchResultSortPolicy.appendingPage(second, to: first, by: .popularityDesc)
        #expect(descending.map(\.id) == (1...6).map { "item-\($0)" })
    }

    @Test func pageMergeRetainsGlobalRatingAndTitleSortContracts() {
        var first = Fixtures.mediaPreview(id: "a")
        first.title = "Zebra"
        first.imdbRating = 7
        var next = Fixtures.mediaPreview(id: "b")
        next.title = "Alpha"
        next.imdbRating = 9
        #expect(MetadataSearchResultSortPolicy.appendingPage([next], to: [first], by: .ratingDesc).map(\.id) == ["b", "a"])
        #expect(MetadataSearchResultSortPolicy.appendingPage([next], to: [first], by: .titleAsc).map(\.id) == ["b", "a"])
    }

    @Test func deepTitlePagesKeepGlobalOrderAndStableUnicodeTies() {
        let existing = [
            Fixtures.mediaPreview(id: "accent", title: "Éclair"),
            Fixtures.mediaPreview(id: "late", title: "Zulu"),
        ]
        let incoming = [
            Fixtures.mediaPreview(id: "equal", title: "  ECLAIR  "),
            Fixtures.mediaPreview(id: "earliest", title: "Alpha"),
            Fixtures.mediaPreview(id: "equal-later", title: "eclair"),
        ]
        let sorted = MetadataSearchResultSortPolicy.appendingPage(incoming, to: existing, by: .titleAsc)
        #expect(sorted.map(\.id) == ["earliest", "accent", "equal", "equal-later", "late"])
        #expect(sorted.map(\.title) == ["Alpha", "Éclair", "  ECLAIR  ", "eclair", "Zulu"])
    }

    @Test(arguments: DiscoverFilters.SortOption.allCases)
    func mergingSmallPagesMatchesTheCompleteOrderedPage(option: DiscoverFilters.SortOption) async throws {
        let titles = ["Éclair", "   ECLAIR ", "東京", "A", "B", "Z", ""]
        let years: [Int?] = [nil, 2020, 2000, 2025, nil]
        let ratings: [Double?] = [.nan, 6, 8, nil, -.infinity, 8, 10]
        func rows(_ ids: Range<Int>) -> [MediaPreview] {
            ids.map { n in
                .init(id: "page-item-\(n)", type: .movie, title: titles[n % titles.count],
                      year: years[n % years.count], imdbRating: ratings[n % ratings.count])
            }
        }
        let original = rows(0..<512)
        var retained = MetadataSearchResultSortPolicy.sort(original, by: option)
        for start in [512, 532, 552] {
            let page = rows(start..<(start + 20))
            let expected = MetadataSearchResultSortPolicy.appendingPage(page, to: retained, by: option)
            retained = try await MetadataSearchResultSortPolicy.orderPage(page, after: retained,
                by: option, existingIsOrdered: true)
            #expect(retained.map(\.id) == expected.map(\.id))
        }

        let unsorted = Array(original.reversed())
        let page = rows(572..<592)
        let rebased = try await MetadataSearchResultSortPolicy.orderPage(page, after: unsorted,
            by: option, existingIsOrdered: false)
        let repaired = MetadataSearchResultSortPolicy.appendingPage(page, to: unsorted, by: option)
        #expect(rebased.map(\.id) == repaired.map(\.id))
    }

    @Test(arguments: [DiscoverFilters.SortOption.ratingDesc, .ratingAsc])
    func nonFiniteRatingsStayWithUnknownValuesInsteadOfBreakingComparison(option: DiscoverFilters.SortOption) {
        var inputs = ["nan", "seven", "missing", "inf", "nine", "seven-again"].map { Fixtures.mediaPreview(id: $0) }
        for (index, rating) in ([.nan, 7, nil, .infinity, 9, 7] as [Double?]).enumerated() {
            inputs[index].imdbRating = rating
        }
        let sorted = MetadataSearchResultSortPolicy.appendingPage(Array(inputs.suffix(3)),
            to: Array(inputs.prefix(3)), by: option)
        let known = option == .ratingDesc ? ["nine", "seven", "seven-again"] : ["seven", "seven-again", "nine"]
        #expect(sorted.map(\.id) == known + ["nan", "missing", "inf"])
    }

}
