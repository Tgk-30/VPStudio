import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
private struct RelatedStub: DetailMetadataProviding {
    var detailLookupPreference: DetailMetadataLookupPreference { .providerIDOrStableID }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: id, type: type, title: "Origin Fixture", year: 2026, posterPath: nil, backdropPath: nil,
                  overview: "A test summary.", genres: [], imdbRating: nil, runtime: 100, status: nil,
                  tmdbId: 6_001, lastFetched: nil)
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: 1, totalPages: 0, totalResults: 0)
    }
}

/// Journey J36: the end of a film offered Replay and Close only. The finished screen now shows
/// the title page's own More Like This (three posters) and "Back to title"; no autoplay.
@MainActor
@Suite("Finished screen More Like This", .serialized)
struct FinishedMoreLikeThisTests {
    private let titles = (1...4).map { MediaPreview(id: "movie-tmdb-\(6_100 + $0)", type: .movie, title: "Related \($0)") }

    @Test func aListShowsThreePostersAndATapOpensThatTitle() async throws {
        let list = try #require(PlayerMoreLikeThis(originTitleID: "movie-tmdb-6001", titles: titles))
        #expect(list.titles.count == 3)
        #expect(PlayerMoreLikeThis(originTitleID: "x", titles: []) == nil)
        var opened: [MediaPreview] = []
        var closes = 0
        let header = PlayerFinishedWatchingDockHeader(title: "Origin Fixture", episodeTitle: nil, onClose: { closes += 1 },
            moreLikeThis: list.titles, onOpenTitle: { opened.append($0) })
        let host = SwiftUIViewDiagnosticHost.LiveHost(header.padding(16).environment(\.colorScheme, .dark)
            .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 700, height: 400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("More Like This") },
                     "\(host.accessibleText())")
        let text = host.accessibleText()
        for title in list.titles { #expect(text.contains(title.title), "\(title.title) missing: \(text)") }
        #expect(!text.contains("Related 4"))
        try #require(host.activate("Related 2"))
        #expect(opened.map(\.id) == ["movie-tmdb-6102"])
        try #require(host.activate("Back to title"))
        #expect(closes == 1)
    }

