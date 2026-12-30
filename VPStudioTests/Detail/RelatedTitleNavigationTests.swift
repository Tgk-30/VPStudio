import Foundation
import Testing
@testable import VPStudio

@Suite("Retained related-title navigation")
struct RelatedTitleNavigationTests {
    @Test func backReturnsToThePreviousTitleAndKeepsItsEpisode() throws {
        var model = RelatedTitleNavigation()
        let scope = model.context(for: .search)
        let episode = MediaPreview(id: "series-tmdb-90", type: .series, title: "A series",
                                   tmdbId: 90, episodeId: "episode-12", seasonNumber: 2, episodeNumber: 4)
        let openedEpisode = model.push(episode, in: scope, after: nil)
        #expect(openedEpisode)
        let parent = try #require(model.child(in: scope, of: nil))
        let openedChild = model.push(movie("new title"), in: scope, after: parent.id)
        #expect(openedChild)
        let child = try #require(model.child(in: scope, of: parent.id))
        #expect(!model.isLeaf(in: scope, nil))
        let poppedCoveredParent = model.popLeaf(parent.id, in: scope)
        #expect(!poppedCoveredParent)

        let poppedChild = model.popLeaf(child.id, in: scope)
        #expect(poppedChild)
        #expect(model.child(in: scope, of: parent.id) == nil)
        #expect(model.isLeaf(in: scope, parent.id))
        #expect(model.child(in: scope, of: nil)?.preview == episode)
        let poppedParent = model.popLeaf(parent.id, in: scope)
        #expect(poppedParent)
        #expect(model.child(in: scope, of: nil) == nil)
    }

    @Test func reconstructedBrowserCanReadTheSamePathWithoutResettingOtherTabs() throws {
        var retained = RelatedTitleNavigation()
        let search = retained.context(for: .search)
        let collection = retained.context(for: .collection)
        let openedSearch = retained.push(movie("related search"), in: search, after: nil)
        let openedCollection = retained.push(movie("related collection"), in: collection, after: nil)
        #expect(openedSearch)
        #expect(openedCollection)
        let original = try #require(retained.child(in: search, of: nil))

        let reopenedContext = retained.context(for: .search)
        #expect(retained.child(in: reopenedContext, of: nil) == original)
        retained.reset(.search)
        #expect(!retained.isLeaf(in: search, original.id))
        #expect(retained.child(in: retained.context(for: .search), of: nil) == nil)
        #expect(retained.child(in: collection, of: nil)?.preview.title == "related collection")
    }

    @Test func obsoleteViewCannotPushOrPopARouteAfterRootReplacement() throws {
        var model = RelatedTitleNavigation()
        let old = model.context(for: .discover)
        let openedOld = model.push(movie("old child"), in: old, after: nil)
        #expect(openedOld)
        let previous = try #require(model.child(in: old, of: nil))
        model.reset(.discover)
        let current = model.context(for: .discover)
        let openedFresh = model.push(movie("fresh child"), in: current, after: nil)
        #expect(openedFresh)

        let openedStale = model.push(movie("stale"), in: old, after: nil)
        let poppedObsolete = model.popLeaf(previous.id, in: old)
        #expect(!openedStale)
        #expect(!poppedObsolete)
        model.removeChild(previous.id, in: old, of: nil)
        #expect(model.child(in: current, of: nil)?.preview.title == "fresh child")
    }

    @Test func lateNilFromDismissedBindingCannotRemoveANewerSibling() throws {
        var model = RelatedTitleNavigation()
        let context = model.context(for: .library)
        let openedBefore = model.push(movie("before"), in: context, after: nil)
        #expect(openedBefore)
        let before = try #require(model.child(in: context, of: nil))
        let poppedBefore = model.popLeaf(before.id, in: context)
        let openedAfter = model.push(movie("after"), in: context, after: nil)
        #expect(poppedBefore)
        #expect(openedAfter)
        model.removeChild(before.id, in: context, of: nil)
        #expect(model.child(in: context, of: nil)?.preview.title == "after")
    }

    @Test func coveredParentCannotPushAndDepthLimitDoesNotDiscardAncestors() throws {
        var model = RelatedTitleNavigation()
        let context = model.context(for: .calendar)
        var leaf: UUID?
        for index in 0..<RelatedTitleNavigation.maximumDepth {
            let openedTitle = model.push(movie("title \(index)"), in: context, after: leaf)
            #expect(openedTitle)
            leaf = try #require(model.child(in: context, of: leaf)?.id)
        }
        let openedAtLimit = model.push(movie("too deep"), in: context, after: leaf)
        let openedFromCovered = model.push(movie("covered"), in: context, after: nil)
        #expect(!openedAtLimit)
        #expect(!openedFromCovered)
        #expect(model.child(in: context, of: nil)?.preview.title == "title 0")
    }

    private func movie(_ name: String) -> MediaPreview {
        MediaPreview(id: "movie-\(name)", type: .movie, title: name)
    }

}
