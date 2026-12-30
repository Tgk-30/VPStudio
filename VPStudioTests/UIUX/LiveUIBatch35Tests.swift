import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// Live-data review, candidate 35: Home's return position, the title-page
/// failure card, the optional OMDb status, banner/title-page agreement and
/// search ranking.
@MainActor
@Suite("Live UI batch 35", .serialized)
struct LiveUIBatch35Tests {
    @Test func returningToTheLeadingShelfScrollsToHomesTopAnchor() {
        let sections: [DiscoverHomeSection] = [.heading, .featured, .services, .catalog("top")]
        #expect(DiscoverHomeViewportRetention.scrollAnchor(for: .featured, sections: sections) == .heading)
        #expect(DiscoverHomeViewportRetention.scrollAnchor(for: .services, sections: sections) == .services)
        #expect(DiscoverHomeViewportRetention.scrollAnchor(for: .catalog("top"), sections: sections) == .catalog("top"))
    }

    @Test func aTitleThatCannotLoadShowsOneFailureCardNotASpinner() async throws {
        let database = try DatabaseManager(inMemoryNamed: "failure-card-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state,
                                        metadataConfigurationProviderFactory: { _ in UnconfiguredDetailMetadataProvider() },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let preview = MediaPreview(id: "movie-tmdb-4246", type: .movie, title: "Failure Fixture", tmdbId: 4246)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_200)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("This title couldn’t open")
        }, "\(host.accessibleText())")
        #expect(DetailCatalogSetupPolicy.showsFailureCard(viewModel))
        let text = host.accessibleText()
        #expect(text.contains("Try Again"), "\(text)")
        #expect(!text.contains { $0.contains("Checking saved position") }, "\(text)")
        #expect(!text.contains { $0.contains("Detail Error") }, "\(text)")
    }

    @Test func aPosterSpeaksTitleThenTypeAndYearThenRating() {
        let preview = MediaPreview(id: "movie-omdb-tt0000001", type: .movie, title: "Order Fixture", year: 2024,
                                   imdbRating: 8.2)
        let text = SwiftUIViewDiagnosticHost.accessibleText(MediaCardView(item: preview), width: 300, height: 520)
        #expect(!text.contains { $0.hasPrefix("IMDb rating") }, "\(text)")
        #expect(text.contains("Movie · 2024, IMDb rating 8.2 out of 10"), "\(text)")
        let titleIndex = text.firstIndex(of: "Order Fixture")
        let factsIndex = text.firstIndex(of: "Movie · 2024, IMDb rating 8.2 out of 10")
        #expect(titleIndex != nil && factsIndex != nil && titleIndex! < factsIndex!, "\(text)")
    }

    /// No status codes, requests or provider error text in viewer copy (candidate 49).
    @Test func theFailureCardNamesTheProblemWithoutTheRequest() {
        let message = DetailLoadFailureCard.message(
            for: .unknown("Catalog failed: HTTP 503 from https://api.example.invalid/3/movie/1?page=1"))
        #expect(message == "Its details couldn’t be loaded right now. Try again in a moment.")
        let server = DetailLoadFailureCard.message(for: .network(.server(statusCode: 200, message: "Error getting data.")))
        #expect(!server.contains("200") && !server.contains("Error getting data") && !server.contains("Server error"))
        #expect(DetailLoadFailureCard.message(for: .network(.offline)).contains("offline"))
    }

    private func episode(_ number: Int, _ title: String?, id: String) -> Episode {
        Episode(id: id, mediaId: "series-omdb-tt1", seasonNumber: 1, episodeNumber: number, title: title,
                overview: nil, airDate: nil, stillPath: nil, runtime: 28)
    }

    @Test func anOMDbPlaceholderRowGivesWayToTheRealEpisode() {
        let rows = [episode(1, "Episode #1.1", id: "p1"), episode(1, "System", id: "r1"),
                    episode(2, "Episode #1.2", id: "p2"), episode(3, "Hands", id: "r3")]
        let kept = MetadataEpisodeDetailPolicy.withoutPlaceholderDuplicates(rows).map(\.id)
        // Only the placeholder that shares a number with a real row goes.
        #expect(kept == ["r1", "p2", "r3"])
        #expect(MetadataEpisodeDetailPolicy.isPlaceholderTitle("Episode #12.3"))
        #expect(!MetadataEpisodeDetailPolicy.isPlaceholderTitle("Episode #1.1: The Return"))
        #expect(!MetadataEpisodeDetailPolicy.isPlaceholderTitle(nil))
    }

    @Test func anOptionalKeyIsNotSomethingThePageWaitsFor() {
        #expect(MetadataSettingsPolicy.missingKeyStatus(isOptional: true) == "No key saved (optional)")
        #expect(MetadataSettingsPolicy.missingKeyStatus(isOptional: false) == "Add an API key to continue")
    }

    @Test func theBannerTakesTheTitlePagesSynopsisRuntimeAndGenres() {
        let banner = FeaturedTitleDetails(titleID: "movie-tmdb-1", type: .movie, overview: "TMDB synopsis",
                                          genres: ["Science Fiction"], runtimeMinutes: 151)
        let page = MediaItem(id: "movie-omdb-tt1", type: .movie, title: "Dune", overview: "OMDb plot",
                             genres: ["Action", "Adventure"], runtime: 150)
        let aligned = MetadataFeaturedDetailPolicy.aligned(banner, toPage: page)
        #expect(aligned.overview == "OMDb plot" && aligned.runtimeMinutes == 150 && aligned.genres == ["Action", "Adventure"])
        let sparse = MediaItem(id: "movie-omdb-tt1", type: .movie, title: "Dune")
        #expect(MetadataFeaturedDetailPolicy.aligned(banner, toPage: sparse) == banner)
    }

    private func preview(_ title: String, _ id: String, year: Int? = 2020, type: MediaType = .movie) -> MediaPreview {
        MediaPreview(id: id, type: type, title: title, year: year)
    }

    @Test func titleWordMatchesRankAboveRowsThatMatchedSomethingElse() {
        let rows = [preview("The Idiot", "a"), preview("Friends for Life", "b"),
                    preview("The Bear", "c", type: .series), preview("Bea Arthur: The Documentary", "d"),
                    preview("Where the Bears Are", "e", type: .series)]
        let titles = TitleSearchQueryPolicy.rankedItems(rows, query: "the bea").map(\.title)
        #expect(titles.firstIndex(of: "The Bear")! < titles.firstIndex(of: "The Idiot")!, "\(titles)")
        #expect(titles.firstIndex(of: "Bea Arthur: The Documentary")! < titles.firstIndex(of: "The Bear")!, "\(titles)")
        #expect(Array(titles.suffix(2)).sorted() == ["Friends for Life", "The Idiot"], "\(titles)")
    }

    @Test func ampersandSpellingsFoldButIdenticalTitlesWithDifferentIDsStay() {
        let titles = TitleSearchQueryPolicy.rankedItems([
            preview("The Ballad of Bea & Cad", "x", year: 2018), preview("The Ballad of Bea and Cad", "y", year: 2018),
            preview("Crash", "c1", year: 2004), preview("Crash", "c2", year: 2004),
            preview("Untitled & More", "u1", year: nil), preview("Untitled and More", "u2", year: nil),
        ], query: "ballad").map(\.id)
        #expect(titles.filter { $0 == "x" || $0 == "y" }.count == 1, "\(titles)")
        #expect(titles.contains("c1") && titles.contains("c2"), "\(titles)")
        #expect(titles.contains("u1") && titles.contains("u2"), "\(titles)")
    }
}
