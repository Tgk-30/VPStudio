import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// The title page reads its trailer from the catalog the rest of the page
/// uses; with a TMDB key saved it builds no TMDB service of its own.
private actor TrailerRecordingCatalog: DetailMetadataProviding, TitleTrailerProviding {
    private(set) var trailerRequests: [Int] = []
    private(set) var findRequests: [String] = []

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: "movie-tmdb-4245", type: .movie, title: "Trailer Fixture", year: 2026, tmdbId: 4245)
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)
    }
    func findByImdbId(_ imdbId: String, type: MediaType) async throws -> Int? {
        findRequests.append(imdbId)
        return nil
    }
    func getTrailer(tmdbId: Int, type: MediaType) async throws -> TitleTrailer? {
        trailerRequests.append(tmdbId)
        return TitleTrailer(youTubeKey: "fixtureKey01", name: "Official Trailer")
    }
}

@MainActor
@Suite("Title trailer uses the page's catalog", .serialized)
struct TitleTrailerInjectionTests {
    @Test func theTrailerComesFromTheInjectedCatalog() async throws {
        let database = try DatabaseManager(inMemoryNamed: "trailer-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let catalog = TrailerRecordingCatalog()
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in catalog },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let preview = MediaPreview(id: "movie-tmdb-4245", type: .movie, title: "Trailer Fixture", tmdbId: 4245)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_400)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("Watch trailer")
        }, "\(host.accessibleText())")
        #expect(await catalog.trailerRequests == [4245])
        #expect(await catalog.findRequests.isEmpty)
    }

    @Test func aCatalogWithoutTrailersOffersNone() async throws {
        let request = try #require(TitleTrailerLookup.Request(
            item: MediaItem(id: "movie-tmdb-4245", type: .movie, title: "Fixture", tmdbId: 4245),
            configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")))
        #expect(await TitleTrailerLookup.load(request, using: StubMetadataProvider()) == nil)
    }
}
