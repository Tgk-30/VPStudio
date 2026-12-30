#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// HELD for candidate 34. A title page whose item comes from TMDB with no
/// IMDb id (and no YAWF catalog) says so plainly: TMDB lists no IMDb id, and
/// sources are searched by name and year. With an IMDb id there is no note.
@MainActor
@Suite("TMDB title without an IMDb id", .serialized)
struct TMDBMissingIMDbNoteTests {
    @Test(arguments: [false, true])
    func theTitlePageExplainsAMissingIMDbIdOnlyWhenItIsMissing(hasIMDb: Bool) async throws {
        var movie: [String: Any] = [
            "id": 693134, "title": "Dune: Part Two", "original_title": "Dune: Part Two",
            "release_date": "2024-02-27", "runtime": 166, "overview": "Paul Atreides unites with Chani and the Fremen.",
            "genres": [["id": 878, "name": "Science Fiction"]], "vote_average": 8.2, "vote_count": 6200,
            "credits": ["cast": []]
        ]
        movie["external_ids"] = hasIMDb ? ["imdb_id": "tt15239678"] : ["imdb_id": NSNull()]
        let harness = LiveCatalogHarness(tmdb: ["/3/movie/693134": movie])
        let provider = try #require(harness.tmdbService() as Any as? any DetailMetadataProviding)

        let database = try DatabaseManager(inMemoryNamed: "missing-imdb-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-tmdb")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in provider },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let preview = MediaPreview(id: "movie-tmdb-693134", type: .movie, title: "Dune: Part Two", year: 2024, tmdbId: 693134)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_600)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            viewModel.mediaItem != nil && host.accessibleText().contains("Share title")
        }, "the page did not load: \(String(describing: viewModel.error)) \(host.accessibleText())")
        try #require((IMDbIdentifierPolicy.appScopedID(in: viewModel.mediaItem?.id ?? "") != nil) == hasIMDb,
                     "fixture identity: \(viewModel.mediaItem?.id ?? "nil")")

        // What the viewer reads: the note says TMDB lists no IMDb id and that
        // sources are searched by name and year. (The product also tags it
        // detail.missingIMDb; this host's walk does not expose SwiftUI's
        // identifiers through UIAccessibilityIdentification, so the meaning
        // is asserted instead.)
        func explains(_ text: String) -> Bool {
            text.contains("IMDb") && text.localizedCaseInsensitiveContains("name")
                && text.localizedCaseInsensitiveContains("year")
        }
        if hasIMDb {
            #expect(!host.accessibleText().contains(where: explains), "\(host.accessibleText())")
        } else {
            let shown = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains(where: explains) }
            #expect(shown, "no note explaining the missing IMDb id: \(host.accessibleText())")
        }
    }
}
#endif
