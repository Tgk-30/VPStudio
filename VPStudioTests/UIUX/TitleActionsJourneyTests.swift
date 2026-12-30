import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
private struct ActionsTitleStub: DetailMetadataProviding {
    var detailLookupPreference: DetailMetadataLookupPreference { .providerIDOrStableID }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: id, type: type, title: "Actions Fixture", year: 2026, posterPath: nil, backdropPath: nil,
                  overview: "A test summary.", genres: [], imdbRating: nil, runtime: 100, status: nil,
                  tmdbId: 5_901, lastFetched: nil)
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: 1, totalPages: 0, totalResults: 0)
    }
}

/// Journey J20: Rate opened an 800 × 870 sheet holding two thumbs and Save; after Mark
/// Watched a small grey "Marked as watched." appeared far below, and the button read
/// "Clear Watched Mark". Mounted title page, isolated store, stub catalogue.
@MainActor
@Suite("Title actions journey", .serialized)
struct TitleActionsJourneyTests {
    @Test func rateIsAThumbsMenuThatSavesAndWatchedNeedsNoExtraLine() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in ActionsTitleStub() })
        let preview = MediaPreview(id: "movie-tmdb-5901", type: .movie, title: "Actions Fixture", tmdbId: 5_901)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_200, height: 1_000)
        defer { host.close(); viewModel.cancelInFlightWork() }
        func button(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { button("Mark Watched") != nil },
                     "\(host.accessibleText())")
        #expect(button("Rate title") != nil, "\(host.accessibleText())")

        // Choosing Like saves at once (no sheet, no Save step).
        viewModel.startQuickRating(1)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { viewModel.currentFeedbackValue == 1 })
        let saved = try await state.database.fetchLatestTasteRating(mediaId: "movie-tmdb-5901")
        #expect(saved?.feedbackValue == 1)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { button("Edit rating") != nil }, "\(host.accessibleText())")
        viewModel.startQuickRating(nil)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { viewModel.currentFeedbackValue == nil })

        // Mark Watched changes the control itself; no grey confirmation line.
        try #require(button("Mark Watched")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { button("Mark Unwatched") != nil },
                "\(host.accessibleText())")
        #expect(!host.accessibleText().contains { $0.contains("Marked as watched") }, "\(host.accessibleText())")
        // J23: an episode card shows its watch state only when watched or in progress.
        #expect(SeriesDetailPresentationPolicy.episodeCardShowsWatchState(.watched)
                && SeriesDetailPresentationPolicy.episodeCardShowsWatchState(.inProgress)
                && !SeriesDetailPresentationPolicy.episodeCardShowsWatchState(.notWatched))
        #expect(SeriesRateControlPolicy.thumbGlyph(value: 1) == "hand.thumbsup.fill"
                && SeriesRateControlPolicy.thumbGlyph(value: 0) == "hand.thumbsdown.fill")
    }
}
#endif
