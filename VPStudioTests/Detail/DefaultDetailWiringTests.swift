#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

/// The title page's DEFAULT provider (no injected factory), fed only through
/// its metadata session. With a TMDB key alone it answers detail, seasons and
/// episodes from TMDB, takes the IMDb id from TMDB's external ids, and never
/// asks OMDb; with an OMDb key alone it never asks TMDB. Ids are unique per
/// run because the response cache is shared.
@MainActor
@Suite("Title page default catalog wiring", .serialized)
struct DefaultDetailWiringTests {
    private func model(_ harness: LiveCatalogHarness) async throws -> DetailViewModel {
        let database = try DatabaseManager(inMemoryNamed: "default-wiring-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
                           settingsManager: SettingsManager(database: database, secretStore: secrets))
        return DetailViewModel(appState: app, indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                               downloadManager: StubDownloadManager(), metadataSession: harness.session())
    }

    private static func omdbRead(_ read: String) -> Bool { !read.hasPrefix("/3/") }
    private static func tmdbRead(_ read: String) -> Bool { read.hasPrefix("/3/") }

    @Test func aTMDBKeyAloneAnswersDetailSeasonsAndEpisodesFromTMDBAndNeverAsksOMDb() async throws {
        let id = Int.random(in: 7_000_000...7_999_999)
        let imdb = "tt\(Int.random(in: 70_000_000...79_999_999))"
        let harness = LiveCatalogHarness(tmdb: [
            "/3/tv/\(id)": [
                "id": id, "name": "Harbor Lights \(id)", "first_air_date": "2021-03-02", "status": "Ended",
                "overview": "A lighthouse keeper's family.", "episode_run_time": [44],
                "external_ids": ["imdb_id": imdb], "credits": ["cast": []],
                "seasons": [["id": id * 10 + 1, "season_number": 1, "name": "Season 1", "episode_count": 2]]
            ],
            "/3/tv/\(id)/external_ids": ["id": id, "imdb_id": imdb],
            "/3/tv/\(id)/season/1": ["id": id * 10 + 1, "season_number": 1, "episodes": [
                ["id": id * 100 + 1, "season_number": 1, "show_id": id, "episode_number": 1, "name": "The Lamp",
                 "air_date": "2021-03-02", "still_path": "/lamp.jpg", "runtime": 44, "overview": "One."],
                ["id": id * 100 + 2, "season_number": 1, "show_id": id, "episode_number": 2, "name": "The Fog",
                 "air_date": "2021-03-09", "still_path": "/fog.jpg", "runtime": 46, "overview": "Two."]
            ]]
        ])
        let configuration = MetadataProviderConfiguration(tmdbApiKey: "fixture-tmdb")
        let model = try await model(harness)
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "series-tmdb-\(id)", type: .series, title: "Harbor Lights \(id)",
                                              tmdbId: id), configuration: configuration)
        #expect(model.error == nil, "\(String(describing: model.error)) reads: \(harness.reads)")
        let item = try #require(model.mediaItem, "reads: \(harness.reads)")
        #expect(item.title == "Harbor Lights \(id)")
        #expect(TitleExternalRatingsLookup.imdbID(for: item) == imdb)
        #expect(model.seasons.map(\.seasonNumber) == [1])
        await model.loadSeason(1, configuration: configuration)
        #expect(model.episodes.map(\.title) == ["The Lamp", "The Fog"], "reads: \(harness.reads)")
        #expect(model.episodes.map(\.stillPath) == ["/lamp.jpg", "/fog.jpg"])
        #expect(model.episodes.map(\.runtime) == [44, 46])
        #expect(harness.reads.contains { $0 == "/3/tv/\(id)" })
        #expect(!harness.reads.contains(where: Self.omdbRead), "OMDb was asked: \(harness.reads)")
    }

    @Test func anOMDbKeyAloneAnswersFromOMDbAndNeverAsksTMDB() async throws {
        let imdb = "tt\(Int.random(in: 80_000_000...89_999_999))"
        let harness = LiveCatalogHarness(omdb: [imdb: [
            "Title": "Quiet Harbor \(imdb)", "Year": "2019", "Rated": "PG", "Runtime": "101 min",
            "Genre": "Drama", "Plot": "A quiet town by the sea.", "Poster": "N/A", "imdbRating": "7.1",
            "imdbID": imdb, "Type": "movie", "Response": "True"
        ]])
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture-omdb")
        let model = try await model(harness)
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "movie-omdb-\(imdb)", type: .movie, title: "Quiet Harbor \(imdb)"),
                               configuration: configuration)
        #expect(model.error == nil, "\(String(describing: model.error)) reads: \(harness.reads)")
        let item = try #require(model.mediaItem, "reads: \(harness.reads)")
        #expect(item.title == "Quiet Harbor \(imdb)" && item.runtime == 101)
        #expect(TitleExternalRatingsLookup.imdbID(for: item) == imdb)
        #expect(harness.reads.contains(imdb))
        #expect(!harness.reads.contains(where: Self.tmdbRead), "TMDB was asked: \(harness.reads)")
    }
}
#endif
