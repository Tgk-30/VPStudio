import Testing
import Foundation
@testable import VPStudio

@Suite("Search grid result projection")
@MainActor
struct SearchGridRowsTests {
    @Test func everyComparisonSubsetKeepsRandomAccessAcrossReorderingAndReplacement() {
        let model = SearchViewModel()
        let items = (0..<7).map { Fixtures.mediaPreview(id: "row-\($0)") }
        for mask in 0..<(1 << items.count) {
            let removed = Set(items.indices.compactMap { mask & (1 << $0) != 0 ? items[$0].id : nil })
            let expected = items.filter { !removed.contains($0.id) }
            model.results = items
            let before = model.searchGridRows(excluding: nil, comparedIDs: removed)
            model.results.reverse()
            let after = model.searchGridRows(excluding: nil, comparedIDs: removed)
            #expect(Array(before) == expected && Array(after.reversed()) == expected)
            for i in expected.indices {
                #expect(before[i] == after[after.index(after.endIndex, offsetBy: -1 - i)])
            }
        }
        model.results = items
        let hidden: Set<String> = ["row-2", "row-3", "row-4", "retired"]
        #expect(model.searchGridRows(excluding: "row-1", comparedIDs: hidden).map(\.id) == ["row-0", "row-5", "row-6"])
        model.results = [items[1], items[5]]
        #expect(model.searchGridRows(excluding: nil, comparedIDs: hidden).map(\.id) == ["row-1", "row-5"])
    }

    @Test func comparingTheTailRestoresANeighborAndPagesFromTheLastActualPoster() {
        let model = SearchViewModel()
        model.results = (0..<16).map { Fixtures.mediaPreview(id: "row-\($0)") }
        model.totalPages = 3
        let layout = SearchViewportLayout(width: 820, posterWidth: 146, spacing: 12, textSize: "large",
            spotlightID: nil, gridOrigin: 140, comparedIDs: ["row-0", "row-1"])
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout, allowsAutomaticPaging: false)
        model.rememberSearchViewport(offset: 410, layout: layout, owner: owner, visibleID: nil)
        model.searchViewportVisibilityChanged(["row-5", "row-6", "row-1", "row-4"], owner: owner)
        #expect(model.searchViewportBookmark?.visibleID == "row-4")
        #expect(!model.shouldTriggerPagination(for: "row-9"))

        var expanded = layout
        expanded.comparedIDs.formUnion(["row-4", "row-5"] + (10..<16).map { "row-\($0)" })
        expanded.gridOrigin = 360
        let target = model.attachSearchViewport(owner: UUID(), layout: expanded, allowsAutomaticPaging: false)
        #expect(target == .result("row-6"))
        #expect(model.shouldTriggerPagination(for: "row-9"))
        #expect(!model.shouldTriggerPagination(for: "row-15"))
        #expect(!model.shouldTriggerPagination(for: "row-2"))
        expanded.comparedIDs = Set(model.results.map(\.id))
        _ = model.attachSearchViewport(owner: UUID(), layout: expanded, allowsAutomaticPaging: false)
        #expect(!model.shouldTriggerPagination(for: "row-9"))
        #expect(model.hasMore)
    }

    @Test(arguments: [nil, -1, 0, 2, 4, 5] as [Int?])
    func randomAccessUsesTheSameIdentityAndOrderAsEagerFiltering(offset: Int?) {
        let items = (0..<5).map { Fixtures.mediaPreview(id: "row-\($0)", title: "Title \($0)") }
        let expected = items.enumerated().compactMap { $0.offset == offset ? nil : $0.element }
        let grid = SearchGridRows(items, omitting: offset)
        #expect(grid.count == expected.count)
        #expect(Array(grid) == expected && Array(grid.reversed()) == Array(expected.reversed()))
        for index in expected.indices {
            #expect(grid[grid.index(grid.startIndex, offsetBy: index)] == expected[index])
            #expect(grid[grid.index(grid.endIndex, offsetBy: index - expected.count)] == expected[index])
        }
    }

    @Test func retainedSpotlightIndexCannotHideAReplacementOrSurviveAnEmptyCatalog() {
        let model = SearchViewModel()
        let a = Fixtures.mediaPreview(id: "first")
        let b = Fixtures.mediaPreview(id: "featured")
        let c = Fixtures.mediaPreview(id: "last")
        model.results = [a, b, c]
        let original = model.searchGridRows(excluding: b.id)
        model.results = [c, a, b]
        #expect(Array(model.searchGridRows(excluding: b.id)) == [c, a])
        #expect(Array(original) == [a, c])
        model.results = [c, a]
        #expect(Array(model.searchGridRows(excluding: b.id)) == [c, a])
        model.results = []
        #expect(model.searchGridRows(excluding: b.id).isEmpty)
        model.results = [b]
        #expect(model.searchGridRows(excluding: b.id).isEmpty)
        #expect(Array(model.searchGridRows(excluding: nil)) == [b])
    }
}
