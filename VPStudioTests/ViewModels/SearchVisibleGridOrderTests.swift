import Foundation
import Testing
@testable import VPStudio

@Suite("Search visible grid order")
@MainActor
struct SearchVisibleGridOrderTests {
    private let layout = SearchViewportLayout(width: 1100, posterWidth: 140, spacing: 12,
        textSize: "large", spotlightID: nil, gridOrigin: 145)

    @Test func aReflowRestoresTheLeadingVisiblePosterNotTheFirstCallbackID() {
        let model = SearchViewModel()
        model.results = ["above", "leading", "neighbor", "tail"].map { Fixtures.mediaPreview(id: $0) }
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 680, layout: layout, owner: owner, visibleID: nil)
        model.searchViewportVisibilityChanged(["retired", "tail", "neighbor", "leading", "tail"], owner: owner)
        #expect(model.searchViewportBookmark?.visibleID == "leading")
        #expect(model.searchViewportBookmark?.visibleNeighbors == ["leading", "neighbor", "tail"])
        model.searchViewportVisibilityChanged(["neighbor", "leading", "tail"], owner: owner)
        #expect(model.searchViewportBookmark?.visibleID == "leading")

        let reflowed = SearchViewportLayout(width: 720, posterWidth: 152, spacing: 12,
            textSize: "accessibility", spotlightID: "leading", gridOrigin: 260)
        model.detachSearchViewport(owner: owner)
        #expect(model.attachSearchViewport(owner: UUID(), layout: reflowed) == .result("neighbor"))
    }

    @Test func theSettledReturnUsesAnExplicitlyVerifiedAnchorEvenWhenAnEarlierRowIsVisible() async throws {
        let model = SearchViewModel()
        model.results = ["before", "target", "after"].map { Fixtures.mediaPreview(id: $0) }
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.beginSearchViewportSettlement(owner: owner, layout: layout, delay: .zero, restoringResultID: "target")
        model.rememberSearchViewport(offset: 592, layout: layout, owner: owner, visibleID: "target")
        model.searchViewportVisibilityChanged(["before", "after", "target"], owner: owner)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while model.searchViewportBookmark?.visibleNeighbors.isEmpty != false, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.searchViewportBookmark?.visibleID == "target")
        #expect(model.searchViewportBookmark?.visibleNeighbors == ["before", "target", "after"])
        #expect(model.searchViewportBookmark?.offset == 592)
    }

    @Test func aDeepViewportIgnoresOldPublicationIDsAndUsesTheReplacementResultOrder() {
        let model = SearchViewModel()
        let rows = (0..<2_000).map { Fixtures.mediaPreview(id: "result-\($0)") }
        model.results = rows
        let oldPublication = model.resultsRevision
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        let ids = rows.suffix(18).map(\.id)
        model.rememberSearchViewport(offset: 9_100, layout: layout, owner: owner, visibleID: nil)
        model.searchViewportVisibilityChanged(Array(ids.reversed()), owner: owner, publication: oldPublication)
        #expect(model.searchViewportBookmark?.visibleNeighbors == Array(ids.prefix(16)))

        model.results = Array(rows.reversed())
        let first = ids.first
        model.searchViewportVisibilityChanged([rows.first!.id], owner: owner, publication: oldPublication)
        #expect(model.searchViewportBookmark?.visibleID == first)
        let returned = UUID()
        _ = model.attachSearchViewport(owner: returned, layout: layout)
        model.searchViewportVisibilityChanged(ids, owner: returned)
        #expect(model.searchViewportBookmark?.visibleNeighbors == Array(ids.reversed().prefix(16)))
        #expect(model.searchGridRows(excluding: ids.last).first?.id == ids.dropLast().last)
    }
}
