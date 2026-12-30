import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Retained browser origin")
@MainActor
struct RetainedBrowserOriginTests {
    @Test func browserSlotNeverReplacesALivePlayerOrClearsItsSuccessor() {
        var slot = BrowserHostedPlaybackSlot()
        let original = request()
        let next = request()
        let openedOriginal = slot.present(original, claimOrigin: { true })
        let openedNextTooEarly = slot.present(next, claimOrigin: { true })
        #expect(openedOriginal)
        #expect(!openedNextTooEarly)
        #expect(slot.request?.id == original.id)
        let rejectedUnrelatedClose = !slot.unmount(sessionID: next.id)
        let closedOriginal = slot.unmount(sessionID: original.id)
        #expect(rejectedUnrelatedClose)
        #expect(closedOriginal)
        let openedNext = slot.present(next, claimOrigin: { true })
        #expect(openedNext)
        let rejectedStaleClose = !slot.unmount(sessionID: original.id)
        #expect(rejectedStaleClose)
        #expect(slot.request?.id == next.id)
    }

    @Test func duplicateLaunchIsConsumedWithoutClaimingAgain() {
        var slot = BrowserHostedPlaybackSlot()
        let player = request()
        var claims = 0
        let opened = slot.present(player) {
            claims += 1
            return true
        }
        let consumed = slot.present(player) {
            claims += 1
            return false
        }
        #expect(opened && consumed)
        #expect(claims == 1)
        #expect(slot.request?.id == player.id)
    }

