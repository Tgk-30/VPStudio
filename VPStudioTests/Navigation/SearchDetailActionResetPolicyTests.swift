import Foundation
import SwiftUI
import Testing
@testable import VPStudio

// MARK: - BUG 7 regression coverage
//
// On the Search tab, using "Play" on an AI Pick sets
// `appState.searchDetailInitialAction = .playBestCached` then pushes detail. Pressing
// Back must reset the companion action — otherwise a SUBSEQUENT plain row tap inherits
// the stale `.playBestCached` and auto-plays instead of opening Detail normally
// (regression from the one-tap-play work, f62f2e8).
//
// AppState owns the reset so both explicit Back and an accepted SwiftUI pop
// clear the playback intent. Use the same binding as the real browser.

@Suite("Search Detail Action Reset Policy")
struct SearchDetailActionResetPolicyTests {

    @Test
    func clearingSelectionResetsActionToNone() {
        let resolved = SearchDetailActionResetPolicy.resolvedAction(
            forNewSelection: nil,
            intendedAction: .playBestCached
        )
        #expect(resolved == .none)
    }

    @Test
    func clearingSelectionResetsEvenWhenAlreadyNone() {
        let resolved = SearchDetailActionResetPolicy.resolvedAction(
            forNewSelection: nil,
            intendedAction: .none
        )
        #expect(resolved == .none)
    }

    @Test
    func nonNilSelectionPreservesPlayBestCached() {
        let preview = MediaPreview(id: "tt-ai-pick", type: .movie, title: "AI Pick")
        let resolved = SearchDetailActionResetPolicy.resolvedAction(
            forNewSelection: preview,
            intendedAction: .playBestCached
        )
        #expect(resolved == .playBestCached)
    }

    @Test
    func nonNilSelectionPreservesNoneForPlainTap() {
        let preview = MediaPreview(id: "tt-plain", type: .movie, title: "Plain Result")
        let resolved = SearchDetailActionResetPolicy.resolvedAction(
            forNewSelection: preview,
            intendedAction: .none
        )
        #expect(resolved == .none)
    }
}

// MARK: - Runtime contract through the navigation binding

@Suite("Search Detail Action Reset - Runtime Contract", .serialized)
@MainActor
struct SearchDetailActionResetRuntimeTests {
    private func makeSearchState() -> AppState {
        let app = AppState(testHooks: .init())
        app.selectedTab = .search
        return app
    }

    @Test
    func backNavigationViaBindingResetsStaleAction() {
        let app = makeSearchState()
        let pick = MediaPreview(id: "tt-ai", type: .movie, title: "AI Pick")
        app.openSearchDetail(pick, initialAction: .playBestCached)
        let binding = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        #expect(binding.wrappedValue == pick)
        #expect(app.searchDetailPlaybackRequest != nil)
        binding.wrappedValue = nil
        #expect(app.searchDetailSelection == nil)
        #expect(app.searchDetailInitialAction == .none && app.searchDetailPlaybackRequest == nil)
    }

    @Test
    func plainTapAfterBackNavigationDoesNotInheritStaleAction() {
        let app = makeSearchState()
        app.openSearchDetail(MediaPreview(id: "tt-ai", type: .movie, title: "AI Pick"), initialAction: .playBestCached)
        let binding = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        binding.wrappedValue = nil
        #expect(app.searchDetailInitialAction == .none)
        let plain = MediaPreview(id: "tt-plain", type: .series, title: "Plain Result")
        binding.wrappedValue = plain
        #expect(app.searchDetailSelection == nil)
        app.openSearchDetail(plain, initialAction: .none)
        #expect(app.searchDetailSelection == plain)
        #expect(app.searchDetailInitialAction == .none && app.searchDetailPlaybackRequest == nil)
    }

    @Test func visitingDownloadsDoesNotDismissSearchOrReissuePlay() {
        let app = makeSearchState()
        let series = MediaPreview(id: "fixture", type: .series, title: "Series")
        app.openSearchDetail(series, initialAction: .browseEpisodes)
        let previous = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        app.selectedTab = .downloads
        previous.wrappedValue = nil
        app.selectedTab = .search
        previous.wrappedValue = nil
        let restored = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        #expect(restored.wrappedValue == series)
        #expect(app.searchDetailInitialAction == .browseEpisodes)
        #expect(app.searchDetailPlaybackRequest == nil)
        restored.wrappedValue = nil
        #expect(app.searchDetailSelection == nil)
    }

    @Test
    func staleNilCannotClearAnIdenticalSearchTitleReopenedWithDifferentIntent() {
        let app = makeSearchState()
        let title = MediaPreview(id: "tt-series", type: .series, title: "Series")
        app.openSearchDetail(title, initialAction: .browseEpisodes)
        let earlier = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        let earlierContext = app.relatedTitleNavigation.context(for: .search)

        app.openSearchDetail(title, initialAction: .playBestCached)
        let replacement = app.searchDetailPlaybackRequest
        #expect(replacement != nil)
        earlier.wrappedValue = nil
        app.popRetainedBrowserDetail(in: earlierContext)
        #expect(app.searchDetailSelection == title && app.searchDetailInitialAction == .playBestCached)
        #expect(app.searchDetailPlaybackRequest === replacement)

        app.popRetainedBrowserDetail(in: app.relatedTitleNavigation.context(for: .search))
        #expect(app.searchDetailSelection == nil)
        #expect(app.searchDetailInitialAction == .none && app.searchDetailPlaybackRequest == nil)
    }
}
