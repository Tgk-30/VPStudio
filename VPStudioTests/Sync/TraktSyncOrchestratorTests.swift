import Foundation
import GRDB
import Testing
@testable import VPStudio

// MARK: - URL Protocol Stub

private enum OrchestratorStubError: Error {
    case missingHandler
}

private struct SecretBearingOrchestratorError: LocalizedError {
    var errorDescription: String? {
        let apiKeyParameterName = "api" + "_key"
        let authorizationHeader = "Authorization: " + "Bearer"
        return "GET https://api.trakt.tv/sync/watchlist?client_id=trakt-client-id-value&\(apiKeyParameterName)=provider-api-key-value failed \(authorizationHeader) traktBearerTokenValue1234567890 tmdbApiKey=tmdb-secret-value"
    }
}

private final class OrchestratorURLProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandlers: [String: (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]
    static let lock = NSLock()
    static let handlerHeader = "X-VPStudio-Orchestrator-Stub"

    fileprivate static func register(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> String {
        let id = UUID().uuidString
        lock.lock()
        requestHandlers[id] = handler
        lock.unlock()
        return id
    }

    fileprivate static func handler(for id: String) -> ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        lock.lock()
        let handler = requestHandlers[id]
        lock.unlock()
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: handlerHeader) != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handlerID = request.value(forHTTPHeaderField: Self.handlerHeader),
              let handler = Self.handler(for: handlerID) else {
            client?.urlProtocol(self, didFailWithError: OrchestratorStubError.missingHandler)
            return
        }
        var sanitizedRequest = request
        sanitizedRequest.setValue(nil, forHTTPHeaderField: Self.handlerHeader)
        let requestForHandler = Self.materializeBodyIfNeeded(from: sanitizedRequest)
        do {
            let (response, data) = try handler(requestForHandler)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func materializeBodyIfNeeded(from request: URLRequest) -> URLRequest {
        guard request.httpBody == nil, let bodyStream = request.httpBodyStream else {
            return request
        }
        var copy = request
        copy.httpBody = readAllBytes(from: bodyStream)
        return copy
    }

    private static func readAllBytes(from stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            output.append(buffer, count: read)
        }
        return output
    }
}

private func makeStubSession(
    handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
) -> URLSession {
    let handlerID = OrchestratorURLProtocolStub.register(handler)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [OrchestratorURLProtocolStub.self]
    config.httpAdditionalHeaders = [OrchestratorURLProtocolStub.handlerHeader: handlerID]
    return URLSession(configuration: config)
}

// MARK: - Test Helpers

private func makeTempDatabase() async throws -> DatabaseManager {
    let database = try DatabaseManager(inMemoryNamed: "orchestrator-test-\(UUID().uuidString)")
    try await database.migrate()
    return database
}

private func makeSettingsManager(database: DatabaseManager) -> SettingsManager {
    let secretStore = TestSecretStore()
    return SettingsManager(database: database, secretStore: secretStore)
}

private func makeOrchestrator(
    database: DatabaseManager,
    settingsManager: SettingsManager,
    session: URLSession
) -> (TraktSyncOrchestrator, TraktSyncService) {
    let service = TraktSyncService(clientId: "test-client", clientSecret: "test-secret", session: session)
    let orchestrator = TraktSyncOrchestrator(
        traktService: service,
        database: database,
        settingsManager: settingsManager
    )
    return (orchestrator, service)
}

private func recentDate(daysAgo: Int) -> Date {
    let offset = max(daysAgo, 0)
    return Calendar(identifier: .gregorian).date(byAdding: .day, value: -offset, to: Date()) ?? Date()
}

private func iso8601String(from date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
}

private final class CancellationPageTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var requestedPages: [Int] = []

    func record(_ page: Int) {
        lock.lock()
        requestedPages.append(page)
        lock.unlock()
    }

    func hasSeen(_ page: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requestedPages.contains(page)
    }
}

/// Builds a stub session that returns path-matched JSON responses for Trakt API endpoints.
private func makeOrchestratorStubSession(
    watchlistMovies: String = "[]",
    watchlistShows: String = "[]",
    ratingsMovies: String = "[]",
    ratingsShows: String = "[]",
    historyMovies: String = "[]",
    historyShows: String = "[]",
    postResponder: ((URLRequest) -> (Int, String))? = nil
) -> URLSession {
    makeStubSession { request in
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let url = request.url!

        if method == "POST" {
            if let postResponder {
                let (statusCode, body) = postResponder(request)
                let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }
            // Default POST response
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"added":{"movies":1,"shows":0,"episodes":0}}"#
            return (response, Data(body.utf8))
        }

        // GET responses by path
        let body: String
        if path.hasSuffix("/sync/watchlist/movies") {
            body = watchlistMovies
        } else if path.hasSuffix("/sync/watchlist/shows") {
            body = watchlistShows
        } else if path.hasSuffix("/sync/ratings/movies") {
            body = ratingsMovies
        } else if path.hasSuffix("/sync/ratings/shows") {
            body = ratingsShows
        } else if path.contains("/sync/history/movies") {
            body = historyMovies
        } else if path.contains("/sync/history/shows") {
            body = historyShows
        } else {
            body = "[]"
        }

        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (response, Data(body.utf8))
    }
}

// MARK: - Pull Tests

@Suite("TraktSyncOrchestrator - Pull", .serialized)
struct TraktSyncOrchestratorPullTests {
    private func generateWatchlistMovieItems(count: Int, startIndex: Int = 0) -> String {
        let items = (0..<count).map { i in
            let index = startIndex + i
            let imdb = String(format: "tt%07d", index)
            return """
            {"rank":\(index + 1),"movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index + 1),"imdb":"\(imdb)"}}}
            """
        }
        return "[\(items.joined(separator: ","))]"
    }

    private func generateRatingMovieItems(count: Int, startIndex: Int = 0, ratedAt: String) -> String {
        let items = (0..<count).map { i in
            let index = startIndex + i
            let imdb = String(format: "tt%07d", index)
            return """
            {"rating":8,"rated_at":"\(ratedAt)","movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index + 1),"imdb":"\(imdb)"}}}
            """
        }
        return "[\(items.joined(separator: ","))]"
    }

