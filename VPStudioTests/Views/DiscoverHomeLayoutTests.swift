import Foundation
import Testing
@testable import VPStudio

@Suite("Discover shelf layout")
@MainActor
struct DiscoverHomeLayoutTests {
    private let popular = DiscoverHomeSection.catalog(DiscoverCatalogKind.popularMovies.rowID)
    private let topRated = DiscoverHomeSection.catalog(DiscoverCatalogKind.topRatedMovies.rowID)
    private let upcoming = DiscoverHomeSection.catalog(DiscoverCatalogKind.upcomingMovies.rowID)

    @Test func reorderAndHideAreProjectedByStableIdentityNotAvailability() throws {
        var layout = DiscoverHomeLayout()
        layout.setShown(false, for: .featured)
        layout.setShown(false, for: .continueWatching)
        layout.move(popular, by: -1)
        layout.putContinueWatchingFirst()
        let available: Set<DiscoverHomeSection> = [.featured, .continueWatching, popular, topRated]
        #expect(layout.order.first == .continueWatching)
        #expect(layout.orderedShelves(available: available) == [.continueWatching, popular, topRated])
        #expect(layout.order.contains(upcoming))
        #expect(layout.isShown(upcoming))
        #expect(!layout.isShown(.heading))
        #expect(!layout.canMove(.continueWatching, by: -1))
        #expect(!layout.canMove(.featured, by: .max))
        #expect(DiscoverHomeLayout.decode(try layout.encoded()) == layout)
        layout.setShown(true, for: .featured)
        #expect(layout.orderedShelves(available: available) == [.continueWatching, .featured, popular, topRated])
    }

