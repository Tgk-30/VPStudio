#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// HELD for candidate 34. Without OMDb, the title page shows TMDB's score
/// named as TMDB's, never as IMDb's; with OMDb, IMDb's wins. Written from the requirement; uses the
/// title page's facts row with the arguments the page passes today.
@MainActor
@Suite("TMDB score on a TMDB-only title page", .serialized)
struct TMDBRatingLabelTests {
    @Test func withoutOMDbTheTitlePageNamesTMDBsScoreAsTMDBs() async throws {
        let harness = LiveCatalogHarness(tmdb: ["/3/movie/693134": [
            "id": 693134, "title": "Dune: Part Two", "original_title": "Dune: Part Two",
            "release_date": "2024-02-27", "runtime": 166, "overview": "Paul Atreides unites with Chani and the Fremen.",
            "genres": [["id": 878, "name": "Science Fiction"]], "vote_average": 8.2, "vote_count": 6200,
            "external_ids": ["imdb_id": "tt15239678"], "credits": ["cast": []]
        ]])
        let configuration = MetadataProviderConfiguration(tmdbApiKey: "fixture-tmdb")
        let provider = try #require(harness.tmdbService() as Any as? any DetailMetadataProviding)
        let database = try DatabaseManager(inMemoryNamed: "tmdb-rating-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
                           settingsManager: SettingsManager(database: database, secretStore: secrets))
        let model = DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in provider },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "movie-tmdb-693134", type: .movie, title: "Dune: Part Two",
                                              year: 2024, tmdbId: 693134), configuration: configuration)
        try #require(model.mediaItem != nil, "the page did not load: \(String(describing: model.error))")
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: model.mediaItem, seasons: model.seasons, contentRating: nil,
                           ratingsSource: TitleExternalRatingsLookup.source(for: configuration)) { EmptyView() },
            width: 900, height: 200)
        #expect(text.contains { $0.localizedCaseInsensitiveContains("tmdb") && ($0.contains("8.2") || $0.contains("82%")) },
                "TMDB's 8.2 is not shown as TMDB's: \(text)")
        #expect(!text.contains { $0.contains("IMDb") }, "\(text)")
    }

    /// With both keys IMDb's rating wins; TMDB's is not shown beside it.
    @Test func withOMDbTheIMDbRatingWinsOverTMDBs() async throws {
        let harness = LiveCatalogHarness(
            tmdb: ["/3/movie/693134": [
                "id": 693134, "title": "Dune: Part Two", "original_title": "Dune: Part Two",
                "release_date": "2024-02-27", "runtime": 166, "overview": "TMDB synopsis.",
                "vote_average": 8.2, "vote_count": 6200, "external_ids": ["imdb_id": "tt15239678"]
            ]],
            omdb: ["tt15239678": [
                "Title": "Dune: Part Two", "Year": "2024", "Runtime": "166 min", "Plot": "OMDb synopsis.",
                "Poster": "N/A", "imdbRating": "8.5", "imdbID": "tt15239678", "Type": "movie", "Response": "True"
            ]])
        let item = try await harness.composite().getDetail(id: "movie-tmdb-693134", type: .movie)
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: item, seasons: [], contentRating: nil) { EmptyView() },
            width: 900, height: 200)
        #expect(text.contains { $0.contains("IMDb") && $0.contains("8.5") }, "\(text)")
        #expect(!text.contains { $0.localizedCaseInsensitiveContains("tmdb") }, "\(text)")
    }
}
#endif
