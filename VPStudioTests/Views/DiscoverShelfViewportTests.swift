import SwiftUI
import Testing
@testable import VPStudio

@Suite("Discover horizontal shelves across browser windows")
@MainActor
struct DiscoverShelfViewportTests {
    private let catalog = DiscoverHomeSection.catalog("popular")
    private let resume = DiscoverHomeSection.continueWatching

    @Test func returningKeepsEachShelfAtItsOwnCard() {
        let viewport = DiscoverHomeViewport()
        let titles = ["one", "two", "three", "four"]
        let old = viewport.attachShelf(catalog)
        let other = viewport.attachShelf(resume)
        viewport.rememberShelfItem("three", in: titles, shelf: catalog, owner: old)
        viewport.rememberShelfItem("two", in: titles, shelf: resume, owner: other)
        viewport.detachShelf(catalog, owner: old)
        let returned = viewport.attachShelf(catalog)
        #expect(viewport.shelfRestorationPath(in: titles, shelf: catalog, owner: returned) == ["one", "two", "three"])
        #expect(viewport.shelfRestorationPath(in: titles, shelf: resume, owner: other) == ["one", "two"])
        #expect(viewport.shelfRestorationPath(in: titles, shelf: catalog, owner: old) == nil)
    }

    @Test func changedCardOrderKeepsTheIdentityThenFallsBackToTheNearestSurvivor() {
        let viewport = DiscoverHomeViewport()
        let owner = viewport.attachShelf(resume)
        viewport.rememberShelfItem("episode-two", in: ["one", "episode-two", "next", "four"], shelf: resume, owner: owner)
        #expect(viewport.shelfRestorationPath(in: ["new", "episode-two", "one"], shelf: resume, owner: owner)
            == ["new", "episode-two"])
        #expect(viewport.shelfRestorationPath(in: ["one", "next", "four"], shelf: resume, owner: owner)
            == ["one", "next"])
        #expect(viewport.shelfRestorationPath(in: ["new", "one", "four"], shelf: resume, owner: owner)
            == ["new", "one"])
        #expect(viewport.shelfRestorationPath(in: ["new"], shelf: resume, owner: owner) == [])
    }

    @Test func lateOldCallbacksAndUnknownCardsCannotOverwriteTheBookmark() {
        let viewport = DiscoverHomeViewport()
        let items = ["one", "two", "three"]
        let old = viewport.attachShelf(catalog)
        let new = viewport.attachShelf(catalog)
        viewport.rememberShelfItem("two", in: items, shelf: catalog, owner: new)
        viewport.detachShelf(catalog, owner: old)
        viewport.rememberShelfItem("one", in: items, shelf: catalog, owner: old)
        viewport.rememberShelfItem("missing", in: items, shelf: catalog, owner: new)
        #expect(viewport.shelfRestorationPath(in: items, shelf: catalog, owner: new) == ["one", "two"])
        viewport.rememberShelfItem("one", in: items, shelf: catalog, owner: new)
        #expect(viewport.shelfRestorationPath(in: items, shelf: catalog, owner: new) == [])
    }

    @Test func dataResetClearsHorizontalPositionsAndRevokesMountedOwners() {
        let viewport = DiscoverHomeViewport()
        let items = ["one", "two", "three"]
        let old = viewport.attachShelf(resume)
        viewport.rememberShelfItem("two", in: items, shelf: resume, owner: old)
        viewport.reset()
        let new = viewport.attachShelf(resume)
        viewport.rememberShelfItem("three", in: items, shelf: resume, owner: old)
        #expect(viewport.shelfRestorationPath(in: items, shelf: resume, owner: old) == nil)
        #expect(viewport.shelfRestorationPath(in: items, shelf: resume, owner: new) == [])
    }

    @Test func retiredCardLayoutsCannotReplaceTheSavedPositionOrEndANewGesture() throws {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverShelfViewportSession()
        let items = ["first", "second", "third", "fourth"]
        let original = attach(session, to: viewport, items: items)
        viewport.rememberShelfItem("third", in: items, shelf: resume, owner: original.owner)
        let interim = try update(session, to: viewport, items: ["fourth", "first", "second", "third"], replacing: original)
        let current = try update(session, to: viewport, items: items, replacing: interim)
        #expect(current.owner == original.owner && current.revision != original.revision)
        #expect(try update(session, to: viewport, items: items, replacing: current) == current)
        #expect(try update(session, to: viewport, items: ["retired"], replacing: interim) == current)
        #expect(session.restorationTarget(original) == nil && session.restorationTarget(interim) == nil)
        #expect(session.restorationTarget(current) == "third")

        session.phaseChanged(.interacting, reported: nil, layout: current)
        session.visibilityChanged(["first"], reported: "first", layout: original)
        session.phaseChanged(.idle, reported: "first", layout: interim)
        #expect(viewport.shelfRestorationPath(in: items, shelf: resume, owner: current.owner)?.last == "third")

        // Visibility can contain an ID that is not in the active inventory.
        // A valid visible card must win over that obsolete reported anchor.
        session.visibilityChanged(["retired", "second"], reported: "retired", layout: current)
        #expect(viewport.shelfRestorationPath(in: items, shelf: resume, owner: current.owner)?.last == "second")
        session.phaseChanged(.idle, reported: "first", layout: current)
        #expect(viewport.shelfRestorationPath(in: items, shelf: resume, owner: current.owner) == [])
    }

    @Test func aReturnedCardCannotPullTheShelfAwayFromItsRestoredNeighbor() throws {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverShelfViewportSession()
        let original = ["first", "selected", "next", "last"]
        let seed = viewport.attachShelf(resume)
        viewport.rememberShelfItem("selected", in: original, shelf: resume, owner: seed)
        viewport.detachShelf(resume, owner: seed)
        let unavailable = attach(session, to: viewport, items: ["first", "next", "last"])
        #expect(session.restorationTarget(unavailable) == "next")

        let returned = try update(session, to: viewport, items: ["first", "next", "selected", "last"], replacing: unavailable)
        #expect(session.restorationTarget(returned) == nil)
        let reflowed = try update(session, to: viewport, items: ["new", "first", "next", "selected", "last"], replacing: returned)
        #expect(session.restorationTarget(reflowed) == "next")

        session.phaseChanged(.tracking, reported: "next", layout: reflowed)
        let changedDuringTouch = try update(session, to: viewport, items: ["new", "first", "selected", "last"], replacing: reflowed)
        #expect(session.restorationTarget(changedDuringTouch) == nil)
        session.phaseChanged(.idle, reported: "first", layout: changedDuringTouch)
        #expect(viewport.shelfRestorationPath(in: original, shelf: resume, owner: returned.owner)?.last == "selected")
    }

    @Test func rebindingTheSameIDsToADifferentScopeNeverTransfersAMountOrBookmark() throws {
        let device = DiscoverHomeViewport()
        let server = DiscoverHomeViewport()
        let session = DiscoverShelfViewportSession()
        let items = ["first", "second", "third"]
        let local = attach(session, to: device, items: items)
        session.phaseChanged(.interacting, reported: nil, layout: local)
        session.visibilityChanged(["third"], reported: "third", layout: local)

        let remote = try update(session, to: server, items: items, replacing: local)
        #expect(remote.owner != local.owner && session.restorationTarget(remote) == nil)
        #expect(device.shelfRestorationPath(in: items, shelf: resume, owner: local.owner) == nil)
        session.phaseChanged(.interacting, reported: nil, layout: remote)
        session.visibilityChanged(["second"], reported: "second", layout: remote)
        session.visibilityChanged(["first"], reported: "first", layout: local)
        #expect(server.shelfRestorationPath(in: items, shelf: resume, owner: remote.owner)?.last == "second")

        let replacement = DiscoverShelfViewportSession()
        let remounted = attach(replacement, to: device, items: items)
        #expect(replacement.restorationTarget(remounted) == "third")
        session.detach()
        replacement.phaseChanged(.tracking, reported: nil, layout: remounted)
        #expect(session.restorationTarget(remote) == nil)
        #expect(device.shelfRestorationPath(in: items, shelf: resume, owner: remounted.owner)?.last == "third")
    }

    @Test func aRetiringShelfsInventoryRefreshCannotReclaimItsReplacement() {
        let viewport = DiscoverHomeViewport()
        let retired = DiscoverShelfViewportSession()
        let live = DiscoverShelfViewportSession()
        let items = ["first", "second", "third"]
        let old = attach(retired, to: viewport, items: items)
        let current = attach(live, to: viewport, items: items)
        live.phaseChanged(.interacting, reported: nil, layout: current)
        live.visibilityChanged(["third"], reported: "third", layout: current)
        let refresh = inventory(viewport, items: ["first", "second"])
        #expect(retired.update(viewport: viewport, inventory: refresh, replacing: old) == nil)
        retired.detach()
        #expect(viewport.shelfRestorationPath(in: items, shelf: resume, owner: current.owner)?.last == "third")
    }

    @Test func unavailableHomeBookmarkDoesNotCommitFallbackUntilItsShelfSettles() {
        let viewport = DiscoverHomeViewport()
        let saved = DiscoverHomeSection.savedList(.favorites)
        let initial = [DiscoverHomeSection.heading, .featured, catalog, saved, resume]
        let old = viewport.attach()
        viewport.remember(saved, in: initial, owner: old)
        let owner = viewport.attach()
        let partial: [DiscoverHomeSection] = [.heading, .featured, catalog]
        #expect(viewport.restorationPath(in: [.heading], owner: owner, keeping: nil, awaiting: [saved]) == nil)
        #expect(viewport.restorationPath(in: partial, owner: owner, keeping: nil, awaiting: [saved]) == nil)
        #expect(viewport.restorationPath(in: initial, owner: owner, keeping: nil, awaiting: [saved]) == Array(initial.dropLast()))

        // A settled empty reply may leave the rendered section list unchanged.
        #expect(viewport.restorationPath(in: partial, owner: owner, keeping: nil, awaiting: [resume]) == partial)
        // A later insertion must not steal the position from a settled fallback.
        #expect(viewport.restorationPath(in: initial, owner: owner, keeping: catalog) == partial)
        #expect(viewport.restorationPath(in: initial, owner: old, keeping: nil, awaiting: [saved]) == nil)
    }

    @Test func aTemporarilyAbsentAppliedShelfWaitsButNeverHidesAnAvailableExactBookmark() {
        let viewport = DiscoverHomeViewport()
        let owner = viewport.attach()
        viewport.remember(resume, in: [.heading, catalog, resume], owner: owner)
        #expect(viewport.restorationPath(in: [.heading], owner: owner, keeping: catalog, awaiting: [catalog]) == nil)
        #expect(viewport.restorationPath(in: [.heading, resume], owner: owner, keeping: catalog, awaiting: [catalog])
            == [.heading, resume])
    }

    @Test func trackingTakesOverWithoutSavingANewBookmark() {
        var interaction = DiscoverScrollOwnership()
        func update(_ phase: ScrollPhase, saves: Bool = false) {
            let shouldRemember = interaction.update(phase)
            #expect(shouldRemember == saves)
        }
        #expect(!interaction.tookControl)
        update(.animating)
        update(.idle)
        #expect(!interaction.tookControl)

        update(.tracking)
        #expect(interaction.tookControl && !interaction.isMoving)
        update(.idle)
        #expect(interaction.tookControl)

        update(.interacting)
        #expect(interaction.tookControl && interaction.isMoving)
        update(.decelerating)
        #expect(interaction.isMoving)
        update(.idle, saves: true)
        #expect(!interaction.isMoving && interaction.tookControl)
        update(.idle)
    }

    private func inventory(_ viewport: DiscoverHomeViewport, items: [String]) -> DiscoverShelfViewportSession.Inventory {
        .init(viewport: ObjectIdentifier(viewport), shelf: resume, items: items)
    }

    private func attach(_ session: DiscoverShelfViewportSession, to viewport: DiscoverHomeViewport,
                        items: [String]) -> DiscoverShelfViewportSession.Layout {
        session.attach(viewport: viewport, inventory: inventory(viewport, items: items))
    }

    private func update(_ session: DiscoverShelfViewportSession, to viewport: DiscoverHomeViewport,
                        items: [String], replacing: DiscoverShelfViewportSession.Layout) throws -> DiscoverShelfViewportSession.Layout {
        try #require(session.update(viewport: viewport, inventory: inventory(viewport, items: items), replacing: replacing))
    }
}