    @Test func homeLeadsWithTheFeaturedLineupThenContinueWatching() {
        let layout = DiscoverHomeLayout()
        #expect(Array(layout.order.prefix(2)) == [.featured, .continueWatching])
        #expect(layout.orderedShelves(available: [.continueWatching, .featured, popular]) == [.featured, .continueWatching, popular])
        // A layout someone saved keeps its own order.
        let saved = DiscoverHomeLayout.decode(Data(#"{"version":1,"order":["continue-watching","featured"],"hidden":[]}"#.utf8))
        #expect(saved.map { Array($0.order.prefix(2)) } == [.continueWatching, .featured])
    }

    @Test func normalizesArchiveWithoutKeepingDuplicateOrMissingTargets() throws {
        let data = Data("""
        {"version":1,"order":["popular-movies","future","popular-movies","featured"],"hidden":["featured","future"]}
        """.utf8)
        let layout = try #require(DiscoverHomeLayout.decode(data))
        #expect(layout.order.prefix(2) == [popular, .featured])
        #expect(Set(layout.order) == Set(DiscoverHomeLayout.defaultOrder))
        #expect(layout.order.count == DiscoverHomeLayout.defaultOrder.count)
        #expect(layout.hidden == DiscoverHomeLayout.optInShelves.union([.featured]))
    }

    @Test func newLocalShelvesAreOptInAndKeepTheirOrderAfterReopening() throws {
        try withDefaults { defaults in
            let legacy = Data(#"{"version":1,"order":["continue-watching","popular-movies"],"hidden":["featured"]}"#.utf8)
            defaults.set(legacy, forKey: DiscoverHomeLayoutStore.storageKey)
            let store = DiscoverHomeLayoutStore(defaults: defaults)
            #expect(store.snapshot.layout.enabledSavedLists.isEmpty)
            #expect(defaults.data(forKey: DiscoverHomeLayoutStore.storageKey) == legacy)
            var draft = store.snapshot.layout
            draft.setShown(true, for: .savedList(.favorites))
            draft.move(.savedList(.favorites), by: -1)
            #expect(store.apply(draft, from: store.snapshot, replacingUnreadable: false))
            let reopened = DiscoverHomeLayoutStore(defaults: defaults).snapshot.layout
            #expect(reopened == draft)
            #expect(reopened.enabledSavedLists == [.favorites])
            #expect(reopened.orderedShelves(available: [popular, .savedList(.watchlist), .savedList(.favorites)])
                == [popular, .savedList(.favorites)])
        }
    }

    @Test func keepsOneEnabledShelfEvenWhenCurrentlyUnavailable() {
        var layout = DiscoverHomeLayout()
        for section in layout.order where section != upcoming { layout.setShown(false, for: section) }
        layout.setShown(false, for: upcoming)
        #expect(layout.shownCount == 1)
        #expect(layout.orderedShelves(available: [.featured, popular]).isEmpty)
        #expect(layout.orderedShelves(available: [upcoming]) == [upcoming])
    }

    @Test func legacyCatalogSelectionIsNotRewrittenUntilApplyAndReopenKeepsTheNewOrder() throws {
        try withDefaults { defaults in
            let originalLegacyValue = "topRatedMovies,popularMovies"
            defaults.set(originalLegacyValue, forKey: DiscoverCatalogPreferencesPolicy.storageKey)
            defaults.set("keep", forKey: "fixture-unrelated")
            let store = DiscoverHomeLayoutStore(defaults: defaults)
            let original = store.snapshot
            #expect(original.layout.isShown(popular) && original.layout.isShown(topRated))
            #expect(!original.layout.isShown(upcoming))
            #expect(original.layout.isShown(.featured))
            var draft = original.layout
            draft.putContinueWatchingFirst()
            draft.setShown(false, for: .featured)
            #expect(defaults.object(forKey: DiscoverHomeLayoutStore.storageKey) == nil)
            #expect(store.snapshot.layout != draft)

            #expect(store.apply(draft, from: original, replacingUnreadable: false))
            let reopened = DiscoverHomeLayoutStore(defaults: defaults)
            #expect(reopened.snapshot.layout == draft)
            #expect(defaults.string(forKey: DiscoverCatalogPreferencesPolicy.storageKey) == originalLegacyValue)
            #expect(defaults.string(forKey: "fixture-unrelated") == "keep")
        }
    }

    @Test func staleEditorCannotOverwriteChangesByAnotherWindow() throws {
        try withDefaults { defaults in
            let store = DiscoverHomeLayoutStore(defaults: defaults)
            let otherWindow = DiscoverHomeLayoutStore(defaults: defaults)
            let stale = store.snapshot
            var latest = otherWindow.snapshot.layout
            latest.putContinueWatchingFirst()
            #expect(otherWindow.apply(latest, from: otherWindow.snapshot, replacingUnreadable: false))
            #expect(!store.apply(.init(hidden: [.featured]), from: stale, replacingUnreadable: false))
            #expect(store.snapshot.layout == latest)
        }
    }

    @Test func futureLayoutIsPreservedUntilAnExplicitLayoutReset() throws {
        try withDefaults { defaults in
            let future = Data(#"{"version":2,"order":[],"hidden":[]}"#.utf8)
            defaults.set(future, forKey: DiscoverHomeLayoutStore.storageKey)
            let store = DiscoverHomeLayoutStore(defaults: defaults)
            let original = store.snapshot
            #expect(!original.canEdit)
            #expect(!store.apply(.init(), from: original, replacingUnreadable: false))
            #expect(defaults.data(forKey: DiscoverHomeLayoutStore.storageKey) == future)
            #expect(store.apply(.init(), from: original, replacingUnreadable: true))
            #expect(store.snapshot.canEdit && store.snapshot.layout == .init())
        }
    }

    @Test func movingShelvesKeepsTheExactBookmarkAndHidingItUsesAnExistingNeighbor() {
        let before: [DiscoverHomeSection] = [.heading, .featured, .continueWatching, popular, topRated]
        let view = DiscoverHomeViewport()
        let owner = view.attach()
        view.remember(popular, in: before, owner: owner)
        var layout = DiscoverHomeLayout(order: Array(before.dropFirst()))
        layout.move(popular, by: -1)
        let after = [.heading] + layout.orderedShelves(available: Set(before))
        #expect(view.restorationPath(in: after, owner: owner, keeping: nil)?.last == popular)
        layout.setShown(false, for: popular)
        let hidden = [.heading] + layout.orderedShelves(available: Set(before))
        #expect(view.restorationPath(in: hidden, owner: owner, keeping: popular)?.last == topRated)
        view.detach(owner)
        #expect(view.target(in: after, owner: view.attach()) == popular)
    }

    private func withDefaults(_ exercise: (UserDefaults) throws -> Void) throws {
        let domain = "VPStudio.Test.DiscoverLayout.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        try exercise(defaults)
    }
}