    @Test("pull creates watchlist entries from remote")
    func pullCreatesWatchlistEntries() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419","tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 1)
        #expect(result.localRefreshTargets.contains(.library))
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.count == 1)
        #expect(entries[0].mediaId == "movie-omdb-tt1160419")
    }

    @Test("pull stores remote IMDb watchlist entries under existing OMDb media IDs")
    func pullStoresRemoteIMDbWatchlistUnderExistingOMDbMediaID() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419","tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 1)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.count == 1)
        #expect(entries[0].mediaId == "movie-omdb-tt1160419")
        #expect(try await database.fetchMediaItem(id: "tt1160419") == nil)
    }

    @Test("pull skips duplicates that already exist in local watchlist")
    func pullSkipsDuplicateWatchlist() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Pre-add the item to the local watchlist
        let entry = UserLibraryEntry(
            id: UUID().uuidString,
            mediaId: "tt1160419",
            folderId: LibraryFolder.systemFolderID(for: .watchlist),
            listType: .watchlist,
            addedAt: Date()
        )
        try await database.addToLibrary(entry)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419","tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 0)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.count == 1)
    }

    @Test("pull paginates watchlist pages beyond page 1")
    func pullPaginatesWatchlistPages() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let page1 = generateWatchlistMovieItems(count: 50, startIndex: 1000)
        let page2 = generateWatchlistMovieItems(count: 1, startIndex: 1050)

        final class PageTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var requestedPages: [Int] = []

            func record(_ page: Int) {
                lock.lock()
                requestedPages.append(page)
                lock.unlock()
            }

            var pages: [Int] {
                lock.lock()
                defer { lock.unlock() }
                return requestedPages
            }
        }
        let pageTracker = PageTracker()

        let session = makeStubSession { request in
            let url = request.url!
            let path = url.path

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.contains("/sync/watchlist/movies") {
                let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name == "page" })?
                    .value
                    .flatMap(Int.init) ?? 1
                pageTracker.record(page)
                let body = page == 1 ? page1 : (page == 2 ? page2 : "[]")
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 51)
        #expect(Set(pageTracker.pages).contains(1))
        #expect(Set(pageTracker.pages).contains(2))
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.count == 51)
    }

    @Test("pull creates taste events from remote ratings")
    func pullCreatesRatings() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 30))

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":9,"rated_at":"\(ratedAt)","movie":{"title":"Interstellar","year":2014,"ids":{"trakt":111,"imdb":"tt0816692"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 1)
        #expect(result.localRefreshTargets.contains(.tasteProfile))
        let event = try await database.fetchLatestTasteRating(mediaId: "movie-omdb-tt0816692")
        #expect(event != nil)
        #expect(event?.mediaId == "movie-omdb-tt0816692")
        #expect(event?.feedbackValue == 9)
        #expect(event?.feedbackScale == .oneToTen)
        #expect(event?.source == .automatic)
    }

    @Test("pull skips ratings that already exist locally")
    func pullSkipsDuplicateRatings() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 30))

        // Pre-add a local rating
        let event = TasteEvent(
            userId: "default",
            mediaId: "tt0816692",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 9,
            source: .manual
        )
        try await database.saveTasteEvent(event)

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":9,"rated_at":"\(ratedAt)","movie":{"title":"Interstellar","year":2014,"ids":{"trakt":111,"imdb":"tt0816692"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 0)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.count == 1)
        #expect(ratings.first?.feedbackValue == 9)
        #expect(ratings.first?.source == .manual)
    }

    @Test("pull matches remote IMDb ratings to existing OMDb composite ratings")
    func pullMatchesRemoteIMDbRatingsToExistingOMDbCompositeRatings() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 30))

        try await database.saveTasteEvent(
                TasteEvent(
                    userId: "default",
                    mediaId: "movie-omdb-tt1160419",
                    eventType: .rated,
                    feedbackScale: .oneToTen,
                    feedbackValue: 9,
                    source: .manual
            )
        )

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":9,"rated_at":"\(ratedAt)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"imdb":"tt1160419"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 0)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.count == 1)
        #expect(ratings.first?.mediaId == "movie-omdb-tt1160419")
    }

    @Test("pull writes changed remote IMDb ratings through the existing OMDb composite ID")
    func pullWritesChangedRemoteIMDbRatingsThroughExistingOMDbCompositeID() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 1))

        try await database.saveTasteEvent(
                TasteEvent(
                    userId: "default",
                    mediaId: "movie-omdb-tt1160419",
                    eventType: .rated,
                    feedbackScale: .oneToTen,
                    feedbackValue: 7,
                    source: .manual,
                createdAt: recentDate(daysAgo: 30)
            )
        )

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":9,"rated_at":"\(ratedAt)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"imdb":"tt1160419"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 1)
        let latest = try #require(try await database.fetchLatestTasteRating(mediaId: "movie-imdb-tt1160419"))
        #expect(latest.mediaId == "movie-omdb-tt1160419")
        #expect(latest.feedbackValue == 9)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.filter { $0.mediaId == "tt1160419" }.isEmpty)
    }

    @Test("newer local rating wins over an older different Trakt rating")
    func newerLocalRatingWinsOverOlderRemoteRating() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let localDate = recentDate(daysAgo: 1)
        try await database.saveTasteEvent(TasteEvent(
            userId: "default",
            mediaId: "movie-omdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 9,
            source: .manual,
            createdAt: localDate
        ))

        let remoteDate = iso8601String(from: recentDate(daysAgo: 30))
        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":4,"rated_at":"\(remoteDate)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"imdb":"tt1160419"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 0)
        let latest = try #require(try await database.fetchLatestTasteRating(
            mediaId: "movie-omdb-tt1160419"
        ))
        #expect(latest.feedbackValue == 9)
        #expect(abs(latest.createdAt.timeIntervalSince(localDate)) < 0.001)
        #expect(latest.source == .manual)
    }

    @Test("pull writes remote TMDb fallback ratings through the existing OMDb composite ID")
    func pullWritesRemoteTMDbFallbackRatingsThroughExistingOMDbCompositeID() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 1))

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":8,"rated_at":"\(ratedAt)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 1)
        let latest = try #require(try await database.fetchLatestTasteRating(mediaId: "movie-omdb-tt1160419"))
        #expect(latest.mediaId == "movie-omdb-tt1160419")
        #expect(latest.feedbackValue == 8)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.filter { $0.mediaId == "tmdb-438631" }.isEmpty)
    }

    @Test("pull replaces legacy TMDb rating aliases when Trakt returns IMDb and TMDb")
    func pullReplacesLegacyTMDbRatingAliasesWhenTraktReturnsIMDbAndTMDb() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 1))

        // Establish the cross-provider identity in media_cache. A bare rating
        // row is not sufficient evidence that IMDb and TMDb refer to one title.
        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-tmdb-438631",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 4,
                source: .manual,
                createdAt: recentDate(daysAgo: 30)
            )
        )

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":8,"rated_at":"\(ratedAt)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"imdb":"tt1160419","tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 1)
        let latest = try #require(try await database.fetchLatestTasteRating(mediaId: "movie-omdb-tt1160419"))
        #expect(latest.mediaId == "movie-omdb-tt1160419")
        #expect(latest.feedbackValue == 8)
        #expect(latest.source == .automatic)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.count == 1)
        #expect(ratings.filter { $0.mediaId == "movie-tmdb-438631" }.isEmpty)
    }

    @Test("pull keeps unrelated cached TMDb rating when Trakt mixes mismatched IMDb and TMDb IDs")
    func pullKeepsUnrelatedCachedTMDbRatingWhenTraktMixesMismatchedIDs() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)
        let ratedAt = iso8601String(from: recentDate(daysAgo: 1))

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt9999999",
                type: .movie,
                title: "Different Movie",
                year: 2025,
                tmdbId: 999_999
            )
        )
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-tmdb-999999",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 4,
                source: .manual,
                createdAt: recentDate(daysAgo: 30)
            )
        )

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":8,"rated_at":"\(ratedAt)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"imdb":"tt1160419","tmdb":999999}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 1)
        let duneRating = try #require(try await database.fetchLatestTasteRating(mediaId: "movie-omdb-tt1160419"))
        #expect(duneRating.feedbackValue == 8)
        let unrelatedRating = try #require(try await database.fetchLatestTasteRating(mediaId: "movie-omdb-tt9999999"))
        #expect(unrelatedRating.mediaId == "movie-tmdb-999999")
        #expect(unrelatedRating.feedbackValue == 4)
        #expect(unrelatedRating.source == .manual)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.count == 2)
    }

    @Test("cold-cache rating pull does not trust a mismatched IMDb/TMDb pair")
    func coldCacheRatingPullDoesNotTrustMismatchedProviderIDs() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-tmdb-999999",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 4,
                source: .manual,
                createdAt: recentDate(daysAgo: 30)
            )
        )

        let ratedAt = iso8601String(from: recentDate(daysAgo: 1))
        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":8,"rated_at":"\(ratedAt)","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"imdb":"tt1160419","tmdb":999999}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 1)
        #expect(try await database.fetchLatestTasteRating(mediaId: "movie-omdb-tt1160419")?.feedbackValue == 8)
        #expect(try await database.fetchLatestTasteRating(mediaId: "movie-tmdb-999999")?.feedbackValue == 4)
        let newStub = try #require(try await database.fetchMediaItem(id: "movie-omdb-tt1160419"))
        #expect(newStub.tmdbId == nil)
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 10)
        #expect(ratings.count == 2)
    }

    @Test("ratings endpoint media-type mismatch is rejected without a local write")
    func ratingsEndpointMediaTypeMismatchIsRejected() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let session = makeOrchestratorStubSession(
            ratingsMovies: #"[{"rating":9,"rated_at":"2026-07-10T00:00:00Z","show":{"title":"Wrong Endpoint Show","year":2026,"ids":{"trakt":333,"imdb":"tt9999998","tmdb":444444}}}]"#
        )
        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 0)
        #expect(result.errors.contains { $0.localizedCaseInsensitiveContains("mismatched media type") })
        #expect(try await database.fetchMediaItem(id: "series-omdb-tt9999998") == nil)
        #expect(try await database.fetchTasteEvents(eventType: .rated, limit: 10).isEmpty)
    }

    @Test("pull paginates ratings pages beyond page 1")
    func pullPaginatesRatingsPages() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let ratedAt = iso8601String(from: recentDate(daysAgo: 5))
        let page1 = generateRatingMovieItems(count: 50, startIndex: 2000, ratedAt: ratedAt)
        let page2 = generateRatingMovieItems(count: 1, startIndex: 2050, ratedAt: ratedAt)

        final class PageTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var requestedPages: [Int] = []

            func record(_ page: Int) {
                lock.lock()
                requestedPages.append(page)
                lock.unlock()
            }

            var pages: [Int] {
                lock.lock()
                defer { lock.unlock() }
                return requestedPages
            }
        }
        let pageTracker = PageTracker()

        let session = makeStubSession { request in
            let url = request.url!
            let path = url.path

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.contains("/sync/ratings/movies") {
                let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name == "page" })?
                    .value
                    .flatMap(Int.init) ?? 1
                pageTracker.record(page)
                let body = page == 1 ? page1 : (page == 2 ? page2 : "[]")
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 51)
        #expect(Set(pageTracker.pages).contains(1))
        #expect(Set(pageTracker.pages).contains(2))
        let ratings = try await database.fetchTasteEvents(eventType: .rated, limit: 60)
        #expect(ratings.count == 51)
    }

    @Test("history pull marks library refresh when it only backfills the history library entry")
    func historyPullMarksLibraryRefreshWhenOnlyHistoryLibraryEntryChanges() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)
        let watchedAt = recentDate(daysAgo: 20)
        let watchedAtString = iso8601String(from: watchedAt)

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt7654321",
                title: "Already Watched",
                progress: 0,
                duration: 0,
                watchedAt: watchedAt,
                isCompleted: true
            )
        )

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":5001,"watched_at":"\(watchedAtString)","action":"watch","movie":{"title":"Already Watched","year":2025,"ids":{"trakt":1,"imdb":"tt7654321"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
        #expect(result.localRefreshTargets.contains(.library))
        let historyEntries = try await database.fetchLibraryEntries(listType: .history)
        #expect(historyEntries.count == 1)
        #expect(historyEntries[0].mediaId == "movie-omdb-tt7654321")
    }

    @Test("pull creates history entries in both WatchHistory and UserLibrary tables")
    func pullCreatesHistoryEntries() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":9999,"watched_at":"2025-08-01T12:00:00.000Z","action":"watch","movie":{"title":"Oppenheimer","year":2023,"ids":{"trakt":555,"imdb":"tt15398776"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 1)

        // Verify WatchHistory record was created (the table the app actually displays)
        let watchHistory = try await database.fetchWatchHistory(mediaId: "movie-omdb-tt15398776")
        #expect(watchHistory != nil)
        #expect(watchHistory?.title == "Oppenheimer")
        #expect(watchHistory?.isCompleted == true)
        #expect(watchHistory?.mediaId == "movie-omdb-tt15398776")

        // Verify backwards-compatible UserLibraryEntry was also created
        let entries = try await database.fetchLibraryEntries(listType: .history)
        #expect(entries.count == 1)
        #expect(entries[0].mediaId == "movie-omdb-tt15398776")
    }

    @Test("pull falls back to typed tmdb ID when IMDb ID is missing")
    func pullFallsBackToTmdbId() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"NoIMDb","year":2025,"ids":{"trakt":1,"tmdb":99999}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 1)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries[0].mediaId == "movie-tmdb-99999")
    }

    @Test("pull keeps movie and show tmdb fallback namespaces distinct")
    func pullKeepsMovieAndShowTMDbFallbackNamespacesDistinct() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Movie TMDb","year":2025,"ids":{"trakt":1,"tmdb":99999}}}]
            """,
            watchlistShows: """
            [{"rank":1,"show":{"title":"Show TMDb","year":2025,"ids":{"trakt":2,"tmdb":99999}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 2)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        let mediaIds = Set(entries.map(\.mediaId))
        #expect(mediaIds.contains("movie-tmdb-99999"))
        #expect(mediaIds.contains("series-tmdb-99999"))
    }

    @Test("pull handles both movies and shows in one sync")
    func pullHandlesMoviesAndShows() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419"}}}]
            """,
            watchlistShows: """
            [{"rank":1,"show":{"title":"The Last of Us","year":2023,"ids":{"trakt":2,"imdb":"tt3581920"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 2)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        let mediaIds = entries.map(\.mediaId)
        #expect(mediaIds.contains("movie-omdb-tt1160419"))
        #expect(mediaIds.contains("series-omdb-tt3581920"))
    }
}

// MARK: - Push Tests

@Suite("TraktSyncOrchestrator - Push", .serialized)
struct TraktSyncOrchestratorPushTests {

    @Test("local watchlist deletion wins pull-before-push and removes the remote item")
    func watchlistDeletionTombstonePreventsResurrection() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let mediaId = "movie-omdb-tt1160419"
        try await database.addToLibrary(
            UserLibraryEntry(
                id: UUID().uuidString,
                mediaId: mediaId,
                folderId: LibraryFolder.systemFolderID(for: .watchlist),
                listType: .watchlist,
                addedAt: Date(timeIntervalSince1970: 100)
            )
        )
        try await database.removeFromLibrary(mediaId: mediaId, listType: .watchlist)

        final class PathCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [String] = []
            func record(_ path: String) { lock.lock(); storage.append(path); lock.unlock() }
            var paths: [String] { lock.lock(); defer { lock.unlock() }; return storage }
        }
        let capture = PathCapture()
        let session = makeOrchestratorStubSession(
            watchlistMovies: #"[{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419"}}}]"#,
            postResponder: { request in
                capture.record(request.url?.path ?? "")
                return (200, #"{"deleted":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 0)
        #expect(result.watchlistPushed == 1)
        #expect(capture.paths.contains { $0.hasSuffix("/sync/watchlist/remove") })
        #expect(try await database.fetchLibraryEntries(listType: .watchlist).isEmpty)
    }

    @Test("local rating deletion wins pull-before-push and removes the remote rating")
    func ratingDeletionTombstonePreventsResurrection() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let mediaId = "movie-omdb-tt1160419"
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: mediaId,
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 9,
                source: .manual,
                // Keep the fixture inside the production tombstone retention
                // window; a 1970 rating is intentionally pruned before sync.
                createdAt: Date().addingTimeInterval(-60)
            )
        )
        try await database.deleteLatestTasteRating(mediaId: mediaId)

        final class PathCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [String] = []
            func record(_ path: String) { lock.lock(); storage.append(path); lock.unlock() }
            var paths: [String] { lock.lock(); defer { lock.unlock() }; return storage }
        }
        let capture = PathCapture()
        let session = makeOrchestratorStubSession(
            ratingsMovies: #"[{"rating":9,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419"}}}]"#,
            postResponder: { request in
                capture.record(request.url?.path ?? "")
                return (200, #"{"deleted":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 0)
        #expect(result.ratingsPushed == 1)
        #expect(capture.paths.contains { $0.hasSuffix("/sync/ratings/remove") })
        #expect(try await database.fetchLatestTasteRating(mediaId: mediaId) == nil)
    }

    @Test("push sends local watchlist items with IMDb IDs to Trakt")
    func pushWatchlistSendsImdbIds() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Add local watchlist entry
        let entry = UserLibraryEntry(
            id: UUID().uuidString,
            mediaId: "movie-imdb-tt9876543",
            folderId: LibraryFolder.systemFolderID(for: .watchlist),
            listType: .watchlist,
            addedAt: Date()
        )
        try await database.addToLibrary(entry)

        final class PostState: @unchecked Sendable {
            var capturedPaths: [String] = []
            var capturedBodies: [Data] = []
            let lock = NSLock()
            func record(_ path: String, body: Data) {
                lock.lock()
                capturedPaths.append(path)
                capturedBodies.append(body)
                lock.unlock()
            }
            var paths: [String] { lock.lock(); defer { lock.unlock() }; return capturedPaths }
            var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return capturedBodies }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                let path = request.url?.path ?? ""
                postState.record(path, body: request.httpBody ?? Data())
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPushed == 1)
        #expect(postState.paths.contains { $0.hasSuffix("/sync/watchlist") })
        let body = try #require(postState.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])
        #expect(ids["imdb"] as? String == "tt9876543")
    }

    @Test("push watchlist sends OMDb composite series IDs as Trakt shows")
    func pushWatchlistUsesOMDbCompositeSeriesType() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.addToLibrary(
            UserLibraryEntry(
                id: UUID().uuidString,
                mediaId: "series-omdb-tt3581920",
                folderId: LibraryFolder.systemFolderID(for: .watchlist),
                listType: .watchlist,
                addedAt: Date()
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/watchlist") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":0,"shows":1,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let shows = try #require(json["shows"] as? [[String: Any]])
        let show = try #require(shows.first)
        let ids = try #require(show["ids"] as? [String: Any])

        #expect(result.watchlistPushed == 1)
        #expect(ids["imdb"] as? String == "tt3581920")
        #expect(json["movies"] == nil)
    }

    @Test("push watchlist sends TMDb-only entries with Trakt TMDb IDs")
    func pushWatchlistSendsTmdbOnlyEntries() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Add local entry with tmdb-style ID (no IMDb prefix)
        let entry = UserLibraryEntry(
            id: UUID().uuidString,
            mediaId: "tmdb-12345",
            folderId: LibraryFolder.systemFolderID(for: .watchlist),
            listType: .watchlist,
            addedAt: Date()
        )
        try await database.addToLibrary(entry)

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/watchlist") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.watchlistPushed == 1)
        #expect(ids["tmdb"] as? Int == 12_345)
        #expect(ids["imdb"] == nil)
    }

    @Test("push watchlist resolves legacy TMDb media IDs through cached OMDb IMDb aliases")
    func pushWatchlistResolvesLegacyTMDBMediaIdThroughCachedIMDbAlias() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-tmdb-438631",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.addToLibrary(
            UserLibraryEntry(
                id: UUID().uuidString,
                mediaId: "movie-tmdb-438631",
                folderId: LibraryFolder.systemFolderID(for: .watchlist),
                listType: .watchlist,
                addedAt: Date()
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/watchlist") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.watchlistPushed == 1)
        #expect(ids["imdb"] as? String == "tt1160419")
        #expect(ids["tmdb"] == nil)
    }

    @Test("push watchlist does not borrow movie IMDb aliases for same-numbered series TMDb IDs")
    func pushWatchlistKeepsSeriesTMDBNamespaceWhenOnlyMovieIMDbAliasExists() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1792811",
                type: .movie,
                title: "Teach You a Lesson",
                year: 2000,
                tmdbId: 276_161
            )
        )
        try await database.addToLibrary(
            UserLibraryEntry(
                id: UUID().uuidString,
                mediaId: "series-tmdb-276161",
                folderId: LibraryFolder.systemFolderID(for: .watchlist),
                listType: .watchlist,
                addedAt: Date()
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/watchlist") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":0,"shows":1,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let shows = try #require(json["shows"] as? [[String: Any]])
        let show = try #require(shows.first)
        let ids = try #require(show["ids"] as? [String: Any])

        #expect(result.watchlistPushed == 1)
        #expect(ids["tmdb"] as? Int == 276_161)
        #expect(ids["imdb"] == nil)
        #expect(json["movies"] == nil)
    }

    @Test("push skips malformed IMDb-like watchlist IDs")
    func pushSkipsMalformedImdbLikeWatchlistIds() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.addToLibrary(
            UserLibraryEntry(
                id: UUID().uuidString,
                mediaId: "ttnotanumber",
                folderId: LibraryFolder.systemFolderID(for: .watchlist),
                listType: .watchlist,
                addedAt: Date()
            )
        )

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var paths: [String] = []

            func record(_ path: String) {
                lock.lock()
                paths.append(path)
                lock.unlock()
            }
        }
        let postState = PostState()
        let session = makeOrchestratorStubSession(
            postResponder: { request in
                postState.record(request.url?.path ?? "")
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPushed == 0)
        #expect(postState.paths.isEmpty)
    }

    @Test("push ratings sends local rated events to Trakt")
    func pushRatingsSendsToTrakt() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        // Add a local rating
        let event = TasteEvent(
            userId: "default",
            mediaId: "tt1234567",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 8,
            source: .manual
        )
        try await database.saveTasteEvent(event)

        final class PostState: @unchecked Sendable {
            var capturedPaths: [String] = []
            let lock = NSLock()
            func record(_ path: String) { lock.lock(); capturedPaths.append(path); lock.unlock() }
            var paths: [String] { lock.lock(); defer { lock.unlock() }; return capturedPaths }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                let path = request.url?.path ?? ""
                postState.record(path)
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPushed == 1)
        #expect(postState.paths.contains { $0.hasSuffix("/sync/ratings") })
    }

    @Test("push ratings sends OMDb IMDb IDs in Trakt payloads")
    func pushRatingsUsesOMDbIMDbIdentifierPayload() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveMediaItem(
            MediaItem(id: "movie-omdb-tt1160419", type: .movie, title: "Dune", year: 2021)
        )
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-omdb-tt1160419",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 9,
                source: .manual
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/ratings") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.ratingsPushed == 1)
        #expect(ids["imdb"] as? String == "tt1160419")
        #expect(ids["tmdb"] == nil)
        #expect(movie["rating"] as? Int == 9)
        #expect(String(data: body, encoding: .utf8)?.contains("movie-omdb-tt1160419") == false)
    }

    @Test("push ratings sends OMDb composite series IDs as Trakt shows")
    func pushRatingsUsesOMDbCompositeSeriesType() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "series-omdb-tt0903747",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 10,
                source: .manual
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/ratings") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":0,"shows":1,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let shows = try #require(json["shows"] as? [[String: Any]])
        let show = try #require(shows.first)
        let ids = try #require(show["ids"] as? [String: Any])

        #expect(result.ratingsPushed == 1)
        #expect(ids["imdb"] as? String == "tt0903747")
        #expect(show["rating"] as? Int == 10)
        #expect(json["movies"] == nil)
    }

    @Test("push ratings resolves legacy TMDb media IDs through cached OMDb IMDb aliases")
    func pushRatingsResolvesLegacyTMDBMediaIdThroughCachedIMDbAlias() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-tmdb-438631",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveMediaItem(
            MediaItem(
                id: "tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-tmdb-438631",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 8,
                source: .manual
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/ratings") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.ratingsPushed == 1)
        #expect(ids["imdb"] as? String == "tt1160419")
        #expect(ids["tmdb"] == nil)
        #expect(movie["rating"] as? Int == 8)
    }

    @Test("push ratings does not borrow movie IMDb aliases for same-numbered series TMDb IDs")
    func pushRatingsKeepsSeriesTMDBNamespaceWhenOnlyMovieIMDbAliasExists() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1792811",
                type: .movie,
                title: "Teach You a Lesson",
                year: 2000,
                tmdbId: 276_161
            )
        )
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "series-tmdb-276161",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 9,
                source: .manual
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/ratings") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":0,"shows":1,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let shows = try #require(json["shows"] as? [[String: Any]])
        let show = try #require(shows.first)
        let ids = try #require(show["ids"] as? [String: Any])

        #expect(result.ratingsPushed == 1)
        #expect(ids["tmdb"] as? Int == 276_161)
        #expect(ids["imdb"] == nil)
        #expect(show["rating"] as? Int == 9)
        #expect(json["movies"] == nil)
    }

    @Test("push ratings deduplicates remote TMDb-only ratings through cached OMDb IMDb aliases")
    func pushRatingsDeduplicatesRemoteTMDBOnlyRatingThroughCachedIMDbAlias() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-omdb-tt1160419",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 8,
                source: .manual
            )
        )

        final class RequestState: @unchecked Sendable {
            private let lock = NSLock()
            private var postCount = 0

            func recordPost() {
                lock.lock()
                postCount += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return postCount
            }
        }
        let state = RequestState()

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":8,"rated_at":"2025-01-20","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"tmdb":438631}}}]
            """,
            postResponder: { _ in
                state.recordPost()
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPushed == 0)
        #expect(state.count == 0)
    }

    @Test("push ratings deduplicates remote typed TMDb ratings against legacy bare TMDb ratings")
    func pushRatingsDeduplicatesRemoteTypedTMDBRatingAgainstLegacyBareTMDBRating() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "tmdb-438631",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 8,
                source: .manual
            )
        )

        final class RequestState: @unchecked Sendable {
            private let lock = NSLock()
            private var postCount = 0

            func recordPost() {
                lock.lock()
                postCount += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return postCount
            }
        }
        let state = RequestState()

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":8,"rated_at":"2025-01-20","movie":{"title":"Dune","year":2021,"ids":{"trakt":222,"tmdb":438631}}}]
            """,
            postResponder: { _ in
                state.recordPost()
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPushed == 0)
        #expect(state.count == 0)
    }

    @Test("push ratings does not expand remote legacy TMDb dedupe through wrong-type cached IMDb aliases")
    func pushRatingsDoesNotExpandRemoteLegacyTMDBDedupeThroughWrongTypeCachedIMDbAliases() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1792811",
                type: .movie,
                title: "Teach You a Lesson",
                year: 2000,
                tmdbId: 276_161
            )
        )
        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-omdb-tt1792811",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 7,
                source: .manual
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            ratingsShows: """
            [{"rating":7,"rated_at":"2025-01-20","show":{"title":"Different Show","year":2025,"ids":{"trakt":333,"tmdb":276161}}}]
            """,
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/ratings") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.ratingsPushed == 1)
        #expect(ids["imdb"] as? String == "tt1792811")
        #expect(movie["rating"] as? Int == 7)
        #expect(json["shows"] == nil)
    }

    @Test("push ratings sends TMDb-only media IDs when no IMDb alias exists")
    func pushRatingsSendsTmdbOnlyMediaIdPayload() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "movie-tmdb-438631",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 8,
                source: .manual
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/ratings") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.ratingsPushed == 1)
        #expect(ids["tmdb"] as? Int == 438_631)
        #expect(ids["imdb"] == nil)
        #expect(movie["rating"] as? Int == 8)
    }

    @Test("push ratings skips malformed IMDb-like IDs")
    func pushRatingsSkipsMalformedImdbLikeIds() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "ttnotanumber",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 9,
                source: .manual
            )
        )

        let session = makeOrchestratorStubSession()
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPushed == 0)
    }

    @Test("push ratings normalizes one-to-hundred ratings to Trakt's ten-point scale")
    func pushRatingsNormalizesOneToHundredScale() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let event = TasteEvent(
            userId: "default",
            mediaId: "tt7654321",
            eventType: .rated,
            feedbackScale: .oneToHundred,
            feedbackValue: 67,
            source: .manual
        )
        try await database.saveTasteEvent(event)

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                postState.record(body: request.httpBody ?? Data())
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(postState.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let firstMovie = try #require(movies.first)

        #expect(result.ratingsPushed == 1)
        #expect(firstMovie["rating"] as? Int == 7)
    }

    @Test("push watchlist fails closed when remote deduplication fetch fails")
    func pushWatchlistSkipsWhenRemoteDeduplicationFetchFails() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.addToLibrary(
            UserLibraryEntry(
                id: UUID().uuidString,
                mediaId: "tt7777777",
                folderId: LibraryFolder.systemFolderID(for: .watchlist),
                listType: .watchlist,
                addedAt: Date()
            )
        )

        final class RequestState: @unchecked Sendable {
            private let lock = NSLock()
            private var postCount = 0

            func recordPost() {
                lock.lock()
                postCount += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return postCount
            }
        }
        let state = RequestState()

        let session = makeStubSession { request in
            let url = try #require(request.url)
            if request.httpMethod == "POST" {
                state.recordPost()
            }

            let response: HTTPURLResponse
            let body: String
            if url.path.hasSuffix("/sync/watchlist/movies") {
                response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
                body = #"{"error":"unavailable"}"#
            } else {
                response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                body = "[]"
            }
            return (response, Data(body.utf8))
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPushed == 0)
        #expect(result.errors.contains { $0.localizedCaseInsensitiveContains("watchlist") })
        #expect(state.count == 0)
    }

    @Test("push ratings skips when remote deduplication exceeds the configured page cap")
    func pushRatingsSkipsWhenRemoteDeduplicationHitsPageCap() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        try await database.saveTasteEvent(
            TasteEvent(
                userId: "default",
                mediaId: "tt1234000",
                eventType: .rated,
                feedbackScale: .oneToTen,
                feedbackValue: 9,
                source: .manual
            )
        )

        final class RequestState: @unchecked Sendable {
            private let lock = NSLock()
            private var postCount = 0

            func recordPost() {
                lock.lock()
                postCount += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return postCount
            }
        }
        let state = RequestState()

        let fullRatingsPage = "[" + (0..<50).map { index in
            """
            {"rating":8,"rated_at":"2025-01-20","movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index),"imdb":"tt\(String(format: "%07d", index))"}}}
            """
        }.joined(separator: ",") + "]"

        let session = makeStubSession { request in
            let url = try #require(request.url)
            if request.httpMethod == "POST" {
                state.recordPost()
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path.hasSuffix("/sync/ratings/movies") {
                return (response, Data(fullRatingsPage.utf8))
            }
            return (response, Data("[]".utf8))
        }

        let service = TraktSyncService(clientId: "test-client", clientSecret: "test-secret", session: session)
        let orchestrator = TraktSyncOrchestrator(
            traktService: service,
            database: database,
            settingsManager: settings,
            maxHistoryPages: 1
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPushed == 0)
        #expect(result.errors.contains { $0.localizedCaseInsensitiveContains("ratings") && $0.localizedCaseInsensitiveContains("cap") })
        #expect(state.count == 0)
    }
}

