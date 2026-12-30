import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Discover Home vertical viewport ownership")
struct DiscoverHomeViewportOwnershipTests {
    private let first = DiscoverHomeSection.catalog("popular")
    private let second = DiscoverHomeSection.catalog("new-releases")

    #if !QA_BEFORE_HOME_VIEWPORT_OWNERSHIP
    @Test func aRetiredLayoutCannotOverwriteTheBookmarkOrCancelTheCurrentRestore() throws {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverHomeViewportSession()
        let original: [DiscoverHomeSection] = [.heading, .featured, first, second]
        viewport.remember(first, in: original)
        let previous = session.attach(viewport: viewport, inventory: inventory(viewport, sections: original))
        let current = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: [.heading, .featured, .continueWatching, first, second]),
            replacing: previous))
        #expect(current.owner == previous.owner && current.revision != previous.revision)

        session.phaseChanged(.interacting, reported: .heading, layout: previous)
        session.sectionChanged(.heading, layout: previous)
        session.phaseChanged(.idle, reported: .heading, layout: previous)
        #expect(session.restorationTarget(previous) == nil)
        #expect(session.restorationTarget(current) == first)
        #expect(session.restorationTarget(current) == nil)
        #expect(session.update(viewport: viewport, inventory: previous.inventory, replacing: previous) == current)
    }

    @Test func aRetiredPhaseCannotInterruptLiveMovementOrLoseTheBookmarkBeforeIdle() throws {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverHomeViewportSession()
        let sections: [DiscoverHomeSection] = [.heading, .featured, first, second]
        viewport.remember(first, in: sections)
        let previous = session.attach(viewport: viewport, inventory: inventory(viewport, sections: sections))
        let current = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: sections + [.recommendations]), replacing: previous))
        session.phaseChanged(.tracking, reported: .heading, layout: current)
        session.sectionChanged(.heading, layout: current)
        #expect(viewport.target(in: sections, owner: current.owner) == first)
        #expect(session.restorationTarget(current) == nil, "User tracking takes precedence over restoration")

        session.phaseChanged(.interacting, reported: second, layout: current)
        session.phaseChanged(.animating, reported: .heading, layout: previous)
        session.sectionChanged(second, layout: current)
        session.sectionChanged(.heading, layout: previous)
        #expect(session.detach(owner: current.owner))
        // The window opened again builds a new Home, with a session of its own.
        let reopened = DiscoverHomeViewportSession()
        let returned = reopened.attach(viewport: viewport, inventory: inventory(viewport, sections: sections))
        #expect(reopened.restorationTarget(returned) == second, "A close during movement must keep the live position")
    }

    @Test func staleTeardownCannotDetachTheReopenedHomeWithTheSameInventory() {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverHomeViewportSession()
        let sections: [DiscoverHomeSection] = [.heading, first, second]
        viewport.remember(second, in: sections)
        let currentInventory = inventory(viewport, sections: sections)
        let leaving = session.attach(viewport: viewport, inventory: currentInventory)
        session.phaseChanged(.tracking, reported: nil, layout: leaving) // A touch on the page that leaves ends with it.
        let returning = session.attach(viewport: viewport, inventory: currentInventory)
        #expect(leaving.owner != returning.owner)
        #expect(!session.detach(owner: leaving.owner))
        session.phaseChanged(.decelerating, reported: .heading, layout: leaving)
        session.sectionChanged(.heading, layout: leaving)
        #expect(session.restorationTarget(returning) == second)
    }

    @Test func anOldHomeCannotReclaimOwnershipFromItsReplacementWindow() {
        let viewport = DiscoverHomeViewport()
        let old = DiscoverHomeViewportSession()
        let replacement = DiscoverHomeViewportSession()
        let sections: [DiscoverHomeSection] = [.heading, first, second]
        let input = inventory(viewport, sections: sections)
        viewport.remember(second, in: sections)
        let oldLayout = old.attach(viewport: viewport, inventory: input)
        let liveLayout = replacement.attach(viewport: viewport, inventory: input)
        old.phaseChanged(.interacting, reported: .heading, layout: oldLayout)
        old.sectionChanged(.heading, layout: oldLayout)
        #expect(old.restorationTarget(oldLayout) == nil)
        _ = old.update(viewport: viewport, inventory: inventory(viewport, sections: [.heading]), replacing: oldLayout)
        #expect(old.detach(owner: oldLayout.owner))
        #expect(viewport.owns(liveLayout.owner))
        #expect(replacement.restorationTarget(liveLayout) == second)
    }

    @Test func waitingForAShelfAndLaterReflowsOnlyReanchorWhenNecessary() throws {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverHomeViewportSession()
        let original: [DiscoverHomeSection] = [.heading, .featured, first, second]
        viewport.remember(first, in: original)
        let firstLayout = session.attach(viewport: viewport, inventory: inventory(viewport, sections: original))
        #expect(session.restorationTarget(firstLayout) == first)

        let loading = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: [.heading, .featured, second], pending: [first]),
            replacing: firstLayout))
        #expect(session.restorationTarget(loading) == nil)
        let restored = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: original), replacing: loading))
        #expect(session.restorationTarget(restored) == first, "A temporarily missing applied shelf has to be anchored again")

        let tailOnly = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: original + [.recommendations]), replacing: restored))
        #expect(session.restorationTarget(tailOnly) == nil)
        let prefixChanged = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: [.heading, .featured, .continueWatching, first, second]),
            replacing: tailOnly))
        #expect(session.restorationTarget(prefixChanged) == first)
        #expect(session.restorationTarget(prefixChanged) == nil)
    }

    /// U76: a film opened from the server's Continue Watching moved Home down by one section. The shelf is away while the
    /// film plays, and Home, still mounted behind it, went to the row below and stayed there.
    @Test(arguments: [false, true]) func aTapOnAMountedHomeDoesNotMoveItWhenItsShelfGoesAndComesBack(pending: Bool) throws {
        let viewport = DiscoverHomeViewport()
        let session = DiscoverHomeViewportSession()
        let sections: [DiscoverHomeSection] = [.heading, .featured, .continueWatching, first, second]
        let without = sections.filter { $0 != .continueWatching }
        let shown = session.attach(viewport: viewport, inventory: inventory(viewport, sections: sections))
        #expect(session.restorationTarget(shown) == nil)
        viewport.remember(.continueWatching, in: sections)

        let behindTheFilm = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: without, pending: pending ? [.continueWatching] : []), replacing: shown))
        #expect(session.restorationTarget(behindTheFilm) == nil, "Home moves behind the film")
        let back = try #require(session.update(viewport: viewport,
            inventory: inventory(viewport, sections: sections), replacing: behindTheFilm))
        #expect(session.restorationTarget(back) == nil, "Home moves when the shelf returns")

        // A title pushed on top makes this page disappear and appear again.
        #expect(session.detach(owner: back.owner))
        let returned = session.attach(viewport: viewport, inventory: inventory(viewport, sections: sections))
        #expect(session.restorationTarget(returned) == nil, "Home moves at Back from a title")

        // A Home that is built again has no place of its own: there the bookmark counts.
        let nextHome = DiscoverHomeViewportSession()
        let rebuilt = nextHome.attach(viewport: viewport, inventory: inventory(viewport, sections: sections))
        #expect(nextHome.restorationTarget(rebuilt) == .continueWatching)
    }

    private func inventory(_ viewport: DiscoverHomeViewport, sections: [DiscoverHomeSection],
                           pending: Set<DiscoverHomeSection> = []) -> DiscoverHomeViewportSession.Inventory {
        .init(viewport: ObjectIdentifier(viewport), sections: sections, pendingShelves: pending)
    }
    #endif
}