    @Test func missingOriginAndRedactedRestorationLeaveTheDedicatedRouteAvailable() throws {
        var slot = BrowserHostedPlaybackSlot()
        let player = request()
        let withoutOrigin = slot.present(player, claimOrigin: { false })
        #expect(!withoutOrigin)
        #expect(slot.request == nil)

        let redacted = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(player))
        #expect(redacted.isTransportRedactedRestoration)
        var claims = 0
        let triedRestoration = slot.present(redacted) {
            claims += 1
            return true
        }
        #expect(!triedRestoration)
        #expect(claims == 0)
        #expect(slot.request == nil)
    }

    @Test func onlyTheSoleVisibleBrowserCanClaimTheAdmittedPlayer() {
        let state = IsolatedAppState.make()
        let origin = UUID()
        let other = UUID()
        let player = request()
        #expect(!state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))
        state.beginEmbeddedPlayerSession(player)
        #expect(!state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        #expect(!state.claimRetainedBrowserOrigin(windowID: other, sessionID: player.id))
        #expect(!state.claimRetainedBrowserOrigin(windowID: origin, sessionID: UUID()))
        state.markMainWindowDidReappearForPlayer(windowID: other)
        #expect(!state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))
        state.markMainWindowDidDisappearForPlayer(windowID: other)

        #expect(state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))
        #expect(state.isMainWindowSuppressedForPlayer)
        #expect(state.retainsBrowserOrigin(for: player.id))
        #expect(!state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))
    }

    @Test func returningOriginDoesNotTriggerOrphanedPlayerCleanup() {
        let state = IsolatedAppState.make()
        let origin = UUID()
        let player = request()
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        state.beginEmbeddedPlayerSession(player)
        #expect(state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))

        state.markMainWindowDidDisappearForPlayer(windowID: origin)
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        #expect(!state.shouldTerminatePlayerForMainWindowActivation())
        #expect(state.visibleMainWindowIDs == [origin])
        #expect(state.activePlayerSession?.id == player.id)

        state.markMainWindowDidReappearForPlayer(windowID: UUID())
        #expect(state.shouldTerminatePlayerForMainWindowActivation())
    }

    @Test func delayedOldCloseCannotClearNewOwnership() {
        let state = IsolatedAppState.make()
        let origin = UUID()
        let previous = request()
        let latest = request()
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        state.beginEmbeddedPlayerSession(previous)
        state.beginClosingPlayerSession(previous.id)
        #expect(!state.claimRetainedBrowserOrigin(windowID: origin, sessionID: previous.id))
        state.beginEmbeddedPlayerSession(latest)
        #expect(state.claimRetainedBrowserOrigin(windowID: origin, sessionID: latest.id))

        #expect(!state.releaseRetainedBrowserOrigin(for: previous.id))
        state.finishClosingPlayerSession(previous.id)
        #expect(state.retainsBrowserOrigin(for: latest.id))
        #expect(state.activePlayerSession?.id == latest.id)
        #expect(!state.isPlayerSessionClosing(previous.id))

        state.beginClosingPlayerSession(latest.id)
        state.releasePlayerResources(clearSession: true, sessionID: latest.id)
        #expect(state.activePlayerSession?.id == latest.id)
        #expect(state.releaseRetainedBrowserOrigin(for: latest.id))
        state.finishClosingPlayerSession(latest.id)
        #expect(state.activePlayerSession == nil)
        #expect(!state.isMainWindowSuppressedForPlayer)
        #expect(!state.isPlayerSessionClosing(latest.id))
    }

    @Test func clearedOriginDoesNotDisableLegacyMainWindowRecovery() {
        let state = IsolatedAppState.make()
        let origin = UUID()
        let player = request()
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        state.beginEmbeddedPlayerSession(player)
        #expect(state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id))
        state.clearMainWindowSuppressionForPlayer()
        #expect(!state.retainsBrowserOrigin(for: player.id))
        #expect(!state.releaseRetainedBrowserOrigin(for: player.id))

        state.beginMainWindowSuppressionForPlayer(sessionID: player.id)
        state.markMainWindowDidDisappearForPlayer(windowID: origin)
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        #expect(state.shouldTerminatePlayerForMainWindowActivation())
    }

    @Test func reactivationIsOnlyAvailableToTheOwningPlayer() {
        let state = IsolatedAppState.make()
        let origin = UUID()
        let player = request()
        var calls = 0
        state.markMainWindowDidReappearForPlayer(windowID: origin)
        state.beginEmbeddedPlayerSession(player)
        #expect(state.claimRetainedBrowserOrigin(windowID: origin, sessionID: player.id, reactivate: { calls += 1 }))

        #expect(state.browserReactivation(for: UUID()) == nil)
        let reactivate = state.browserReactivation(for: player.id)
        #expect(reactivate != nil)
        #expect(state.releaseRetainedBrowserOrigin(for: player.id))
        #expect(state.browserReactivation(for: player.id) == nil)
        reactivate?()
        #expect(calls == 1)
    }

    @Test func reconstructedEpisodeGuideCanConsumeTheExactReturnOnceAfterCloseFinishes() {
        let state = IsolatedAppState.make()
        let origin = DetailBrowserOrigin(context: state.relatedTitleNavigation.context(for: .search), entryID: nil)
        let other = DetailBrowserOrigin(context: state.relatedTitleNavigation.context(for: .discover), entryID: nil)
        let opening = UUID(), rebuilt = UUID()
        let player = episodeRequest()
        state.beginEmbeddedPlayerSession(player)
        state.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: player.id, mountID: opening)
        #expect(state.episodeGuideReturnID(for: origin, mountID: rebuilt) == nil)

        state.beginClosingPlayerSession(player.id)
        state.releaseClosingPlayerSessionIdentity(player.id)
        // An empty active slot is not enough during native teardown.
        #expect(state.activePlayerSession == nil)
        #expect(state.episodeGuideReturnID(for: origin, mountID: rebuilt) == nil)
        state.finishClosingPlayerSession(player.id)
        #expect(state.episodeGuideReturnID(for: origin, mountID: opening) == nil)
        #expect(state.episodeGuideReturnID(for: other, mountID: rebuilt) == nil)
        #expect(!state.consumeEpisodeGuideReturn(UUID(), for: origin, mountID: rebuilt))
        #expect(state.episodeGuideReturnID(for: origin, mountID: rebuilt) == player.id)
        #expect(state.consumeEpisodeGuideReturn(player.id, for: origin, mountID: rebuilt))
        #expect(!state.consumeEpisodeGuideReturn(player.id, for: origin, mountID: UUID()))
    }

    @Test func playbackTeardownAndDelayedBrowserPopKeepTheExactEpisodeGuide() {
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .search
        let player = episodeRequest()
        let preview = MediaPreview(id: player.mediaId, type: .series, title: "Exact guide",
                                   episodeId: player.episodeId, seasonNumber: 2, episodeNumber: 5)
        app.openSearchDetail(preview, initialAction: .browseEpisodes)
        let original = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        let context = app.relatedTitleNavigation.context(for: .search)
        let origin = DetailBrowserOrigin(context: context, entryID: nil)
        let departed = UUID(), restored = UUID()

        // Register only session identity. Never launch a window or decoder.
        app.beginEmbeddedPlayerSession(player)
        app.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: player.id, mountID: departed)
        app.beginMainWindowSuppressionForPlayer(sessionID: player.id)
        original.wrappedValue = nil
        #expect(app.searchDetailSelection == preview && app.searchDetailInitialAction == .browseEpisodes)
        app.beginClosingPlayerSession(player.id)
        app.releaseClosingPlayerSessionIdentity(player.id)
        let duringClose = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        original.wrappedValue = nil
        duringClose.wrappedValue = nil
        #expect(app.episodeGuideReturnID(for: origin, mountID: restored) == nil)
        #expect(app.searchDetailSelection == preview)
        app.clearMainWindowSuppressionForPlayer(sessionID: player.id)
        app.finishClosingPlayerSession(player.id)

        original.wrappedValue = nil
        duringClose.wrappedValue = nil
        #expect(app.searchDetailSelection == preview && app.searchDetailInitialAction == .browseEpisodes)
        #expect(app.relatedTitleNavigation.context(for: .search) == context)
        #expect(app.consumeEpisodeGuideReturn(player.id, for: origin, mountID: restored))
        #expect(!app.consumeEpisodeGuideReturn(player.id, for: origin, mountID: restored))
        #expect(app.searchDetailPlaybackRequest == nil && app.activePlayerSession == nil)

        app.popRetainedBrowserDetail(in: context)
        #expect(app.searchDetailSelection == nil && app.searchDetailInitialAction == .none)
    }

    @Test func playbackRetiresOldRootCallbacksWithoutRearmingAConsumedPlayRequest() throws {
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .search
        let preview = MediaPreview(id: "movie-fixture", type: .movie, title: "One-shot pick")
        app.openSearchDetail(preview, initialAction: .playBestCached)
        let request = try #require(app.searchDetailPlaybackRequest)
        #expect(request.claim(isCurrent: { true }))
        let original = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        let player = self.request()
        app.beginEmbeddedPlayerSession(player)
        original.wrappedValue = nil
        #expect(app.searchDetailPlaybackRequest === request)
        app.beginClosingPlayerSession(player.id)
        app.finishClosingPlayerSession(player.id)
        #expect(app.activePlayerSession == nil)

        original.wrappedValue = nil
        #expect(app.searchDetailSelection == preview && app.searchDetailPlaybackRequest === request)
        #expect(!request.claim(isCurrent: { true }))
        let rebuilt = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        rebuilt.wrappedValue = nil
        #expect(app.searchDetailSelection == nil && app.searchDetailPlaybackRequest == nil)
    }

    @Test func tabRoundTripRetiresOldCallbacksWithoutLosingLibraryOrCalendarTitles() {
        let app = IsolatedAppState.make(testHooks: .init())
        let preview = MediaPreview(id: "title-fixture", type: .movie, title: "Saved title")
        app.selectedTab = .library
        app.libraryDetailSelection = preview
        let oldLibrary = app.retainedBrowserDestination(.library, \.libraryDetailSelection)
        app.selectedTab = .calendar
        oldLibrary.wrappedValue = nil
        app.calendarDetailSelection = preview
        let oldCalendar = app.retainedBrowserDestination(.calendar, \.calendarDetailSelection)
        app.selectedTab = .library
        oldLibrary.wrappedValue = nil
        #expect(app.libraryDetailSelection == preview && app.calendarDetailSelection == preview)
        let library = app.retainedBrowserDestination(.library, \.libraryDetailSelection)
        library.wrappedValue = nil
        #expect(app.libraryDetailSelection == nil && app.calendarDetailSelection == preview)
        app.selectedTab = .calendar
        oldCalendar.wrappedValue = nil
        #expect(app.calendarDetailSelection == preview)
        let calendar = app.retainedBrowserDestination(.calendar, \.calendarDetailSelection)
        calendar.wrappedValue = nil
        #expect(app.calendarDetailSelection == nil)
    }

    private func northPier() -> DiscoverDetailRoute {
        DiscoverNavigationPolicy.browseRoute(for: MediaPreview(id: "north-pier", type: .movie, title: "North Pier"))
    }

    /// Home's page is not worked out again for a change of tab, so the bindings it made before
    /// one have to go on working after it, each on its own value and only while Home is pressed.
    @Test func homesBindingsMadeBeforeTwoChangesOfTabStillPopTheirOwnPage() {
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .discover
        app.discoverDetailRoute = northPier()
        let route = app.retainedBrowserDestination(.discover, \.discoverDetailRoute)
        app.selectedTab = .library
        route.wrappedValue = nil
        #expect(app.discoverDetailRoute == northPier(), "a title closed while another tab was pressed")
        app.selectedTab = .settings
        app.selectedTab = .discover
        route.wrappedValue = nil
        #expect(app.discoverDetailRoute == nil)

        app.discoverCollectionSelection = .trendingMovies
        let collection = app.retainedBrowserDestination(.discover, \.discoverCollectionSelection) {
            app.discoverCollectionDetailRoute == nil
        }
        app.selectedTab = .library
        collection.wrappedValue = nil
        #expect(app.discoverCollectionSelection == .trendingMovies, "a collection closed while another tab was pressed")
        app.selectedTab = .discover
        app.discoverCollectionDetailRoute = northPier()
        collection.wrappedValue = nil
        #expect(app.discoverCollectionSelection == .trendingMovies, "a collection left before the title over it")
        app.discoverCollectionDetailRoute = nil
        collection.wrappedValue = nil
        #expect(app.discoverCollectionSelection == nil)
    }

    /// A binding made while another tab is pressed is a hidden Home's, and works once Home is back.
    @Test func aBindingAHiddenHomeMadePopsOnlyWhenHomeIsPressed() {
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .library
        app.discoverDetailRoute = northPier()
        let hidden = app.retainedBrowserDestination(.discover, \.discoverDetailRoute)
        hidden.wrappedValue = nil
        #expect(app.discoverDetailRoute == northPier())
        app.selectedTab = .discover
        hidden.wrappedValue = nil
        #expect(app.discoverDetailRoute == nil)
    }

    /// What the change of tab used to guard: a Home taken away with a title over it may still
    /// send its Back when the next Home shows the same title. A player that came in between counts too.
    @Test func aHomeThatIsGoneCannotCloseTheTitleTheNextOneShows() {
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .discover
        app.discoverDetailRoute = northPier()
        let gone = app.retainedBrowserDestination(.discover, \.discoverDetailRoute)
        app.selectedTab = .library
        app.homeWasTakenAway()
        app.selectedTab = .discover
        gone.wrappedValue = nil
        #expect(app.discoverDetailRoute == northPier())

        let next = app.retainedBrowserDestination(.discover, \.discoverDetailRoute)
        let player = request()
        app.beginEmbeddedPlayerSession(player)
        next.wrappedValue = nil
        app.beginClosingPlayerSession(player.id)
        app.finishClosingPlayerSession(player.id)
        next.wrappedValue = nil
        #expect(app.discoverDetailRoute == northPier())
        app.retainedBrowserDestination(.discover, \.discoverDetailRoute).wrappedValue = nil
        #expect(app.discoverDetailRoute == nil)
    }

    /// What a page depends on by making its destination: Home not on the tab, and still on
    /// everything that has to renew the binding. Search, rebuilt with every visit, keeps the tab.
    @Test func homesBindingsAreNotRenewedByAChangeOfTabButByAPlayerAndATitle() {
        final class Heard: @unchecked Sendable { var count = 0 }
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .discover
        func hears(_ make: () -> Void, _ change: () -> Void) -> Bool {
            let heard = Heard()
            withObservationTracking(make) { heard.count += 1 }
            change()
            return heard.count > 0
        }
        func home() {
            _ = app.retainedBrowserDestination(.discover, \.discoverDetailRoute)
            _ = app.retainedBrowserDestination(.discover, \.discoverCollectionSelection)
        }
        func search() { _ = app.retainedBrowserDestination(.search, \.searchDetailSelection) }
        #expect(!hears(home) { app.selectedTab = .library })
        #expect(!hears(home) { app.selectedTab = .settings })
        #expect(!hears(home) { app.selectedTab = .discover })
        #expect(hears(search) { app.selectedTab = .search })
        #expect(hears(home) { app.discoverDetailRoute = northPier() })
        #expect(hears(home) { app.homeWasTakenAway() })
        let player = request()
        #expect(hears(home) { app.beginEmbeddedPlayerSession(player) })
        #expect(hears(home) {
            app.beginClosingPlayerSession(player.id)
            app.finishClosingPlayerSession(player.id)
        })
    }

    @Test func collectionKeepsItsParentAcrossTitleAndRelatedBackThenAllowsItsOwnPop() throws {
        let app = IsolatedAppState.make(testHooks: .init())
        app.selectedTab = .discover
        app.discoverCollectionSelection = .trendingMovies
        let collection = app.retainedBrowserDestination(.discover, \.discoverCollectionSelection) {
            app.discoverCollectionDetailRoute == nil
        }
        let title = MediaPreview(id: "collection-fixture", type: .movie, title: "Collection title")
        app.discoverCollectionDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title)
        let route = app.retainedBrowserDestination(.collection, \.discoverCollectionDetailRoute)
        let context = app.relatedTitleNavigation.context(for: .collection)
        let related = MediaPreview(id: "related-fixture", type: .movie, title: "Related title")
        let pushed = app.relatedTitleNavigation.push(related, in: context, after: nil)
        #expect(pushed)
        let child = try #require(app.relatedTitleNavigation.child(in: context, of: nil))

        route.wrappedValue = nil
        collection.wrappedValue = nil
        app.popRetainedBrowserDetail(in: context)
        #expect(app.discoverCollectionSelection == .trendingMovies)
        #expect(app.discoverCollectionDetailRoute?.preview == title)
        #expect(app.relatedTitleNavigation.child(in: context, of: nil) == child)
        let popped = app.relatedTitleNavigation.popLeaf(child.id, in: context)
        #expect(popped)
        app.popRetainedBrowserDetail(in: context)
        #expect(app.discoverCollectionDetailRoute == nil && app.discoverCollectionSelection == .trendingMovies)
        collection.wrappedValue = nil
        #expect(app.discoverCollectionSelection == nil)

        app.discoverCollectionSelection = .trendingMovies
        collection.wrappedValue = nil
        #expect(app.discoverCollectionSelection == .trendingMovies)
    }

    @Test(arguments: [true, false])
    func onlyTheEpisodeGuideSourcePanelRestoresTheGuideAfterItsSessionCloses(fromGuide: Bool) throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let app = AppState(database: database, secretStore: TestSecretStore())
        let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search), entryID: nil)
        let player = episodeRequest()
        let selection = DetailPrimaryPlaybackIdentity(mediaID: player.mediaId, type: .series, episodeID: player.episodeId,
            checkpointID: "episode-resume", checkpointDate: Date(timeIntervalSince1970: 1_000), revision: 4)
        let panel = DetailSourcePanelPresentation(identity: selection, returnsToEpisodeGuide: fromGuide)
        let departing = UUID(), rebuilt = UUID()
        #expect(panel.owns(panel, selection: selection))
        #expect(app.episodeGuideReturnID(for: origin, mountID: rebuilt) == nil)

        // Exercise the browser-origin lifecycle only; no player window,
        // decoder, provider lookup or transport is started.
        app.beginEmbeddedPlayerSession(player)
        if panel.returnsToEpisodeGuide {
            app.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: player.id, mountID: departing)
        }
        app.beginClosingPlayerSession(player.id)
        app.releaseClosingPlayerSessionIdentity(player.id)
        #expect(app.episodeGuideReturnID(for: origin, mountID: rebuilt) == nil)
        app.finishClosingPlayerSession(player.id)
        #expect(app.episodeGuideReturnID(for: origin, mountID: departing) == nil)
        #expect(app.episodeGuideReturnID(for: origin, mountID: rebuilt) == (fromGuide ? player.id : nil))
        #expect(app.consumeEpisodeGuideReturn(player.id, for: origin, mountID: rebuilt) == fromGuide)
        #expect(!app.consumeEpisodeGuideReturn(player.id, for: origin, mountID: rebuilt))
    }

    @Test func aClosedSourcePanelCannotApplyItsEpisodeGuideOriginToANewerPresentation() {
        let exact = DetailPrimaryPlaybackIdentity(mediaID: "series-fixture", type: .series, episodeID: "s02-e05",
            checkpointID: nil, checkpointDate: nil, revision: 4)
        let different = DetailPrimaryPlaybackIdentity(mediaID: exact.mediaID, type: .series, episodeID: "s03-e05",
            checkpointID: nil, checkpointDate: nil, revision: 5)
        let movie = DetailPrimaryPlaybackIdentity(mediaID: "movie-fixture", type: .movie, episodeID: nil,
            checkpointID: nil, checkpointDate: nil, revision: 5)
        let old = DetailSourcePanelPresentation(identity: exact, returnsToEpisodeGuide: true)
        let new = DetailSourcePanelPresentation(identity: exact, returnsToEpisodeGuide: false)
        #expect(old.returnsToEpisodeGuide && !new.returnsToEpisodeGuide)
        #expect(!old.owns(nil, selection: exact))
        #expect(!old.owns(new, selection: exact))
        #expect(!old.owns(old, selection: different))
        #expect(!DetailSourcePanelPresentation(identity: movie, returnsToEpisodeGuide: true).returnsToEpisodeGuide)
        #expect(new.owns(new, selection: exact))
    }

    @Test func retainedEpisodeGuideDoesNotPublishAFallbackScrollRequest() {
        let state = IsolatedAppState.make()
        let origin = DetailBrowserOrigin(context: state.relatedTitleNavigation.context(for: .discover), entryID: nil)
        let browserWindow = UUID()
        let player = episodeRequest()
        state.markMainWindowDidReappearForPlayer(windowID: browserWindow)
        state.beginEmbeddedPlayerSession(player)
        state.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: player.id, mountID: UUID())
        #expect(state.claimRetainedBrowserOrigin(windowID: browserWindow, sessionID: player.id))

        state.beginClosingPlayerSession(player.id)
        #expect(state.releaseRetainedBrowserOrigin(for: player.id))
        state.finishClosingPlayerSession(player.id)
        #expect(state.activePlayerSession == nil)
        #expect(state.episodeGuideReturnID(for: origin, mountID: UUID()) == nil)
    }

    @Test func freshRootOrRelatedBranchCannotConsumeAnOldGuideReturn() throws {
        let state = IsolatedAppState.make()
        let context = state.relatedTitleNavigation.context(for: .search)
        let preview = MediaPreview(id: "series-fixture", type: .series, title: "Fixture Series")
        let opened = state.relatedTitleNavigation.push(preview, in: context, after: nil)
        #expect(opened)
        let child = try #require(state.relatedTitleNavigation.child(in: context, of: nil))
        let origin = DetailBrowserOrigin(context: context, entryID: child.id)
        let player = episodeRequest()
        state.beginEmbeddedPlayerSession(player)
        state.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: player.id, mountID: UUID())
        state.beginClosingPlayerSession(player.id)
        state.finishClosingPlayerSession(player.id)
        #expect(state.episodeGuideReturnID(for: origin, mountID: UUID()) == player.id)

        let popped = state.relatedTitleNavigation.popLeaf(child.id, in: context)
        let reopened = state.relatedTitleNavigation.push(preview, in: context, after: nil)
        #expect(popped && reopened)
        let sameTitle = try #require(state.relatedTitleNavigation.child(in: context, of: nil))
        #expect(state.episodeGuideReturnID(for: origin, mountID: UUID()) == nil)
        #expect(state.episodeGuideReturnID(for: .init(context: context, entryID: sameTitle.id), mountID: UUID()) == nil)
        state.relatedTitleNavigation.reset(.search)
        let fresh = state.relatedTitleNavigation.context(for: .search)
        #expect(state.episodeGuideReturnID(for: .init(context: fresh, entryID: nil), mountID: UUID()) == nil)
    }

    @Test func delayedCloseCannotRestoreTheGuideDuringOrAfterAReplacementSession() {
        let state = IsolatedAppState.make()
        let origin = DetailBrowserOrigin(context: state.relatedTitleNavigation.context(for: .calendar), entryID: nil)
        let previous = episodeRequest()
        let latest = request()
        state.beginEmbeddedPlayerSession(previous)
        state.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: previous.id, mountID: UUID())
        state.beginClosingPlayerSession(previous.id)
        state.beginEmbeddedPlayerSession(latest)
        state.finishClosingPlayerSession(previous.id)
        #expect(state.activePlayerSession?.id == latest.id)
        // This is a movie rather than an episode.
        state.rememberEpisodeGuidePlaybackOrigin(origin, sessionID: latest.id, mountID: UUID())
        state.beginClosingPlayerSession(latest.id)
        state.finishClosingPlayerSession(latest.id)
        #expect(state.episodeGuideReturnID(for: origin, mountID: UUID()) == nil)
    }

    private func episodeRequest() -> PlayerSessionRequest {
        PlayerSessionRequest(stream: Fixtures.stream(fileName: "Episode.mp4"),
            mediaTitle: "Fixture Series", mediaId: "series-fixture", episodeId: "s02-e05")
    }

    private func request() -> PlayerSessionRequest {
        PlayerSessionRequest(stream: Fixtures.stream(fileName: "Movie.mp4"), mediaTitle: "Movie", mediaId: "movie")
    }
}
