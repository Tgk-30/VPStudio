import Foundation
import Testing
@testable import VPStudio

@Suite("Authenticated YAWF release calendar")
struct YAWFReleaseCalendarTests {
    private let day = ReleaseCalendarDay(rawValue: "2026-11-19")!
    private let alias = MediaPreview(id: "series-omdb-tt9912001", type: .series, title: "Quiet Harbor")

    @Test func requestsMoviesOnceAndEveryFollowedSeriesInScopedBatches() async throws {
        let server = CalendarWireFixture()
        let configuration = try await server.configuration()
        let provider = MetadataProviderFactory.make(configuration: configuration)
        let others = (1...30).map { MediaPreview(id: "series-tmdb-\($0)", type: .series, title: "Title \($0)", tmdbId: $0) }
        let snapshot = try await ReleaseCalendarService.load(provider: provider, followed: [alias] + others, today: day)
        #expect(provider.supportsReleaseCalendar)
        #expect(snapshot.failedLookups == 0)
        #expect(snapshot.followedSeriesCount == 31)
        #expect(snapshot.entries.count == 32)
        #expect(snapshot.entries.filter { $0.kind == .movie }.map(\.media.title) == ["Harbor Lights"])
        let exact = try #require(snapshot.entries.first { $0.media.id == alias.id })
        #expect(exact.date == day)
        #expect(exact.episode?.id == "9912001-s2e3")
        #expect(exact.detailPreview.seasonNumber == 2)
        #expect(exact.detailPreview.episodeNumber == 3)
        #expect(exact.detailPreview.episodeId == "9912001-s2e3")
        #expect(server.routes.filter { $0 == "movies" }.count == 1)
        #expect(server.routes.filter { $0 == "detail" }.count == 1)
        #expect(server.batches.map(\.count) == [30, 1])
        #expect(Set(server.batches.flatMap { $0 }) == Set(Array(1...30) + [9912001]))
    }

    @Test func mismatchedEpisodeBatchDoesNotPublishEvenItsValidRows() async throws {
        let server = CalendarWireFixture(mismatch: true)
        let configuration = try await server.configuration()
        let provider = MetadataProviderFactory.make(configuration: configuration)
        let snapshot = try await ReleaseCalendarService.load(provider: provider, followed: [alias], today: day)
        #expect(snapshot.entries.map(\.kind) == [.movie])
        #expect(snapshot.failedLookups == 1)
        #expect(server.batches == [[9912001]])
    }

    @Test @MainActor func backgroundDoesNotSendFollowedShowsUntilVisitAndDenialClearsRows() async throws {
        let server = CalendarWireFixture()
        let configuration = try await server.configuration()
        let context = ReleaseCalendarLoadContext(configuration: configuration, followed: [alias])
        let zone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-19T18:00:00Z"))
        let model = ReleaseCalendarViewModel(now: now, timeZone: zone)
        await model.load(context: { context }, now: now, timeZone: zone, includeMovies: false)
        #expect(server.routes.isEmpty)
        #expect(model.snapshot.entries.isEmpty)
        await model.load(context: { context }, now: now, timeZone: zone)
        #expect(model.usesYAWFSource)
        #expect(model.snapshot.entries.count == 2)
        #expect(model.scheduledEpisode(for: alias)?.detail(for: alias).episodeId == "9912001-s2e3")
        #expect(server.routes.filter { $0 == "bootstrap" }.count == 1)
        server.denyEpisodes()
        await model.load(context: { context }, force: true, now: now, timeZone: zone)
        #expect(model.snapshot.entries.isEmpty)
        #expect(model.badgeEntries.isEmpty)
        #expect(model.scheduledEpisode(for: alias) == nil)
        #expect(model.errorMessage == YAWFCatalogError.accessDenied.errorDescription)
        let requestCount = server.routes.count
        await model.load(context: { context }, now: now, timeZone: zone, includeMovies: false)
        #expect(server.routes.count == requestCount)
        #expect(model.errorMessage == YAWFCatalogError.accessDenied.errorDescription)
    }

    @Test func titleBoundMatchesServerUTF16WithoutSplittingCharacters() {
        let supplemental = String(repeating: "🪼", count: 200)
        let row = YAWFCalendarSeries(tmdbId: 42, title: supplemental)
        #expect(row.title.count == 150)
        #expect(row.title.utf16.count == 300)
        #expect(YAWFCalendarSeries(tmdbId: 42, title: "  ").title == "tmdb-42")
    }