// MARK: - Toggle Settings Tests

@Suite("TraktSyncOrchestrator - Settings Toggles", .serialized)
struct TraktSyncOrchestratorToggleTests {

    @Test("sync respects watchlist toggle disabled")
    func syncRespectsWatchlistToggle() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 0)
        #expect(result.watchlistPushed == 0)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.isEmpty)
    }

    @Test("sync respects history toggle disabled")
    func syncRespectsHistoryToggle() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1,"watched_at":"2025-08-01","action":"watch","movie":{"title":"Test","year":2025,"ids":{"trakt":1,"imdb":"tt1111111"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
    }

    @Test("sync respects ratings toggle disabled")
    func syncRespectsRatingsToggle() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            ratingsMovies: """
            [{"rating":9,"rated_at":"2025-01-20","movie":{"title":"Test","year":2025,"ids":{"trakt":1,"imdb":"tt2222222"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.ratingsPulled == 0)
        #expect(result.ratingsPushed == 0)
    }

    @Test("sync with all toggles enabled syncs everything")
    func syncWithAllTogglesEnabled() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419"}}}]
            """,
            ratingsMovies: """
            [{"rating":8,"rated_at":"2025-01-20","movie":{"title":"Arrival","year":2016,"ids":{"trakt":50,"imdb":"tt2543164"}}}]
            """,
            historyMovies: """
            [{"id":1,"watched_at":"2025-08-01","action":"watch","movie":{"title":"Opp","year":2023,"ids":{"trakt":555,"imdb":"tt15398776"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 1)
        #expect(result.ratingsPulled == 1)
        #expect(result.historyPulled == 1)
    }
}

// MARK: - Error Resilience Tests

@Suite("TraktSyncOrchestrator - Error Resilience", .serialized)
struct TraktSyncOrchestratorErrorResilienceTests {

    @Test("sync error aggregation redacts URLs and provider credentials")
    func syncErrorAggregationRedactsSensitiveValues() {
        let message = TraktSyncOrchestrator.sanitizedSyncError(
            prefix: "Push watchlist tt1234567",
            error: SecretBearingOrchestratorError()
        )

        #expect(message.contains("Push watchlist tt1234567"))
        // Batch 53c: hidden values are left out of shown text, not shown as "REDACTED".
        #expect(!message.contains("REDACTED"))
        #expect(!message.contains("trakt-client-id-value"))
        #expect(!message.contains("provider-api-key-value"))
        #expect(!message.contains("traktBearerTokenValue1234567890"))
        #expect(!message.contains("tmdb-secret-value"))
    }

    @Test("partial API failure does not block other operations")
    func partialFailureDoesNotBlock() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)
        try await settings.setString(key: SettingsKeys.traktLastSyncDate, value: "2025-01-01T00:00:00Z")

        // Watchlist movies endpoint returns 500, but history works
        let session = makeStubSession { request in
            let path = request.url?.path ?? ""
            let url = request.url!

            if path.hasSuffix("/sync/watchlist/movies") {
                let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            if path.hasSuffix("/sync/watchlist/shows") {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data("[]".utf8))
            }
            if path.contains("/sync/history/movies") {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = """
                [{"id":1,"watched_at":"2025-08-01","action":"watch","movie":{"title":"Test","year":2025,"ids":{"trakt":1,"imdb":"tt9999999"}}}]
                """
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let defaultBody: String
            if request.httpMethod == "POST" {
                defaultBody = #"{"added":{"movies":1,"shows":0,"episodes":0}}"#
            } else {
                defaultBody = "[]"
            }
            return (response, Data(defaultBody.utf8))
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        // Watchlist pull should have an error for the movies endpoint
        #expect(result.hasErrors)
        // History should still have been pulled successfully
        #expect(result.historyPulled == 1)
        let historyEntries = try await database.fetchLibraryEntries(listType: .history)
        #expect(historyEntries.count == 1)

        let after = try await settings.getString(key: SettingsKeys.traktLastSyncDate)
        #expect(after != nil)
        #expect(after != "2025-01-01T00:00:00Z")
        let afterValue = try #require(after)
        #expect(ISO8601DateFormatter().date(from: afterValue) != nil)
    }

    @Test("sync leaves last sync date unchanged when every enabled operation fails")
    func syncPreservesLastSyncDateOnTotalFailure() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)
        try await settings.setString(key: SettingsKeys.traktLastSyncDate, value: "2025-01-01T00:00:00Z")

        let session = makeStubSession { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.hasErrors)
        let after = try await settings.getString(key: SettingsKeys.traktLastSyncDate)
        #expect(after == "2025-01-01T00:00:00Z")
    }

    @Test("cancelling sync stops further watchlist writes without surfacing an error")
    func syncCancellationStopsFurtherWatchlistWrites() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let pageTracker = CancellationPageTracker()
        let session = makeStubSession { request in
            let url = try #require(request.url)
            let path = url.path

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.hasSuffix("/sync/watchlist/movies") {
                let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name == "page" })?
                    .value
                    .flatMap(Int.init) ?? 1
                pageTracker.record(page)

                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if page == 1 {
                    let body = "[" + (0..<50).map { index in
                        """
                        {"rank":\(index + 1),"movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index + 1),"imdb":"tt\(String(format: "%07d", index))"}}}
                        """
                    }.joined(separator: ",") + "]"
                    return (response, Data(body.utf8))
                }

                Thread.sleep(forTimeInterval: 0.25)
                let body = """
                [{"rank":51,"movie":{"title":"Late Page","year":2025,"ids":{"trakt":51,"imdb":"tt7654321"}}}]
                """
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let syncTask = Task { await orchestrator.sync() }
        let deadline = Date().addingTimeInterval(5)
        while !pageTracker.hasSeen(2) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(pageTracker.hasSeen(2))
        syncTask.cancel()
        let result = await syncTask.value

        #expect(!result.hasErrors)
        #expect(result.watchlistPulled == 0)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.isEmpty)
    }

    @Test("empty remote returns zero counts with no errors")
    func emptyRemoteReturnsZeroCounts() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        let session = makeOrchestratorStubSession()
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 0)
        #expect(result.watchlistPushed == 0)
        #expect(result.ratingsPulled == 0)
        #expect(result.ratingsPushed == 0)
        #expect(result.historyPulled == 0)
        #expect(!result.hasErrors)
    }

    @Test("sync records last sync date in settings")
    func syncRecordsLastSyncDate() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession()
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        // Confirm no date before sync
        let before = try await settings.getString(key: SettingsKeys.traktLastSyncDate)
        #expect(before == nil)

        _ = await orchestrator.sync()

        let after = try await settings.getString(key: SettingsKeys.traktLastSyncDate)
        #expect(after != nil)
        // Should be a valid ISO 8601 date
        let formatter = ISO8601DateFormatter()
        #expect(formatter.date(from: after!) != nil)
    }
}

// MARK: - SyncResult Tests

@Suite("TraktSyncOrchestrator.SyncResult")
struct SyncResultTests {

    @Test("summary describes up to date when no changes and no errors")
    func summaryUpToDate() {
        let result = TraktSyncOrchestrator.SyncResult()
        #expect(result.summary == "Everything is up to date.")
    }

    @Test("summary lists pulled and pushed counts")
    func summaryListsCounts() {
        var result = TraktSyncOrchestrator.SyncResult()
        result.watchlistPulled = 3
        result.ratingsPushed = 2
        #expect(result.summary.contains("3 watchlist pulled"))
        #expect(result.summary.contains("2 ratings pushed"))
    }

    @Test("summary includes error count")
    func summaryIncludesErrors() {
        var result = TraktSyncOrchestrator.SyncResult()
        result.errors = ["error1", "error2"]
        #expect(result.summary.contains("2 error(s)"))
    }

    @Test("totalPulled aggregates all pull counts")
    func totalPulledAggregates() {
        var result = TraktSyncOrchestrator.SyncResult()
        result.watchlistPulled = 1
        result.ratingsPulled = 2
        result.historyPulled = 3
        #expect(result.totalPulled == 6)
    }

    @Test("totalPushed aggregates all push counts")
    func totalPushedAggregates() {
        var result = TraktSyncOrchestrator.SyncResult()
        result.watchlistPushed = 4
        result.ratingsPushed = 5
        result.historyPushed = 3
        #expect(result.totalPushed == 12)
    }

    @Test("hasErrors is false when errors array is empty")
    func hasErrorsFalseWhenEmpty() {
        let result = TraktSyncOrchestrator.SyncResult()
        #expect(!result.hasErrors)
    }

    @Test("hasErrors is true when errors array is non-empty")
    func hasErrorsTrueWhenNonEmpty() {
        var result = TraktSyncOrchestrator.SyncResult()
        result.errors = ["something failed"]
        #expect(result.hasErrors)
    }

    @Test("summary includes history pushed count")
    func summaryIncludesHistoryPushed() {
        var result = TraktSyncOrchestrator.SyncResult()
        result.historyPushed = 5
        #expect(result.summary.contains("5 history pushed"))
    }
}

// MARK: - History Pull -> WatchHistory Tests

@Suite("TraktSyncOrchestrator - History Pull WatchHistory", .serialized)
struct TraktSyncOrchestratorHistoryPullWatchHistoryTests {

    @Test func undatedRemoteHistoryCannotReplaceLocalMovieOrEpisodeResume() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)
        let movie = "movie-tmdb-550"
        let series = "series-tmdb-550"
        let recent = Date().addingTimeInterval(-60)
        try await database.writeInTransaction { raw in
            try MediaItem(id: movie, type: .movie, title: "Movie", tmdbId: 550).save(raw)
            try MediaItem(id: series, type: .series, title: "Series", tmdbId: 550).save(raw)
            try WatchHistory(id: "movie", mediaId: movie, title: "Movie", progress: 90, duration: 300,
                             watchedAt: recent, isCompleted: false).save(raw)
            try WatchHistory(id: "episode", mediaId: series, episodeId: "series-tmdb-550-s1e2",
                             title: "Series", progress: 65, duration: 300, watchedAt: recent,
                             isCompleted: false).save(raw)
        }
        let before = try await database.fetchWatchHistory()
        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1,"movie":{"title":"Movie","ids":{"tmdb":550}}},
             {"id":2,"watched_at":"","movie":{"title":"Movie","ids":{"tmdb":550}}}]
            """,
            historyShows: """
            [{"id":3,"watched_at":null,"show":{"title":"Series","ids":{"tmdb":550}},"episode":{"season":1,"number":2}},
             {"id":4,"watched_at":"invalid","show":{"title":"Series","ids":{"tmdb":550}},"episode":{"season":1,"number":2}},
             {"id":5,"watched_at":"2020-01-01T00:00:00Z","show":{"title":"Series","ids":{"tmdb":550}},"episode":{"season":1,"number":2}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: UUID().uuidString, refresh: nil)
        let first = await orchestrator.sync()
        let second = await orchestrator.sync()
        #expect(first.historyPulled == 1)
        #expect(second.historyPulled == 0)
        let after = try await database.fetchWatchHistory()
        #expect(after.filter { !$0.isCompleted } == before)
        let completed = after.filter(\.isCompleted)
        #expect(completed.count == 1)
        #expect(completed.first?.mediaId == series)
        #expect(completed.first?.episodeId == "s01e02")
        #expect(completed.first?.watchedAt == Date(timeIntervalSince1970: 1_577_836_800))
        let history = try await database.fetchLibraryEntries(listType: .history)
        #expect(history.map(\.mediaId) == [series])
    }

    @Test("pull history creates WatchHistory records with correct fields")
    func pullHistoryCreatesWatchHistoryRecords() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1001,"watched_at":"2025-06-15T20:30:00.000Z","action":"watch","movie":{"title":"Arrival","year":2016,"ids":{"trakt":50,"imdb":"tt2543164"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 1)

        let record = try await database.fetchWatchHistory(mediaId: "movie-omdb-tt2543164")
        #expect(record != nil)
        #expect(record?.title == "Arrival")
        #expect(record?.isCompleted == true)
        #expect(record?.progress == 0)
        #expect(record?.duration == 0)
        #expect(record?.quality == nil)
        #expect(record?.debridService == nil)
        #expect(record?.streamURL == nil)
        #expect(record?.mediaId == "movie-omdb-tt2543164")
    }

    @Test("pull history stores remote IMDb entries under existing OMDb media IDs")
    func pullHistoryStoresRemoteIMDbEntriesUnderExistingOMDbMediaID() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt2543164",
                type: .movie,
                title: "Arrival",
                year: 2016
            )
        )

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1001,"watched_at":"2025-06-15T20:30:00.000Z","action":"watch","movie":{"title":"Arrival","year":2016,"ids":{"trakt":50,"imdb":"tt2543164"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 1)
        let record = try #require(try await database.fetchWatchHistory(mediaId: "movie-omdb-tt2543164"))
        #expect(record.mediaId == "movie-omdb-tt2543164")

        let entries = try await database.fetchLibraryEntries(listType: .history)
        #expect(entries.count == 1)
        #expect(entries[0].mediaId == "movie-omdb-tt2543164")
        #expect(try await database.fetchMediaItem(id: "tt2543164") == nil)
    }

    @Test("pull history skips items already in WatchHistory")
    func pullHistorySkipsExistingWatchHistory() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let remoteWatchedAt = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: 2025,
            month: 6,
            day: 15
        ).date!

        // Pre-populate WatchHistory
        let existingHistory = WatchHistory(
            id: UUID().uuidString,
            mediaId: "tt2543164",
            title: "Arrival",
            progress: 7200,
            duration: 7200,
            watchedAt: remoteWatchedAt,
            isCompleted: true
        )
        try await database.saveWatchHistory(existingHistory)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1001,"watched_at":"2025-06-15","action":"watch","movie":{"title":"Arrival","year":2016,"ids":{"trakt":50,"imdb":"tt2543164"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
    }

    @Test("pull history keeps distinct rewatches")
    func pullHistoryKeepsDistinctRewatches() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1001,"watched_at":"2025-06-15T10:00:00Z","action":"watch","movie":{"title":"Arrival","year":2016,"ids":{"trakt":50,"imdb":"tt2543164"}}},
             {"id":1002,"watched_at":"2025-06-16T10:00:00Z","action":"watch","movie":{"title":"Arrival","year":2016,"ids":{"trakt":50,"imdb":"tt2543164"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let completedEntries = try await database.fetchCompletedWatchHistory(limit: 10)
            .filter { $0.mediaId == "movie-omdb-tt2543164" }

        #expect(result.historyPulled == 2)
        #expect(completedEntries.count == 2)
    }

    @Test("pull history handles shows as well as movies")
    func pullHistoryHandlesShows() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            historyShows: """
            [{"id":2001,"watched_at":"2026-02-01T14:00:00.000Z","action":"watch","show":{"title":"Breaking Bad","year":2008,"ids":{"trakt":10,"imdb":"tt0903747"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 1)
        let record = try await database.fetchWatchHistory(mediaId: "series-omdb-tt0903747")
        #expect(record?.title == "Breaking Bad")
        #expect(record?.isCompleted == true)
        #expect(record?.mediaId == "series-omdb-tt0903747")
    }

    @Test("pull history deduplicates episodes across local and Trakt episode ID formats")
    func pullHistoryDeduplicatesEpisodeAliases() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let watchedAt = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: 2025,
            month: 9,
            day: 1
        ).date!

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt0903747",
                episodeId: "show-tt0903747-s1e2",
                title: "Local S1E2",
                progress: 3600,
                duration: 3600,
                watchedAt: watchedAt,
                isCompleted: true
            )
        )

        let session = makeOrchestratorStubSession(
            historyShows: """
            [{"id":2102,"watched_at":"2025-09-01","action":"watch","show":{"title":"Breaking Bad","year":2008,"ids":{"trakt":10,"imdb":"tt0903747"}},"episode":{"season":1,"number":2,"title":"Cat's in the Bag...","ids":{"trakt":12,"imdb":"tt0959621","tmdb":62086}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let completedEntries = try await database.fetchCompletedWatchHistory(limit: 10)
            .filter { $0.mediaId == "tt0903747" }

        #expect(result.historyPulled == 0)
        #expect(completedEntries.count == 1)
    }

    @Test("pull history items without IMDb or TMDB IDs are skipped")
    func pullHistorySkipsItemsWithoutIds() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Item with no imdb and no tmdb
        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":3001,"watched_at":"2025-08-01","action":"watch","movie":{"title":"NoIds","year":2025,"ids":{"trakt":999}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
        let all = try await database.fetchWatchHistory(limit: 100)
        #expect(all.isEmpty)
    }

    @Test("pull history uses typed tmdb fallback ID when IMDb missing")
    func pullHistoryUsesTmdbFallback() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":4001,"watched_at":"2025-08-01","action":"watch","movie":{"title":"TmdbOnly","year":2025,"ids":{"trakt":1,"tmdb":77777}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 1)
        let record = try await database.fetchWatchHistory(mediaId: "movie-tmdb-77777")
        #expect(record != nil)
        #expect(record?.title == "TmdbOnly")
    }
}

// MARK: - History Push Tests

@Suite("TraktSyncOrchestrator - History Push", .serialized)
struct TraktSyncOrchestratorHistoryPushTests {

    @Test("push sends completed local watch history to Trakt")
    func pushHistorySendsCompletedEntries() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Add completed local watch history with IMDb ID
        let history = WatchHistory(
            id: UUID().uuidString,
            mediaId: "movie-imdb-tt1234567",
            title: "Test Movie",
            progress: 7200,
            duration: 7200,
            watchedAt: Date(),
            isCompleted: true
        )
        try await database.saveWatchHistory(history)

        final class PostState: @unchecked Sendable {
            var capturedPaths: [String] = []
            var capturedBodies: [Data] = []
            let lock = NSLock()
            func record(_ path: String, body: Data) {
                lock.lock()
                capturedPaths.append(path)
                capturedBodies.append(body)
                lock.unlock()
            }
            var paths: [String] { lock.lock(); defer { lock.unlock() }; return capturedPaths }
            var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return capturedBodies }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                let path = request.url?.path ?? ""
                postState.record(path, body: request.httpBody ?? Data())
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPushed == 1)
        #expect(postState.paths.contains { $0.hasSuffix("/sync/history") })
        let body = try #require(postState.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])
        #expect(ids["imdb"] as? String == "tt1234567")
    }

    @Test("push history sends OMDb composite series IDs as Trakt shows")
    func pushHistoryUsesOMDbCompositeSeriesType() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "series-omdb-tt0903747",
                title: "Breaking Bad",
                progress: 3_600,
                duration: 3_600,
                watchedAt: Date(),
                isCompleted: true
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/history") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":0,"shows":1,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let shows = try #require(json["shows"] as? [[String: Any]])
        let show = try #require(shows.first)
        let ids = try #require(show["ids"] as? [String: Any])

        #expect(result.historyPushed == 1)
        #expect(ids["imdb"] as? String == "tt0903747")
        #expect(show["watched_at"] != nil)
        #expect(json["movies"] == nil)
    }

    @Test("push skips non-completed watch history entries")
    func pushHistorySkipsIncomplete() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Add incomplete local watch history (isCompleted = false)
        let history = WatchHistory(
            id: UUID().uuidString,
            mediaId: "tt1234567",
            title: "Test Movie",
            progress: 1800,
            duration: 7200,
            watchedAt: Date(),
            isCompleted: false
        )
        try await database.saveWatchHistory(history)

        let session = makeOrchestratorStubSession()
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        // fetchCompletedWatchHistory only returns completed entries
        #expect(result.historyPushed == 0)
    }

    @Test("push history sends TMDb-only media IDs when no IMDb alias exists")
    func pushHistorySendsTmdbOnlyMediaIdPayload() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Add completed entry with tmdb-style ID (no IMDb prefix)
        let history = WatchHistory(
            id: UUID().uuidString,
            mediaId: "tmdb-99999",
            title: "TMDB Movie",
            progress: 7200,
            duration: 7200,
            watchedAt: Date(),
            isCompleted: true
        )
        try await database.saveWatchHistory(history)

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/history") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.historyPushed == 1)
        #expect(ids["tmdb"] as? Int == 99_999)
        #expect(ids["imdb"] == nil)
    }

    @Test("push history resolves legacy TMDb media IDs through cached OMDb IMDb aliases")
    func pushHistoryResolvesLegacyTMDBMediaIdThroughCachedIMDbAlias() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveMediaItem(
            MediaItem(
                id: "movie-tmdb-438631",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveMediaItem(
            MediaItem(
                id: "movie-omdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438_631
            )
        )
        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "movie-tmdb-438631",
                title: "Dune",
                progress: 7_200,
                duration: 7_200,
                watchedAt: Date(),
                isCompleted: true
            )
        )

        final class BodyCapture: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var bodies: [Data] = []

            func record(_ body: Data) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
        }
        let capture = BodyCapture()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                if request.url?.path.hasSuffix("/sync/history") == true {
                    capture.record(request.httpBody ?? Data())
                }
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        let body = try #require(capture.bodies.first)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let movies = try #require(json["movies"] as? [[String: Any]])
        let movie = try #require(movies.first)
        let ids = try #require(movie["ids"] as? [String: Any])

        #expect(result.historyPushed == 1)
        #expect(ids["imdb"] as? String == "tt1160419")
        #expect(ids["tmdb"] == nil)
    }

    @Test("push history skips malformed IMDb-like media IDs")
    func pushHistorySkipsMalformedImdbLikeMediaIds() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "ttnotanumber",
                title: "Bad IMDb Movie",
                progress: 7200,
                duration: 7200,
                watchedAt: Date(),
                isCompleted: true
            )
        )

        let session = makeOrchestratorStubSession()
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPushed == 0)
    }

    @Test("push history skips malformed episode IDs instead of marking the whole show")
    func pushHistorySkipsMalformedEpisodeIds() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt0903747",
                episodeId: "ttnotanumber",
                title: "Bad Episode",
                progress: 3600,
                duration: 3600,
                watchedAt: Date(),
                isCompleted: true
            )
        )

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var paths: [String] = []

            func record(_ path: String) {
                lock.lock()
                paths.append(path)
                lock.unlock()
            }
        }
        let postState = PostState()
        let session = makeOrchestratorStubSession(
            postResponder: { request in
                postState.record(request.url?.path ?? "")
                return (200, #"{"added":{"movies":0,"shows":1,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPushed == 0)
        #expect(postState.paths.isEmpty)
    }

    @Test("push deduplicates against remote Trakt history")
    func pushHistoryDeduplicatesAgainstRemote() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let remoteWatchedAt = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: 2025,
            month: 8,
            day: 1
        ).date!

        // Add completed local history that already exists on Trakt
        let history = WatchHistory(
            id: UUID().uuidString,
            mediaId: "tt1234567",
            title: "Already On Trakt",
            progress: 7200,
            duration: 7200,
            watchedAt: remoteWatchedAt,
            isCompleted: true
        )
        try await database.saveWatchHistory(history)

        // Remote history already has this item
        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":5001,"watched_at":"2025-08-01","action":"watch","movie":{"title":"Already On Trakt","year":2025,"ids":{"trakt":1,"imdb":"tt1234567"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        // Pull should be 0 (already exists locally), push should be 0 (already on remote)
        #expect(result.historyPulled == 0)
        #expect(result.historyPushed == 0)
    }

    @Test("push history deduplicates remote episodes with season aliases")
    func pushHistoryDeduplicatesEpisodeAliasesAgainstRemote() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let watchedAt = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: 2025,
            month: 9,
            day: 1
        ).date!

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt0903747",
                episodeId: "tmdb-1396-s1e2",
                title: "Local S1E2",
                progress: 3600,
                duration: 3600,
                watchedAt: watchedAt,
                isCompleted: true
            )
        )

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var paths: [String] = []

            func record(_ path: String) {
                lock.lock()
                paths.append(path)
                lock.unlock()
            }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            historyShows: """
            [{"id":2102,"watched_at":"2025-09-01","action":"watch","show":{"title":"Breaking Bad","year":2008,"ids":{"trakt":10,"imdb":"tt0903747"}},"episode":{"season":1,"number":2,"title":"Cat's in the Bag...","ids":{"trakt":12,"imdb":"tt0959621","tmdb":62086}}}]
            """,
            postResponder: { request in
                postState.record(request.url?.path ?? "")
                return (200, #"{"added":{"movies":0,"shows":0,"episodes":1}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
        #expect(result.historyPushed == 0)
        #expect(postState.paths.isEmpty)
    }

    @Test("push history deduplicates remote episodes with OMDb episode aliases")
    func pushHistoryDeduplicatesOMDbEpisodeAliasesAgainstRemote() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let watchedAt = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: 2025,
            month: 9,
            day: 1
        ).date!

        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt0903747",
                episodeId: "episode-omdb-TT0959621",
                title: "Local S1E2",
                progress: 3600,
                duration: 3600,
                watchedAt: watchedAt,
                isCompleted: true
            )
        )

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var paths: [String] = []

            func record(_ path: String) {
                lock.lock()
                paths.append(path)
                lock.unlock()
            }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            historyShows: """
            [{"id":2102,"watched_at":"2025-09-01","action":"watch","show":{"title":"Breaking Bad","year":2008,"ids":{"trakt":10,"imdb":"tt0903747"}},"episode":{"season":1,"number":2,"title":"Cat's in the Bag...","ids":{"trakt":12,"imdb":"tt0959621","tmdb":62086}}}]
            """,
            postResponder: { request in
                postState.record(request.url?.path ?? "")
                return (200, #"{"added":{"movies":0,"shows":0,"episodes":1}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
        #expect(result.historyPushed == 0)
        #expect(postState.paths.isEmpty)
    }

    @Test("push sends multiple completed entries")
    func pushHistorySendsMultipleEntries() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Add two completed local entries
        for imdb in ["tt1111111", "tt2222222"] {
            let history = WatchHistory(
                id: UUID().uuidString,
                mediaId: imdb,
                title: "Movie \(imdb)",
                progress: 7200,
                duration: 7200,
                watchedAt: Date(),
                isCompleted: true
            )
            try await database.saveWatchHistory(history)
        }

        let session = makeOrchestratorStubSession(
            postResponder: { _ in
                (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPushed == 2)
    }

    @Test("push sends distinct rewatches for the same title")
    func pushHistorySendsDistinctRewatches() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let watchedAtA = Date(timeIntervalSince1970: 1_720_000_000)
        let watchedAtB = watchedAtA.addingTimeInterval(86_400)
        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt1111222",
                title: "Repeat Watch",
                progress: 7200,
                duration: 7200,
                watchedAt: watchedAtA,
                isCompleted: true
            )
        )
        try await database.saveWatchHistory(
            WatchHistory(
                id: UUID().uuidString,
                mediaId: "tt1111222",
                title: "Repeat Watch",
                progress: 7200,
                duration: 7200,
                watchedAt: watchedAtB,
                isCompleted: true
            )
        )

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var paths: [String] = []

            func record(path: String) {
                lock.lock()
                paths.append(path)
                lock.unlock()
            }
        }
        let postState = PostState()

        let session = makeOrchestratorStubSession(
            postResponder: { request in
                postState.record(path: request.url?.path ?? "")
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPushed == 2)
        #expect(postState.paths.filter { $0.hasSuffix("/sync/history") }.count == 2)
    }
}

// MARK: - History Pagination Tests

@Suite("TraktSyncOrchestrator - History Pagination", .serialized)
struct TraktSyncOrchestratorHistoryPaginationTests {

    /// Generates a JSON array of N Trakt history movie items with sequential IMDb IDs.
    private func generateHistoryMovieItems(count: Int, startIndex: Int = 0) -> String {
        let items = (0..<count).map { i in
            let index = startIndex + i
            let imdb = String(format: "tt%07d", index)
            return """
            {"id":\(index),"watched_at":"2025-08-01","action":"watch","movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index),"imdb":"\(imdb)"}}}
            """
        }
        return "[\(items.joined(separator: ","))]"
    }

    @Test("pagination fetches multiple pages when first page is full")
    func paginationFetchesMultiplePages() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Page 1: 50 items (full page), Page 2: 10 items (partial, stops paging)
        let page1 = generateHistoryMovieItems(count: 50, startIndex: 0)
        let page2 = generateHistoryMovieItems(count: 10, startIndex: 50)

        final class PageTracker: @unchecked Sendable {
            var requestedPages: [Int] = []
            let lock = NSLock()
            func record(_ page: Int) { lock.lock(); requestedPages.append(page); lock.unlock() }
            var pages: [Int] { lock.lock(); defer { lock.unlock() }; return requestedPages }
        }
        let pageTracker = PageTracker()

        let session = makeStubSession { request in
            let url = request.url!
            let path = url.path
            let query = url.query ?? ""

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.contains("/sync/history/movies") {
                // Extract page number
                let pageParam = query.components(separatedBy: "&")
                    .first(where: { $0.hasPrefix("page=") })
                    .flatMap { $0.components(separatedBy: "=").last }
                    .flatMap { Int($0) } ?? 1
                pageTracker.record(pageParam)

                let body: String
                if pageParam == 1 { body = page1 }
                else if pageParam == 2 { body = page2 }
                else { body = "[]" }

                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        // Should have pulled 60 total items (50 from page 1 + 10 from page 2)
        #expect(result.historyPulled == 60)

        // Verify both pages were requested
        let moviePages = pageTracker.pages.sorted()
        #expect(moviePages.contains(1))
        #expect(moviePages.contains(2))

        // Verify WatchHistory records exist
        let allHistory = try await database.fetchWatchHistory(limit: 100)
        #expect(allHistory.count == 60)
    }

    @Test("default pagination continues past the old 20-page limit")
    func defaultPaginationContinuesPastTwentyPages() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        final class PageTracker: @unchecked Sendable {
            var requestedPages: [Int] = []
            let lock = NSLock()
            func record(_ page: Int) { lock.lock(); requestedPages.append(page); lock.unlock() }
            var pages: [Int] { lock.lock(); defer { lock.unlock() }; return requestedPages }
        }
        let pageTracker = PageTracker()

        let session = makeStubSession { request in
            let url = request.url!
            let path = url.path
            let query = url.query ?? ""

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.contains("/sync/history/movies") {
                let pageParam = query.components(separatedBy: "&")
                    .first(where: { $0.hasPrefix("page=") })
                    .flatMap { $0.components(separatedBy: "=").last }
                    .flatMap { Int($0) } ?? 1
                pageTracker.record(pageParam)

                let body: String
                if pageParam <= 20 {
                    body = generateHistoryMovieItems(count: 50, startIndex: (pageParam - 1) * 50)
                } else if pageParam == 21 {
                    body = generateHistoryMovieItems(count: 1, startIndex: 1000)
                } else {
                    body = "[]"
                }

                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 1001)
        let moviePages = Set(pageTracker.pages)
        #expect(moviePages.contains(20))
        #expect(moviePages.contains(21))
        #expect(!result.hasErrors)
    }

    @Test("pagination stops when page has fewer than 50 items")
    func paginationStopsOnPartialPage() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Only 10 items on page 1 — should NOT request page 2
        let page1 = generateHistoryMovieItems(count: 10, startIndex: 0)

        final class PageTracker: @unchecked Sendable {
            var requestedPages: [Int] = []
            let lock = NSLock()
            func record(_ page: Int) { lock.lock(); requestedPages.append(page); lock.unlock() }
            var pages: [Int] { lock.lock(); defer { lock.unlock() }; return requestedPages }
        }
        let pageTracker = PageTracker()

        let session = makeStubSession { request in
            let url = request.url!
            let path = url.path
            let query = url.query ?? ""

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.contains("/sync/history/movies") {
                let pageParam = query.components(separatedBy: "&")
                    .first(where: { $0.hasPrefix("page=") })
                    .flatMap { $0.components(separatedBy: "=").last }
                    .flatMap { Int($0) } ?? 1
                pageTracker.record(pageParam)

                let body = pageParam == 1 ? page1 : "[]"
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }

        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 10)
        // Should only have requested page 1 for movies (push dedup also requests page 1,
        // so we check that page 2 was never requested rather than counting exact requests)
        let moviePages = Set(pageTracker.pages)
        #expect(moviePages.contains(1))
        #expect(!moviePages.contains(2))
    }

    @Test("pagination respects max page limit")
    func paginationRespectsMaxPageLimit() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        final class PageTracker: @unchecked Sendable {
            var maxPageRequested = 0
            let lock = NSLock()
            func record(_ page: Int) { lock.lock(); maxPageRequested = max(maxPageRequested, page); lock.unlock() }
            var maxPage: Int { lock.lock(); defer { lock.unlock() }; return maxPageRequested }
        }
        let pageTracker = PageTracker()

        // Use a small cap (3 pages) to keep the test fast while verifying capping behavior.
        let testMaxPages = 3
        let session = makeStubSession { request in
            let url = request.url!
            let path = url.path
            let query = url.query ?? ""

            if request.httpMethod == "POST" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            if path.contains("/sync/history/movies") {
                let pageParam = query.components(separatedBy: "&")
                    .first(where: { $0.hasPrefix("page=") })
                    .flatMap { $0.components(separatedBy: "=").last }
                    .flatMap { Int($0) } ?? 1
                pageTracker.record(pageParam)

                // Generate unique items per page so they don't get deduplicated
                let startIndex = (pageParam - 1) * 50
                let items = (0..<50).map { i in
                    let index = startIndex + i
                    let imdb = String(format: "tt%07d", index)
                    return """
                    {"id":\(index),"watched_at":"2025-08-01","action":"watch","movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index),"imdb":"\(imdb)"}}}
                    """
                }
                let body = "[\(items.joined(separator: ","))]"
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("[]".utf8))
        }

        let (_, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        // Create orchestrator with reduced page cap for fast testing
        let orchestrator = TraktSyncOrchestrator(
            traktService: service,
            database: database,
            settingsManager: settings,
            maxHistoryPages: testMaxPages
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        // Should stop at testMaxPages even though each page returns 50 items.
        // The resource is collected before commit, so an unterminated capped
        // response fails closed without saving partial history pages.
        #expect(pageTracker.maxPage <= testMaxPages)
        #expect(pageTracker.maxPage > 1) // Multiple pages were fetched
        #expect(result.historyPulled == 0)
        #expect(try await database.fetchWatchHistory(limit: 500).isEmpty)
        #expect(result.errors.contains {
            $0.localizedCaseInsensitiveContains("history")
                && $0.localizedCaseInsensitiveContains("cap")
        })
    }

    @Test("history pull rejects an oversized aggregate item set before local commit")
    func historyPullRejectsOversizedAggregateItemSetBeforeCommit() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let oversizedPage = generateHistoryMovieItems(count: 51)
        let session = makeStubSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path.contains("/sync/history/movies") {
                return (response, Data(oversizedPage.utf8))
            }
            return (response, Data("[]".utf8))
        }
        let service = TraktSyncService(
            clientId: "test-client",
            clientSecret: "test-secret",
            session: session
        )
        let limits = TraktSyncWorkLimits(
            maxPagesPerResource: 10,
            maxItemsPerResource: 50,
            maxPageRequestsPerSync: 100,
            maxItemsPerSync: 1_000,
            maxDuration: .seconds(30)
        )
        let orchestrator = TraktSyncOrchestrator(
            traktService: service,
            database: database,
            settingsManager: settings,
            workLimits: limits
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
        #expect(result.errors.contains {
            $0.localizedCaseInsensitiveContains("item work cap")
        })
        #expect(try await database.fetchWatchHistory(limit: 100).isEmpty)
    }

    @Test("aggregate sync item budget fails remote push preflight closed")
    func aggregateSyncItemBudgetFailsRemotePushPreflightClosed() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: true)

        final class PostCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var storage = 0
            func record() { lock.lock(); storage += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return storage }
        }
        let postCounter = PostCounter()
        let watchlist = #"[{"rank":1,"movie":{"title":"One","year":2025,"ids":{"trakt":1,"imdb":"tt0000001"}}}]"#
        let ratings = #"[{"rating":8,"rated_at":"2026-07-10T00:00:00Z","movie":{"title":"Two","year":2025,"ids":{"trakt":2,"imdb":"tt0000002"}}}]"#
        let session = makeOrchestratorStubSession(
            watchlistMovies: watchlist,
            ratingsMovies: ratings,
            postResponder: { _ in
                postCounter.record()
                return (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let service = TraktSyncService(
            clientId: "test-client",
            clientSecret: "test-secret",
            session: session
        )
        let limits = TraktSyncWorkLimits(
            maxPagesPerResource: 10,
            maxItemsPerResource: 100,
            maxPageRequestsPerSync: 100,
            maxItemsPerSync: 1,
            maxDuration: .seconds(30)
        )
        let orchestrator = TraktSyncOrchestrator(
            traktService: service,
            database: database,
            settingsManager: settings,
            workLimits: limits
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.watchlistPulled == 1)
        #expect(result.ratingsPulled == 0)
        #expect(result.errors.contains {
            $0.localizedCaseInsensitiveContains("aggregate")
                && $0.localizedCaseInsensitiveContains("item")
        })
        #expect(postCounter.count == 0)
    }
}

// MARK: - Bi-directional History Sync Integration Tests

@Suite("TraktSyncOrchestrator - Bi-directional History", .serialized)
struct TraktSyncOrchestratorBidirectionalHistoryTests {

    @Test("full sync pulls remote history AND pushes local history")
    func fullSyncPullsAndPushes() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Local: completed watch of tt1111111 (not on remote)
        let localHistory = WatchHistory(
            id: UUID().uuidString,
            mediaId: "tt1111111",
            title: "Local Only Movie",
            progress: 7200,
            duration: 7200,
            watchedAt: Date(),
            isCompleted: true
        )
        try await database.saveWatchHistory(localHistory)

        // Remote: tt2222222 (not in local)
        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":6001,"watched_at":"2025-08-01T10:00:00.000Z","action":"watch","movie":{"title":"Remote Only Movie","year":2025,"ids":{"trakt":1,"imdb":"tt2222222"}}}]
            """,
            postResponder: { _ in
                (200, #"{"added":{"movies":1,"shows":0,"episodes":0}}"#)
            }
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        // Should pull the remote item
        #expect(result.historyPulled == 1)
        let remoteRecord = try await database.fetchWatchHistory(mediaId: "movie-omdb-tt2222222")
        #expect(remoteRecord != nil)
        #expect(remoteRecord?.title == "Remote Only Movie")
        #expect(remoteRecord?.mediaId == "movie-omdb-tt2222222")

        // Should push the local item
        #expect(result.historyPushed == 1)
    }

    @Test("sync with history toggle disabled skips both pull and push")
    func syncWithHistoryDisabledSkipsBoth() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Local completed watch
        let history = WatchHistory(
            id: UUID().uuidString,
            mediaId: "tt9999999",
            title: "Should Not Push",
            progress: 7200,
            duration: 7200,
            watchedAt: Date(),
            isCompleted: true
        )
        try await database.saveWatchHistory(history)

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":7001,"watched_at":"2025-08-01","action":"watch","movie":{"title":"Should Not Pull","year":2025,"ids":{"trakt":1,"imdb":"tt8888888"}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()

        #expect(result.historyPulled == 0)
        #expect(result.historyPushed == 0)
    }
}

// MARK: - Cancellation Tests

@Suite("TraktSyncOrchestrator - Cancellation", .serialized)
struct TraktSyncOrchestratorCancellationTests {
    private func generateWatchlistMovieItems(count: Int, startIndex: Int = 0) -> String {
        let items = (0..<count).map { i in
            let index = startIndex + i
            let imdb = String(format: "tt%07d", index)
            return """
            {"rank":\(index + 1),"movie":{"title":"Movie \(index)","year":2025,"ids":{"trakt":\(index + 1),"imdb":"\(imdb)"}}}
            """
        }
        return "[\(items.joined(separator: ","))]"
    }

    private func waitUntil(
        timeoutMilliseconds: Int = 2_000,
        pollIntervalMilliseconds: Int = 10,
        condition: @escaping @Sendable () -> Bool
    ) async -> Bool {
        let attempts = max(timeoutMilliseconds / max(pollIntervalMilliseconds, 1), 1)
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: UInt64(pollIntervalMilliseconds) * 1_000_000)
        }
        return condition()
    }

    @Test("cancellation prevents partially collected pull pages from being committed locally")
    func cancellationPreventsPartiallyCollectedPullPagesFromBeingCommittedLocally() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)
        try await settings.setString(key: SettingsKeys.traktLastSyncDate, value: "2025-01-01T00:00:00Z")

        final class PageState: @unchecked Sendable {
            private let lock = NSLock()
            private var requestedPages: [Int] = []

            func record(_ page: Int) {
                lock.lock()
                requestedPages.append(page)
                lock.unlock()
            }

            func contains(_ page: Int) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return requestedPages.contains(page)
            }
        }

        let pageState = PageState()
        let page1 = generateWatchlistMovieItems(count: 50, startIndex: 7000)
        let page2 = generateWatchlistMovieItems(count: 50, startIndex: 7050)

        let session = makeStubSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

            guard url.path.contains("/sync/watchlist/movies") else {
                return (response, Data("[]".utf8))
            }

            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "page" })?
                .value
                .flatMap(Int.init) ?? 1
            pageState.record(page)

            if page == 2 {
                Thread.sleep(forTimeInterval: 0.2)
            }

            let body = page == 1 ? page1 : (page == 2 ? page2 : "[]")
            return (response, Data(body.utf8))
        }

        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let syncTask = Task { await orchestrator.sync() }
        let didReachSecondPage = await waitUntil { pageState.contains(2) }
        #expect(didReachSecondPage)

        syncTask.cancel()
        let result = await syncTask.value

        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        let lastSyncDate = try await settings.getString(key: SettingsKeys.traktLastSyncDate)

        #expect(result.watchlistPulled == 0)
        #expect(entries.isEmpty)
        #expect(!result.hasErrors)
        #expect(lastSyncDate == "2025-01-01T00:00:00Z")
    }

    @Test("cancellation stops push loops before full completion")
    func cancellationStopsPushLoopsBeforeFullCompletion() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)
        try await settings.setString(key: SettingsKeys.traktLastSyncDate, value: "2025-01-01T00:00:00Z")

        for index in 0..<40 {
            try await database.addToLibrary(
                UserLibraryEntry(
                    id: UUID().uuidString,
                    mediaId: String(format: "tt%07d", 8000 + index),
                    folderId: LibraryFolder.systemFolderID(for: .watchlist),
                    listType: .watchlist,
                    addedAt: Date()
                )
            )
        }

        final class PostState: @unchecked Sendable {
            private let lock = NSLock()
            private var postCount = 0

            func recordPost() {
                lock.lock()
                postCount += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return postCount
            }
        }

        let postState = PostState()
        let session = makeStubSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if request.httpMethod == "POST", url.path.hasSuffix("/sync/watchlist") {
                postState.recordPost()
                Thread.sleep(forTimeInterval: 0.03)
                return (response, Data(#"{"added":{"movies":1,"shows":0,"episodes":0}}"#.utf8))
            }

            return (response, Data("[]".utf8))
        }

        let (orchestrator, service) = makeOrchestrator(
            database: database,
            settingsManager: settings,
            session: session
        )
        await service.setTokens(access: "token", refresh: "refresh")

        let syncTask = Task { await orchestrator.sync() }
        let didStartPosting = await waitUntil { postState.count >= 3 }
        #expect(didStartPosting)

        syncTask.cancel()
        let result = await syncTask.value

        let lastSyncDate = try await settings.getString(key: SettingsKeys.traktLastSyncDate)

        #expect(postState.count >= 3)
        #expect(postState.count < 40)
        #expect(result.watchlistPushed < 40)
        #expect(result.watchlistPushed <= postState.count)
        #expect(!result.hasErrors)
        #expect(lastSyncDate == "2025-01-01T00:00:00Z")
    }
}

