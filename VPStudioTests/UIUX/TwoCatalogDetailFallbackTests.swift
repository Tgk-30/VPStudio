import Foundation
import SwiftUI
import Testing
import os
@testable import VPStudio

/// Answers every OMDb request with one fixed body (a real OMDbService parses it).
final class OMDbBodyHarness: URLProtocol {
    private static let body = OSAllocatedUnfairLock(initialState: Data())
    private static let requests = OSAllocatedUnfairLock(initialState: 0)
    static var requestCount: Int { requests.withLock { $0 } }
    static func session(answering json: String) -> URLSession {
        body.withLock { $0 = Data(json.utf8) }
        requests.withLock { $0 = 0 }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OMDbBodyHarness.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body.withLock { $0 })
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// TMDB's side of a two-key catalog: one title by IMDb id, or nothing.
private struct TMDBDetailStub: MetadataProvider {
    var item: MediaItem?
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { .init(items: [], page: 1, totalPages: 0, totalResults: 0) }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        .init(items: [], page: 1, totalPages: 0, totalResults: 0)
    }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        guard let item, IMDbIdentifierPolicy.appScopedID(in: id) == IMDbIdentifierPolicy.appScopedID(in: item.id)
                || id == IMDbIdentifierPolicy.appScopedID(in: item.id) else { throw TMDBError.notFound(id) }
        return item
    }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { .init(items: [], page: 1, totalPages: 0, totalResults: 0) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { .init(items: [], page: 1, totalPages: 0, totalResults: 0) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { .init(items: [], page: 1, totalPages: 0, totalResults: 0) }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { .init(items: [], page: 1, totalPages: 0, totalResults: 0) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

/// Live, candidate 49 (both keys): a saved series that OMDb answers with its
/// own error body ("Error getting data.") would not open, although TMDB had
/// it. With both catalogs configured, the title page now loads from TMDB when
/// OMDb cannot serve the title, and the failure card is for when neither can.
@MainActor
@Suite("Two-catalog title fallback", .serialized)
struct TwoCatalogDetailFallbackTests {
    private static let omdbErrorBody = #"{"Response":"False","Error":"Error getting data."}"#
    private static let eshref = MediaItem(id: "series-omdb-tt47723123", type: .series, title: "Eshref Tek", year: 2026,
                                          posterPath: nil, backdropPath: nil, overview: "A fixture overview from TMDB.",
                                          genres: ["Drama"], imdbRating: nil, runtime: nil, status: nil, tmdbId: 271_001,
                                          lastFetched: nil)

    private func composite(omdb json: String, tmdb item: MediaItem?) -> CompositeMetadataProvider {
        CompositeMetadataProvider(omdbProvider: OMDbService(apiKey: "fixture-not-a-key", session: OMDbBodyHarness.session(answering: json)),
                                  tmdbProvider: TMDBDetailStub(item: item))
    }

    @Test func anOMDbErrorBodyFallsBackToTMDB() async throws {
        let item = try await composite(omdb: Self.omdbErrorBody, tmdb: Self.eshref)
            .getDetail(id: "series-omdb-tt47723123", type: .series)
        #expect(item.title == "Eshref Tek")
        #expect(item.tmdbId == 271_001)
        #expect(item.imdbRating == nil, "OMDb's ratings are simply absent")
    }

    @Test func whenNeitherCatalogHasItTheFailureSaysSoWithoutACode() async throws {
        do {
            _ = try await composite(omdb: Self.omdbErrorBody, tmdb: nil).getDetail(id: "series-omdb-tt47723123", type: .series)
            Issue.record("expected a failure")
        } catch {
            #expect(error as? MetadataProviderError == .titleUnavailable, "\(error)")
            let message = DetailLoadFailureCard.message(for: AppError(error))
            #expect(message == "Its details couldn’t be loaded right now. Try again in a moment.")
            #expect(!message.contains("200") && !message.contains("Server error"))
        }
    }

    /// A refused OMDb key: the page still opens from TMDB, the refusal is
    /// remembered for the session (OMDb isn't asked again for the next title),
    /// and Settings shows it as a warning.
    @Test func aRefusedKeyStillOpensFromTMDBAndIsNotSentAgain() async throws {
        let session = OMDbBodyHarness.session(answering: #"{"Response":"False","Error":"Invalid API key!"}"#)
        let first = CompositeMetadataProvider(omdbProvider: OMDbService(apiKey: "refused-fixture", session: session),
                                              tmdbProvider: TMDBDetailStub(item: Self.eshref))
        let item = try await first.getDetail(id: "series-omdb-tt47723123", type: .series)
        #expect(item.title == "Eshref Tek")
        let afterFirst = OMDbBodyHarness.requestCount
        #expect(afterFirst >= 1)
        let next = CompositeMetadataProvider(omdbProvider: OMDbService(apiKey: "refused-fixture", session: session),
                                             tmdbProvider: TMDBDetailStub(item: Self.eshref))
        _ = try await next.getDetail(id: "series-omdb-tt47723123", type: .series)
        #expect(OMDbBodyHarness.requestCount == afterFirst, "the refused key isn't sent again this session")
        var snapshot = SettingsStatusSnapshot()
        snapshot.hasMetadataKey = true
        snapshot.omdbKeyRejected = true
        let status = SettingsStatusFormatter.status(for: .metadata, snapshot: snapshot)
        #expect(status.kind == .warning && status.message == "OMDb key not accepted")
        #expect(SettingsBadgePolicy.showsBadge(status), "shown on the Settings row")
    }

    /// When neither catalog serves the title, the most informative failure reaches the card.
    @Test func theMostInformativeFailureReachesTheCard() {
        let absent = TMDBError.notFound("tt47723123")
        let offline = CompositeMetadataProvider.detailFailure(omdb: URLError(.notConnectedToInternet), tmdb: absent)
        #expect((offline as? URLError)?.code == .notConnectedToInternet)
        #expect(DetailLoadFailureCard.message(for: AppError(offline)).contains("offline"))
        let timeout = CompositeMetadataProvider.detailFailure(omdb: OMDbError.notFound, tmdb: URLError(.timedOut))
        #expect((timeout as? URLError)?.code == .timedOut)
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.unauthorized, tmdb: absent) as? OMDbError == .unauthorized)
        // Both catalogs confirm it is absent: still "not found".
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.notFound, tmdb: absent) as? OMDbError == .notFound)
        // OMDb has no entry and TMDB's detail can't be confirmed as this title:
        // a failure, not "not found" (Search must not read it as an empty catalog).
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.notFound, tmdb: TMDBError.invalidResponse)
                as? TMDBError == .invalidResponse)
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.notFound, tmdb: TMDBError.httpError(500, "x"))
                as? TMDBError == .httpError(500, "x"))
        // OMDb answered without data and TMDB doesn't have it.
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.apiError("Error getting data."), tmdb: absent)
                as? MetadataProviderError == .titleUnavailable)
        // An outage stays the outage that happened.
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.httpError(503, "Unavailable"), tmdb: absent)
                as? OMDbError == .httpError(503, "Unavailable"))
        #expect(CompositeMetadataProvider.detailFailure(omdb: OMDbError.apiError("Request limit reached!"), tmdb: absent)
                as? OMDbError == .apiError("Request limit reached!"))
    }

    @Test func aGoodOMDbAnswerIsUnchangedAndTheYearIsTMDBs() async throws {
        let omdb = #"{"Title":"Frisco King","Year":"2027–","Rated":"N/A","Released":"15 Dec 2026","Runtime":"45 min","Genre":"Drama","Plot":"An OMDb plot.","Poster":"N/A","imdbRating":"7.1","imdbVotes":"1,000","imdbID":"tt37196475","Type":"series","totalSeasons":"1","Response":"True"}"#
        let tmdb = MediaItem(id: "series-omdb-tt37196475", type: .series, title: "Frisco King", year: 2026,
                             posterPath: "/frisco.jpg", backdropPath: nil, overview: nil, genres: [], imdbRating: nil,
                             runtime: nil, status: nil, tmdbId: 271_002, lastFetched: nil)
        let item = try await composite(omdb: omdb, tmdb: tmdb).getDetail(id: "series-omdb-tt37196475", type: .series)
        #expect(item.title == "Frisco King")
        #expect(item.imdbRating == 7.1, "OMDb still supplies its rating")
        #expect(item.year == 2026, "one year for one title: the catalog's, as on Home and the Calendar")
    }

    @Test func aSavedTitleOMDbCannotServeOpensFromTMDB() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "fixture-not-a-key")
        let provider = composite(omdb: Self.omdbErrorBody, tmdb: Self.eshref)
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in provider })
        // As saved in Watchlist and listed by the Calendar: addressed by its IMDb id.
        let saved = MediaPreview(id: "series-omdb-tt47723123", type: .series, title: "Eshref Tek", year: 2026, tmdbId: 271_001)
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: saved, initialAction: .none, initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_100, height: 1_200)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            host.accessibleText().contains { $0.contains("A fixture overview from TMDB.") }
        }, "\(host.accessibleText())")
        #expect(!host.accessibleText().contains("This title couldn’t open"))
        #expect(viewModel.mediaItem?.tmdbId == 271_001)
        #expect(Array(TestNetworkGuard.refusedHosts.dropFirst(refusedBefore)).isEmpty,
                "\(TestNetworkGuard.refusedHosts.dropFirst(refusedBefore))")
    }
}
