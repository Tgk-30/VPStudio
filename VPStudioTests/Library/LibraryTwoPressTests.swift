#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Two presses on one Library tile, its poster and its episode button, before the title page has covered
/// them. The later press is what the viewer wants, whichever it is. The press driver could not check this
/// in the app (walk of candidate 93): it finds nothing on a covered page. What the page was opened to do
/// is read from what its destination was handed, not from words on it: every series page says "Episodes".
@MainActor
@Suite("Library two presses", .serialized)
struct LibraryTwoPressTests {
    enum Press: Sendable { case poster, guide }
    /// `sliding`: the second press comes once the first one's page is on its way in, not before.
    nonisolated static let cases: [(presses: [Press], sliding: Bool)] = [
        ([.poster], false), ([.guide], false),
        ([.poster, .guide], false), ([.guide, .poster], false),
        ([.poster, .guide], true), ([.guide, .poster], true)
    ]

    @Test(.timeLimit(.minutes(1)), arguments: cases)
    func theLaterPressDecidesWhatOpens(presses: [Press], sliding: Bool) async throws {
        let database = IsolatedAppState.migratedDatabase(label: "two-press")
        let show = MediaItem(id: "series-tmdb-420", type: .series, title: "Orbit", tmdbId: 420)
        let episode = Episode(id: "420-s2e6", mediaId: show.id, seasonNumber: 2, episodeNumber: 6)
        try await database.saveMediaItem(show)
        try await database.addToLibraryIfMissing(mediaId: show.id, listType: .watchlist)
        try await database.saveWatchHistory(.init(id: "saved", mediaId: show.id, episodeId: episode.id, title: show.title,
            progress: 327, duration: 1200, watchedAt: Date(timeIntervalSince1970: 1_750_000_000), isCompleted: false),
            catalogEpisode: episode)
        let state = IsolatedAppState.make(database: database)
        state.selectedTab = .library
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { LibraryView() }
            .environment(state)
            .environment(\.scenePhase, .active)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.metadataSession, NoNetworkHarness.session())
            .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_100, height: 1_200)
        defer { host.close() }

        func button(_ matches: (String) -> Bool) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityTraits.contains(.button) && matches($0.accessibilityLabel ?? "")
            }
        }
        let guideName = "Orbit, season 2, episode 6"
        func poster() -> NSObject? { button { $0.hasPrefix("Orbit") && $0 != guideName && !$0.contains("episode") } }
        func guide() -> NSObject? { button { $0 == guideName } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { poster() != nil && guide() != nil },
                     "\(host.accessibleText())")
        // Both are found before the first press, as a finger already on its way has its target.
        let tile: [Press: NSObject] = [.poster: try #require(poster()), .guide: try #require(guide())]
        func stack(_ controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            return controller as? UINavigationController ?? controller.children.lazy.compactMap(stack).first
        }
        let navigation = try #require(stack(host.rootView.window?.rootViewController))
        try #require(navigation.viewControllers.count == 1)
        OpenTitlePage.handedOver[show.id] = nil
        #expect(try #require(tile[presses[0]]).accessibilityActivate())
        if presses.count > 1 {
            if sliding {
                let late = ContinuousClock.now + .seconds(5)
                while navigation.viewControllers.count == 1, ContinuousClock.now < late { try await Task.sleep(for: .milliseconds(1)) }
                try #require(navigation.viewControllers.count == 2, "the first press opened nothing")
                try #require(navigation.transitionCoordinator != nil, "the page was already in place, so nothing was tested")
            }
            #expect(try #require(tile[presses[1]]).accessibilityActivate(), "the second press was refused")
        }

        let wanted: DetailInitialAction = presses.last == .guide ? .browseEpisodes : .none
        // And the page on screen is that one: handing over the last action would not show a first page that stayed.
        let title = wanted == .browseEpisodes ? "Episodes" : show.title
        func shown() -> String? { navigation.topViewController?.navigationItem.title }
        func handed() -> DetailInitialAction? { OpenTitlePage.handedOver[show.id]?.action }
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            navigation.viewControllers.count == 2 && navigation.transitionCoordinator == nil && handed() == wanted && shown() == title
        }
        // And it stays so: nothing that arrives later turns the page into the other one.
        try await Task.sleep(for: .milliseconds(600))
        let label = "\(presses) sliding=\(sliding)"
        #expect(state.libraryDetailInitialAction == wanted, "\(label): the last press was lost")
        #expect(state.libraryDetailSelection?.id == show.id)
        #expect(state.libraryDetailSelection?.episodeNumber == (wanted == .browseEpisodes ? 6 : nil), "\(label)")
        #expect(handed() == wanted, "\(label): the page was handed \(String(describing: handed()))")
        #expect(shown() == title, "\(label): the page on screen is \(shown() ?? "without a title")")
        #expect(navigation.viewControllers.count == 2, "\(label): \(navigation.viewControllers.count) pages")
    }
}
#endif
