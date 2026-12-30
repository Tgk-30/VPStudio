#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// A title that fails to load for a reason other than missing setup shows one
/// in-page card naming the problem, without any request address, with Try
/// Again; no alert; the primary button is not left on "Checking saved
/// position…"; Try Again loads the title once the catalog answers.
/// Real TMDBService over a fixture session; nothing contacts a provider.
@MainActor
@Suite("Title page load failure", .serialized)
struct TitlePageFailureCardTests {
    private final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var failing = true
        var isFailing: Bool { lock.withLock { failing } }
        func recover() { lock.withLock { failing = false } }
    }

    @Test func aFailedTitleShowsOneCardWithoutTheAddressAndTryAgainLoadsIt() async throws {
        let outage = Switch()
        let movie: [String: Any] = [
            "id": 693134, "title": "Dune: Part Two", "original_title": "Dune: Part Two",
            "release_date": "2024-02-27", "runtime": 166, "overview": "Paul Atreides unites with Chani and the Fremen.",
            "genres": [["id": 878, "name": "Science Fiction"]], "external_ids": ["imdb_id": "tt15239678"],
            "credits": ["cast": []]
        ]
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            if url.path == "/3/movie/693134" {
                if outage.isFailing {
                    throw URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: url])
                }
                return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                        try JSONSerialization.data(withJSONObject: movie))
            }
            let missing: [String: Any] = ["success": false, "status_code": 34, "status_message": "Not found."]
            return (try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)),
                    try JSONSerialization.data(withJSONObject: missing))
        }
        let provider = try #require(TMDBService(apiKey: "fixture-tmdb-key", session: session) as Any
            as? any DetailMetadataProviding)
        let database = try DatabaseManager(inMemoryNamed: "title-failure-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-tmdb-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in provider },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let preview = MediaPreview(id: "movie-tmdb-693134", type: .movie, title: "Dune: Part Two", year: 2024, tmdbId: 693134)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_600)
        defer { host.close(); viewModel.cancelInFlightWork() }
        let presenter = try #require(host.rootView.window?.rootViewController)
        func retries(_ text: [String]) -> Int { text.filter { $0 == "Try Again" }.count }

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            retries(host.accessibleText()) > 0
        }, "no Try Again: \(host.accessibleText())")
        let failed = host.accessibleText()
        #expect(retries(failed) == 1, "one card: \(failed)")
        #expect(failed.contains { $0.localizedCaseInsensitiveContains("couldn") }, "the card names no problem: \(failed)")
        #expect(presenter.presentedViewController == nil, "an alert: \(host.presentedText())")
        for leaked in ["http", "themoviedb", "api.", "/3/movie", "fixture-tmdb-key", "api_key"] {
            #expect(!failed.contains { $0.localizedCaseInsensitiveContains(leaked) }, "\(leaked) shown: \(failed)")
        }
        #expect(!failed.contains { $0.contains("Checking saved position") }, "\(failed)")
        #expect(!failed.contains { $0.localizedCaseInsensitiveContains("needs an OMDb") || $0.contains("API key") },
                "setup copy for a connection failure: \(failed)")

        outage.recover()
        try #require(host.activate("Try Again"))
        let loaded = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            viewModel.mediaItem?.title == "Dune: Part Two" && host.accessibleText().contains("Share title")
        }
        #expect(loaded, "Try Again did not load the title: \(host.accessibleText())")
        let after = host.accessibleText()
        #expect(retries(after) == 0 && presenter.presentedViewController == nil, "\(after)")
        // The saved-position read runs after the title arrives; it must settle.
        let settled = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            !host.accessibleText().contains { $0.contains("Checking saved position") }
        }
        #expect(settled, "the primary button stayed on Checking saved position…; recovery: \(String(describing: viewModel.movieSavedPositionRecovery)) \(host.accessibleText())")
    }
}
#endif