// MARK: - TMDb Identity Fold (pull-lane convergence)

@Suite("TraktSyncOrchestrator - Identity Fold", .serialized)
struct TraktSyncOrchestratorIdentityFoldTests {

    @Test("watchlist pull folds a pre-existing tmdb stub into the canonical row")
    func watchlistPullConvergesStubWhenCanonicalExists() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        // Canonical row already knows the tmdbId (e.g. from detail hydration).
        try await database.saveMediaItem(MediaItem(
            id: "movie-omdb-tt1160419", type: .movie, title: "Dune", year: 2021, tmdbId: 438_631, lastFetched: Date()
        ))
        // A leftover tmdb stub + a watchlist entry keyed to it (earlier tmdb-only pull).
        try await database.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-438631", type: .movie, title: "Dune", year: 2021, tmdbId: 438_631, lastFetched: Date()).save(rawDB)
            try UserLibraryEntry(
                id: "legacy-tmdb-entry", mediaId: "movie-tmdb-438631",
                folderId: LibraryFolder.systemFolderID(for: .watchlist), listType: .watchlist, addedAt: Date()
            ).save(rawDB)
        }

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419","tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        _ = await orchestrator.sync()

        // Stub gone; the entry converged onto the canonical id; no duplicate.
        #expect(try await database.fetchMediaItem(id: "movie-tmdb-438631") == nil)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.count == 1)
        #expect(entries.first?.mediaId == "movie-omdb-tt1160419")
    }

    @Test("history pull folds a pre-existing tmdb stub into the canonical row")
    func historyPullConvergesStubWhenCanonicalExists() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        try await database.saveMediaItem(MediaItem(
            id: "movie-omdb-tt1160419", type: .movie, title: "Dune", year: 2021, tmdbId: 438_631, lastFetched: Date()
        ))
        try await database.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-438631", type: .movie, title: "Dune", year: 2021, tmdbId: 438_631, lastFetched: Date()).save(rawDB)
            try WatchHistory(
                id: "legacy-wh", mediaId: "movie-tmdb-438631", title: "Dune",
                progress: 1, duration: 1, watchedAt: Date(timeIntervalSince1970: 10_000), isCompleted: true
            ).save(rawDB)
        }

        let session = makeOrchestratorStubSession(
            historyMovies: """
            [{"id":1,"watched_at":"2025-01-01T00:00:00.000Z","action":"watch","movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"imdb":"tt1160419","tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        _ = await orchestrator.sync()

        #expect(try await database.fetchMediaItem(id: "movie-tmdb-438631") == nil)
        let history = try await database.fetchWatchHistory(limit: 50)
        #expect(history.allSatisfy { $0.mediaId == "movie-omdb-tt1160419" })
        #expect(history.contains { $0.id == "legacy-wh" })
    }

    @Test("tmdb-only watchlist pull still stubs, fold gated off without an imdb id")
    func tmdbOnlyWatchlistPullSkipsFoldAndStillStubs() async throws {
        let database = try await makeTempDatabase()
        let settings = makeSettingsManager(database: database)
        try await settings.setBool(key: SettingsKeys.traktSyncWatchlist, value: true)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)
        try await settings.setBool(key: SettingsKeys.traktSyncRatings, value: false)

        let session = makeOrchestratorStubSession(
            watchlistMovies: """
            [{"rank":1,"movie":{"title":"Dune","year":2021,"ids":{"trakt":1,"tmdb":438631}}}]
            """
        )
        let (orchestrator, service) = makeOrchestrator(database: database, settingsManager: settings, session: session)
        await service.setTokens(access: "token", refresh: "refresh")

        let result = await orchestrator.sync()
        #expect(result.watchlistPulled == 1)
        let entries = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(entries.count == 1)
        #expect(entries.first?.mediaId == "movie-tmdb-438631")
    }
}
