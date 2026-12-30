import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Library poster viewport")
struct LibraryPosterViewportTests {
    private let titles = ["a", "b", "c", "d", "e", "f"]

    private func scope(
        _ list: UserLibraryEntry.ListType = .watchlist,
        folder: String? = "weekend",
        sort: LibrarySortOption = .dateAddedDesc,
        query: String = ""
    ) -> LibraryPosterViewport.Scope {
        .init(list: list, folderID: folder, sort: sort, query: .init(query))
    }

    @Test func aFreshBrowserRestoresTheActualCardEvenIfItsIndexChanges() {
        let viewport = LibraryPosterViewport()
        let browser = UUID()
        #expect(viewport.attach(owner: browser, scope: scope(), ids: titles) == nil)
        viewport.remember("d", owner: browser)
        viewport.detach(owner: browser)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: ["new", "a", "e", "b", "c", "d", "f"]) == "d")
    }

    @Test func deletedCardFallsBackToSurvivingNeighborsAndNotAnUnrelatedIndex() {
        let viewport = LibraryPosterViewport()
        let browser = UUID()
        _ = viewport.attach(owner: browser, scope: scope(), ids: titles)
        viewport.remember("d", owner: browser)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: ["b", "e", "a", "c", "f"]) == "e")
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: ["f", "c"]) == nil)

        let previous = UUID()
        _ = viewport.attach(owner: previous, scope: scope(), ids: titles)
        viewport.remember("d", owner: previous)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: ["a", "b", "c", "f"]) == "c")
    }

    @Test func bookmarkNeverCrossesListsFoldersSortsOrQueries() {
        let viewport = LibraryPosterViewport()
        let watchlist = UUID()
        let favorites = UUID()
        _ = viewport.attach(owner: watchlist, scope: scope(query: "Épisode"), ids: titles)
        viewport.remember("e", owner: watchlist)
        #expect(viewport.attach(owner: favorites, scope: scope(.favorites), ids: titles) == nil)
        viewport.remember("c", owner: favorites)
        #expect(viewport.attach(owner: UUID(), scope: scope(query: "EPISODE"), ids: titles) == "e")
        #expect(viewport.attach(owner: UUID(), scope: scope(query: "unrelated"), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: scope(.favorites, folder: "new-folder"), ids: titles) == nil)

        let sorted = UUID()
        _ = viewport.attach(owner: sorted, scope: scope(), ids: titles)
        viewport.remember("d", owner: sorted)
        #expect(viewport.attach(owner: UUID(), scope: scope(sort: .titleAsc), ids: Array(titles.reversed())) == nil)
    }

    @Test func rootParentAndSiblingKeepIndependentPositionsAcrossNavigation() {
        let viewport = LibraryPosterViewport()
        let root = UUID()
        let parent = UUID()
        let child = UUID()
        let rootScope = scope(folder: nil)
        let parentScope = scope(folder: "weekend")
        let childScope = scope(folder: "nested")

        #expect(viewport.attach(owner: root, scope: rootScope, ids: titles) == nil)
        viewport.rememberVisible(["d", "c"], owner: root)
        #expect(viewport.attach(owner: parent, scope: parentScope, ids: titles) == nil)
        viewport.remember("e", owner: parent)
        #expect(viewport.attach(owner: child, scope: childScope, ids: titles) == nil)
        viewport.remember("b", owner: child)
        viewport.remember("f", owner: parent)
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "sibling"), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: parentScope, ids: []) == nil)
        #expect(viewport.attach(owner: UUID(), scope: parentScope, ids: titles) == "e")
        #expect(viewport.attach(owner: UUID(), scope: rootScope, ids: ["new"] + titles) == "c")
        #expect(viewport.attach(owner: UUID(), scope: childScope, ids: titles) == "b")
    }

    @Test func changingOneFoldersSortOrQueryDoesNotInvalidateOtherFolders() {
        let viewport = LibraryPosterViewport()
        let parent = UUID()
        let sibling = UUID()
        _ = viewport.attach(owner: parent, scope: scope(folder: "series"), ids: titles)
        viewport.remember("c", owner: parent)
        _ = viewport.attach(owner: sibling, scope: scope(folder: "movies"), ids: titles)
        viewport.remember("d", owner: sibling)

        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "series", sort: .titleAsc), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "series"), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "series", query: "films"), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "movies"), ids: titles) == "d")
    }

    @Test func theFolderHistoryRetainsRecentlyRevisitedLocationsWithinItsBound() {
        let viewport = LibraryPosterViewport()
        let root = UUID()
        _ = viewport.attach(owner: root, scope: scope(folder: nil), ids: titles)
        viewport.remember("d", owner: root)
        for index in 0..<63 {
            let owner = UUID()
            _ = viewport.attach(owner: owner, scope: scope(folder: "folder-\(index)"), ids: titles)
            viewport.remember("c", owner: owner)
        }
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: nil), ids: titles) == "d")
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "new-folder"), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "folder-0"), ids: titles) == nil)
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: "folder-62"), ids: titles) == "c")
        #expect(viewport.attach(owner: UUID(), scope: scope(folder: nil), ids: titles) == "d")
    }

    @Test func oldWindowAndInvalidTargetsCannotReplaceTheNewWindowBookmark() {
        let viewport = LibraryPosterViewport()
        let first = UUID()
        let second = UUID()
        _ = viewport.attach(owner: first, scope: scope(), ids: titles)
        viewport.remember("c", owner: first)
        #expect(viewport.attach(owner: second, scope: scope(), ids: titles) == "c")
        viewport.remember("e", owner: first)
        viewport.detach(owner: first)
        viewport.remember("f", owner: second)
        viewport.remember("not-rendered", owner: second)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: titles) == "f")
    }

    @Test func directionAndCallbackOrderDoNotDecideWhichVisibleCardIsFirst() {
        let viewport = LibraryPosterViewport()
        let owner = UUID()
        _ = viewport.attach(owner: owner, scope: scope(), ids: titles)
        viewport.rememberVisible(["not-a-target", "f", "d", "e"], owner: owner)
        viewport.rememberVisible([], owner: owner)
        let next = UUID()
        #expect(viewport.attach(owner: next, scope: scope(), ids: titles) == "d")
        viewport.rememberVisible(["c", "a", "b"], owner: next)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: titles) == nil)
    }

    @Test func transientEmptyContentDoesNotEraseTheBookmarkButResetDoes() {
        let viewport = LibraryPosterViewport()
        let previous = UUID()
        _ = viewport.attach(owner: previous, scope: scope(), ids: titles)
        viewport.remember("e", owner: previous)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: []) == nil)
        let current = UUID()
        #expect(viewport.attach(owner: current, scope: scope(), ids: titles) == "e")
        viewport.reset()
        viewport.remember("d", owner: current)
        #expect(viewport.attach(owner: UUID(), scope: scope(), ids: titles) == nil)
    }

    @Test(arguments: [ScrollPhase.tracking, .interacting, .decelerating])
    func aRefreshDuringViewerMotionLeavesTheLiveGridAndSavesTheNewPosition(phase: ScrollPhase) {
        let viewport = LibraryPosterViewport()
        let first = UUID(), refreshed = UUID()
        _ = viewport.attach(owner: first, scope: scope(), ids: titles)
        viewport.remember("d", owner: first)

        var restoration = LibraryPosterScrollRestoration()
        restoration.phaseChanged(to: phase)
        let target = viewport.attach(owner: refreshed, scope: scope(), ids: ["new"] + titles)
        #expect(target == "d")
        restoration.prepare(target: target)
        let duringGesture = restoration.takeTarget()
        let remembersViewer = restoration.shouldRemember(visible: ["f", "e"])
        #expect(duringGesture == nil && remembersViewer)
        viewport.rememberVisible(["f", "e"], owner: refreshed)
        restoration.phaseChanged(to: .idle)
        let afterGesture = restoration.takeTarget()
        #expect(afterGesture == nil, "Ending the gesture must not replay the old bookmark.")

        let reopened = viewport.attach(owner: UUID(), scope: scope(), ids: titles)
        #expect(reopened == "e")
        restoration.prepare(target: reopened)
        let firstCommand = restoration.takeTarget()
        let repeated = restoration.takeTarget()
        #expect(firstCommand == "e" && repeated == nil)
    }

    @Test func aDragStartingBeforeTheLazyGridIsReadyRetiresThePendingJump() {
        var restoration = LibraryPosterScrollRestoration()
        restoration.prepare(target: "d")
        let remembersTransientRows = restoration.shouldRemember(visible: ["a", "b"])
        #expect(!remembersTransientRows)
        restoration.phaseChanged(to: .tracking)
        let duringTracking = restoration.takeTarget()
        let remembersViewer = restoration.shouldRemember(visible: ["c", "d"])
        #expect(duringTracking == nil && remembersViewer)
        restoration.phaseChanged(to: .idle)
        let afterTracking = restoration.takeTarget()
        #expect(afterTracking == nil)
    }

    @Test func anAlreadyVisibleBookmarkDoesNotIssueAnIdleScrollCommand() {
        var restoration = LibraryPosterScrollRestoration()
        restoration.prepare(target: "d")
        let remembersOldLayout = restoration.shouldRemember(visible: ["a", "b"])
        let remembersRetainedTarget = restoration.shouldRemember(visible: ["c", "d"])
        let redundantCommand = restoration.takeTarget()
        let remembersNext = restoration.shouldRemember(visible: ["d", "e"])
        #expect(!remembersOldLayout && !remembersRetainedTarget && redundantCommand == nil && remembersNext)
    }

    @Test func idleRestoreIgnoresTransientRowsAndStopsProtectingAfterItsTargetAppears() {
        var restoration = LibraryPosterScrollRestoration()
        restoration.prepare(target: "d")
        let restoreCommand = restoration.takeTarget()
        let remembersOldLayout = restoration.shouldRemember(visible: ["a", "b"])
        let remembersRestoredTarget = restoration.shouldRemember(visible: ["d", "e"])
        let remembersNext = restoration.shouldRemember(visible: ["e", "f"])
        #expect(restoreCommand == "d" && !remembersOldLayout && !remembersRestoredTarget && remembersNext)
    }

    #if !VPSTUDIO_BROWSER_SCROLL_LEASES_BASELINE
    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func aTailOnlyRefreshDoesNotSnapTheLiveGridButTheNextWindowStillRestores(_ list: UserLibraryEntry.ListType) throws {
        let viewport = LibraryPosterViewport()
        let session = LibraryPosterScrollSession()
        func input(_ ids: [String]) -> LibraryPosterScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(scope: scope(list), ids: ids,
                minimumWidth: 148, spacing: 16, textSize: .large))
        }
        let original = try #require(session.attach(input(titles), viewport: viewport, replacing: nil))
        session.visibleChanged(["d", "c", "e"], lease: original)
        let appended = try #require(session.attach(input(titles + ["g", "h"]), viewport: viewport, replacing: original))
        #expect(session.takeRestore(lease: appended) == nil, "Visibility can stay identical after a tail append.")
        let replaced = try #require(session.attach(input(["a", "b", "c", "d", "e", "h"]), viewport: viewport, replacing: appended))
        #expect(session.takeRestore(lease: replaced) == nil)
        session.visibleChanged(["e", "d"], lease: replaced)
        session.visibleChanged(["a"], lease: original)
        #expect(session.detach(replaced))

        let newWindow = LibraryPosterScrollSession()
        let reopened = try #require(newWindow.attach(input(["new", "a", "b", "c", "d", "e", "h"]),
            viewport: viewport, replacing: nil))
        #expect(newWindow.takeRestore(lease: reopened) == "d")
        #expect(newWindow.takeRestore(lease: reopened) == nil)
    }

    @Test(arguments: [false, true])
    func aTailRefreshCarriesTheColdRestoreWithoutRepeatingAnIssuedJump(issued: Bool) throws {
        let viewport = LibraryPosterViewport()
        let seed = UUID()
        let location = scope()
        _ = viewport.attach(owner: seed, scope: location, ids: titles)
        viewport.remember("d", owner: seed)
        viewport.detach(owner: seed)
        let session = LibraryPosterScrollSession()
        func input(_ ids: [String]) -> LibraryPosterScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(scope: location, ids: ids,
                minimumWidth: 148, spacing: 16, textSize: .large))
        }
        let first = try #require(session.attach(input(titles), viewport: viewport, replacing: nil))
        if issued { #expect(session.takeRestore(lease: first) == "d") }
        let renewed = try #require(session.attach(input(titles + ["g"]), viewport: viewport, replacing: first))
        #expect(session.takeRestore(lease: first) == nil)
        #expect(session.takeRestore(lease: renewed) == (issued ? nil : "d"))
        session.visibleChanged(["d", "e"], lease: renewed)
        session.visibleChanged(["e", "f"], lease: renewed)
        #expect(session.detach(renewed))
        #expect(viewport.attach(owner: UUID(), scope: location, ids: titles) == "e")
    }

    @Test func changesAboveTheAnchorOrToGridGeometryStillRestoreItsCard() throws {
        let viewport = LibraryPosterViewport()
        let session = LibraryPosterScrollSession()
        func input(_ ids: [String], text: DynamicTypeSize = .large) -> LibraryPosterScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(scope: scope(), ids: ids,
                minimumWidth: 148, spacing: 16, textSize: text))
        }
        let first = try #require(session.attach(input(titles), viewport: viewport, replacing: nil))
        session.visibleChanged(["c", "d"], lease: first)
        let reorder = ["b", "a", "c", "d", "e", "f"]
        let second = try #require(session.attach(input(reorder), viewport: viewport, replacing: first))
        #expect(session.takeRestore(lease: second) == "c", "A same-index card can still have a changed prefix.")
        session.visibleChanged(["c", "d"], lease: second)
        let large = try #require(session.attach(input(reorder, text: .accessibility5), viewport: viewport, replacing: second))
        #expect(session.takeRestore(lease: large) == "c")
        session.visibleChanged(["c", "d"], lease: large)
        let deleted = try #require(session.attach(input(["b", "a", "d", "e", "f"], text: .accessibility5),
            viewport: viewport, replacing: large))
        #expect(session.takeRestore(lease: deleted) == "d")
    }

    @Test func anOldIdleOrDisappearCannotEndTheCurrentDragOnEqualLibraryLayouts() throws {
        let viewport = LibraryPosterViewport()
        let seed = UUID()
        let location = scope()
        _ = viewport.attach(owner: seed, scope: location, ids: titles)
        viewport.remember("d", owner: seed)
        viewport.detach(owner: seed)
        let session = LibraryPosterScrollSession()
        func input(_ size: DynamicTypeSize) -> LibraryPosterScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(scope: location, ids: titles,
                minimumWidth: 148, spacing: 16, textSize: size))
        }
        let standard = input(.large)
        let first = try #require(session.attach(standard, viewport: viewport, replacing: nil))
        session.phaseChanged(.interacting, lease: first)
        let larger = try #require(session.attach(input(.accessibility5), viewport: viewport, replacing: first))
        // Retiring a render does not end the actual gesture.
        session.phaseChanged(.idle, lease: first)
        let returned = try #require(session.attach(standard, viewport: viewport, replacing: larger))
        #expect(returned.input == first.input && returned.owner != first.owner)
        #expect(session.takeRestore(lease: returned) == nil && !session.detach(first))
        session.visibleChanged(["e", "f"], lease: returned)
        session.visibleChanged(["b"], lease: first)

        let newWindow = LibraryPosterScrollSession()
        let newLease = try #require(newWindow.attach(standard, viewport: viewport, replacing: nil))
        #expect(!session.accepts(returned) && session.takeRestore(lease: returned) == nil)
        #expect(session.detach(returned) && newWindow.accepts(newLease))
        #expect(newWindow.takeRestore(lease: newLease) == "e")
        #expect(newWindow.takeRestore(lease: newLease) == nil)
    }
    #endif
}