    @Test @MainActor func detailEnrichmentReusesOnlyTheVerifiedScheduleIdentity() async throws {
        let server = CalendarWireFixture()
        let configuration = try await server.configuration()
        let zone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-19T18:00:00Z"))
        let model = ReleaseCalendarViewModel(now: now, timeZone: zone)
        await model.load(context: { .init(configuration: configuration, followed: [alias]) }, now: now, timeZone: zone)
        let enriched = MediaPreview(id: alias.id, type: .series, title: alias.title, tmdbId: 9912001)
        await model.load(context: { .init(configuration: configuration, followed: [enriched]) },
            now: now.addingTimeInterval(3), timeZone: zone, includeMovies: false)
        #expect(server.batches == [[9912001]])
        #expect(model.scheduledEpisode(for: enriched)?.detail(for: enriched).episodeId == "9912001-s2e3")
        #expect(model.snapshot.entries.first { $0.kind == .episode }?.media.tmdbId == 9912001)
        let remapped = MediaPreview(id: alias.id, type: .series, title: alias.title, tmdbId: 9912002)
        await model.load(context: { .init(configuration: configuration, followed: [remapped]) },
            now: now.addingTimeInterval(4), timeZone: zone, includeMovies: false)
        #expect(server.batches == [[9912001], [9912002]])
        #expect(model.scheduledEpisode(for: remapped)?.detail(for: remapped).episodeId == "9912002-s2e3")
    }
}

private final class CalendarWireFixture: @unchecked Sendable {
    private struct Request: Decodable { let series: [YAWFCalendarSeries] }
    private let lock = NSLock()
    private let mismatch: Bool
    private var recorded: [String] = []
    private var requested: [[Int]] = []
    private var denied = false
    var routes: [String] { lock.withLock { recorded } }
    var batches: [[Int]] { lock.withLock { requested } }

    init(mismatch: Bool = false) { self.mismatch = mismatch }
    func denyEpisodes() { lock.withLock { denied = true } }

    func configuration() async throws -> MetadataProviderConfiguration {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://catalog.example.test/server")
        let client = YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond))
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        return configuration
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        try lock.withLock {
            let url = try #require(request.url)
            let route = url.lastPathComponent
            recorded.append(route)
            #expect(url.host == "catalog.example.test" && url.path.hasPrefix("/server/api/"))
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            if route != "bootstrap" {
                #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie")
            }
            var headers = ["Content-Type": "application/json"]
            var status = 200
            var body = Data()
            switch route {
            case "bootstrap":
                headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/server; Secure; HttpOnly"
                body = Data(#"{"setupRequired":false,"session":{"username":"viewer","displayName":"Fixture","profileId":"fixture-profile","role":"member"},"csrfToken":"fixture-csrf"}"#.utf8)
            case "movies":
                #expect(request.httpMethod == "GET")
                body = Data(#"{"releases":[{"movie":{"id":"tmdb-8421","type":"movie","title":"Harbor Lights","tmdbId":8421},"releaseDate":"2026-11-19","source":"upcoming"}]}"#.utf8)
            case "detail":
                #expect(request.httpMethod == "GET")
                #expect(url.query?.contains("id=tt9912001") == true)
                body = Data(#"{"item":{"id":"tt9912001","type":"series","title":"Quiet Harbor","tmdbId":9912001},"cast":[],"related":[]}"#.utf8)
            case "upcoming":
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                let data = try requestData(request)
                let decoded = try JSONDecoder().decode(Request.self, from: data)
                let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
                #expect(Set(object.keys) == ["series"])
                #expect(object["series"]?.allSatisfy { Set($0.keys) == ["id", "type", "title", "tmdbId"] } == true)
                requested.append(decoded.series.map(\.tmdbId))
                if denied {
                    status = 403
                    body = Data(#"{"error":"Schedule unavailable"}"#.utf8)
                } else {
                    var rows: [[String: Any]] = decoded.series.map { ref in
                        ["series": ["id": ref.id, "type": ref.type.rawValue, "title": ref.title, "tmdbId": ref.tmdbId],
                         "seasonNumber": 2, "episodeNumber": 3, "title": "The Lantern Release", "airDate": "2026-11-19"]
                    }
                    if mismatch {
                        rows.append(["series": ["id": "tmdb-6789", "type": "series", "title": "Wrong show", "tmdbId": 6789],
                                     "seasonNumber": 2, "episodeNumber": 3, "airDate": "2026-11-19"])
                    }
                    body = try JSONSerialization.data(withJSONObject: ["episodes": rows])
                }
            default:
                Issue.record("Unexpected calendar route")
                status = 404
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)), body)
        }
    }

    private func requestData(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read < 0 { throw URLError(.cannotDecodeContentData) }
            if read == 0 { return data }
            data.append(contentsOf: buffer.prefix(read))
        }
    }
}
