import Foundation
import Testing
@testable import VPStudio

/// The title page's DEFAULT wiring end to end, over fixtures: no injected
/// provider factory, only a test transport (`metadataSession`). With a TMDB key
/// alone the page must load from TMDB, take the IMDb ID from TMDB's external
/// IDs, and never ask OMDb.
@MainActor
@Suite("Default title-page wiring over fixtures", .serialized)
struct DefaultDetailWiringFixtureTests {
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func record(_ url: URL?) { lock.withLock { seen.append("\(url?.host ?? "")\(url?.path ?? "")") } }
        var requests: [String] { lock.withLock { seen } }
    }

    @Test func aTMDBKeyAloneLoadsTheTitlePageFromTMDB() async throws {
        let tmdbID = Int.random(in: 700_000...799_999)
        let ledger = Ledger()
        let session = URLProtocolHarness.makeSession { request in
            ledger.record(request.url)
            let url = try #require(request.url)
            let body: String
            let status: Int
            if url.host == "api.themoviedb.org", url.path == "/3/movie/\(tmdbID)" {
                status = 200
                body = """
                {"id": \(tmdbID), "title": "Seam Fixture", "release_date": "2020-05-01", "runtime": 101,
                 "overview": "A fixture title.", "genres": [{"id": 18, "name": "Drama"}], "vote_average": 7.1,
                 "external_ids": {"imdb_id": "tt7\(tmdbID)"}, "credits": {"cast": []}}
                """
            } else {
                status = 404
                body = #"{"status_message": "not in fixture"}"#
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]))
            return (response, Data(body.utf8))
        }
        let database = try DatabaseManager(inMemoryNamed: "default-wiring-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let model = DetailViewModel(appState: state, indexerManager: StubIndexerManager(),
                                    debridManager: StubDebridManager(), downloadManager: StubDownloadManager(),
                                    metadataSession: session)
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: MediaPreview(id: "movie-tmdb-\(tmdbID)", type: .movie, title: "Seam Fixture",
                                                     tmdbId: tmdbID),
                               configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        #expect(model.error == nil, "\(String(describing: model.error)) requests: \(ledger.requests)")
        #expect(model.mediaItem?.title == "Seam Fixture")
        #expect(model.mediaItem?.runtime == 101)
        #expect(model.mediaItem?.tmdbRating == 7.1)
        #expect(IMDbIdentifierPolicy.appScopedID(in: model.mediaItem?.id ?? "") == "tt7\(tmdbID)")
        #expect(ledger.requests.contains("api.themoviedb.org/3/movie/\(tmdbID)"), "\(ledger.requests)")
        #expect(!ledger.requests.contains { $0.contains("omdbapi") }, "\(ledger.requests)")
    }
}