    /// Journey J45: the posters sat small at the dock's lower left with cut titles. They now use the
    /// cast-photo size and spread across the dock's width, with Back to title and Close at the right.
    @Test func thePostersSpreadAcrossTheDockAtCastPhotoSize() async throws {
        let long = ["Spider-Man: No Way Home", "The Amazing Spider-Man", "Ant-Man and the Wasp: Quantumania"].enumerated().map {
            MediaPreview(id: "movie-tmdb-\(6_200 + $0.offset)", type: .movie, title: $0.element)
        }
        let header = PlayerFinishedWatchingDockHeader(title: "Spider-Man: Brand New Day", episodeTitle: nil, onClose: {},
            moreLikeThis: long, onOpenTitle: { _ in })
        let width: CGFloat = 900
        let host = SwiftUIViewDiagnosticHost.LiveHost(header.frame(width: width).padding(16).environment(\.colorScheme, .dark)
            .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: width + 32, height: 500)
        defer { host.close() }
        let root = host.rootView
        let origin = root.accessibilityFrame.origin
        func frame(_ label: String) -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(root).first { $0.accessibilityLabel == label }?
                .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frame(long[2].title) != nil }, "\(host.accessibleText())")
        let posters = try long.map { try #require(frame($0.title)) }
        print("QA_FINISHED_POSTERS \(posters)")
        for poster in posters { #expect(poster.width >= PlayerFinishedMoreLikeThis.posterSize.width, "\(poster)") }
        #expect(posters[2].minX > width * 0.55, "the posters bunch at the left: \(posters)")
        let back = try #require(frame("Back to title"))
        #expect(back.minX > width * 0.5, "Back to title is not at the right: \(back)")
    }

    /// U33: with the dock over the picture the card is short, and it dropped the row. Heights are
    /// the policy's own for a 1280 x 720 window at each text size and for a 640 x 360 one.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [CGSize(width: 1_280, height: 720), CGSize(width: 640, height: 360)])
    func theRowIsReachableWithTheDockOverThePicture(size: DynamicTypeSize, window: CGSize) async throws {
        let largest = size.isAccessibilitySize
        let place = PlayerFinishedWatchingPolicy.placement(container: window, titleChromeHeight: largest ? 140 : 96,
            deckHeight: largest ? 215 : 150, dockPadding: 20, reservesOverlayDock: true, accessibility: largest, canDetach: false)
        var opened: [String] = []
        var replays = 0
        let card = PlayerFinishedWatchingView(title: "Spider-Man: Brand New Day", episodeTitle: nil, posterURL: nil,
            maximumHeight: place.maximumHeight, onReplay: { replays += 1 }, onClose: {},
            moreLikeThis: Array(titles.prefix(3)), onOpenTitle: { opened.append($0.id) })
            .frame(width: place.width, height: place.maximumHeight)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
        let host = SwiftUIViewDiagnosticHost.LiveHost(card, width: place.width, height: place.maximumHeight)
        defer { host.close() }
        func frame(_ label: String) -> CGRect? {
            let origin = host.rootView.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == label }?
                .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frame("Related 3") != nil },
                     "\(size) \(place): \(host.accessibleText())")
        let bounds = host.rootView.bounds.insetBy(dx: -1, dy: -1)
        for label in ["Replay", "Back to title", "Close player"] {
            let button = try #require(frame(label))
            #expect(bounds.contains(button) && button.height >= 60 && button.width >= 60, "\(label) at \(button) in \(bounds)")
        }
        let rows = try ["Related 1", "Related 2", "Related 3"].map { try #require(frame($0)) }
        print("QA_FINISHED_CARD_ROW \(size) \(window) height=\(place.maximumHeight) rows=\(rows)")
        for row in rows { #expect(row.height >= 59.5 && row.minX >= 0 && row.maxX <= place.width, "\(row)") }
        // In an ordinary window at the ordinary size nothing needs scrolling.
        if !largest, window.width > 1_000 { for row in rows { #expect(bounds.contains(row), "\(row) in \(bounds)") } }
        try #require(host.activate("Related 3"))
        #expect(opened == ["movie-tmdb-6103"] && replays == 0)
    }

    @Test func thePostersAreWhole() {
        for size in [PlayerFinishedMoreLikeThis.posterSize, PlayerFinishedMoreLikeThis.compactPosterSize] {
            #expect(abs(size.width / size.height - 2.0 / 3) < 0.001, "\(size) crops a 2:3 poster")
        }
    }

    @Test func withoutAListOnlyBackToTitleIsAdded() async throws {
        let header = PlayerFinishedWatchingDockHeader(title: "Home Video", episodeTitle: nil, onClose: {})
        let host = SwiftUIViewDiagnosticHost.LiveHost(header.padding(16), width: 700, height: 300)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Back to title") },
                     "\(host.accessibleText())")
        #expect(!host.accessibleText().contains("More Like This"), "\(host.accessibleText())")
    }

    /// Journey J67: a film started from Home has no title page behind the player, so
    /// "Back to title" isn't offered; Close is, and pressing it closes.
    @Test func aFilmNotStartedFromItsTitlePageSaysClose() async throws {
        var closed = 0
        let header = PlayerFinishedWatchingDockHeader(title: "Home Video", episodeTitle: nil, onClose: { closed += 1 },
                                                      returnsToTitle: false)
        let host = SwiftUIViewDiagnosticHost.LiveHost(header.padding(16), width: 700, height: 300)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Close player") },
                     "\(host.accessibleText())")
        #expect(!host.accessibleText().contains("Back to title"), "\(host.accessibleText())")
        try #require(host.activate("Close player"))
        #expect(closed == 1)
    }

    /// The route request is taken by the title page the player came from, through its own More Like This route.
    @Test func theOriginTitlePageOpensTheChosenTitle() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in RelatedStub() })
        let preview = MediaPreview(id: "movie-tmdb-6001", type: .movie, title: "Origin Fixture", tmdbId: 6_001)
        var related: [MediaPreview] = []
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, onSelectRelatedTitle: { related.append($0) },
                       initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_200, height: 900)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try await Task.sleep(for: .milliseconds(800))
        state.pendingPlayerRelatedTitle = PlayerRelatedTitleRoute(originTitleID: "movie-tmdb-9999", title: titles[0])
        try await Task.sleep(for: .milliseconds(300))
        #expect(related.isEmpty, "another page's request was taken")
        state.pendingPlayerRelatedTitle = PlayerRelatedTitleRoute(originTitleID: preview.id, title: titles[1])
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { related.map(\.id) == [titles[1].id] }, "\(related)")
        #expect(state.pendingPlayerRelatedTitle == nil)
    }
}
#endif
