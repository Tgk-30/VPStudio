import Foundation
import Testing
@testable import VPStudio

@Suite("YAWF source session expiry")
struct YAWFSourceSessionExpiryTests {
    @Test(arguments: ["resolve", "resolve-ready", "tt9912001"])
    func expiryNeverReplaysOrAuthenticatesAnAlternate(expiringRoute: String) async throws {
        let wire = SourceSessionWire(expiringRoute: expiringRoute)
        let client = try await wire.makeClient()
        let access = try await client.catalogAccess()
        let batches = ExpiryBatches()
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform(expiringRoute, client: client, batches: batches)
        }
        print("QA_EXPIRY_FIRST_LEDGER=\(expiringRoute):\(wire.requests.map(\.route))")
        #expect(wire.requests.map(\.route) == ["bootstrap", expiringRoute])
        #expect(wire.requests.last?.cookie == "ds_session=selected")
        #expect(await batches.count == 0)
        for alternate in ["resolve-ready", "resolve", "tt9912001"] {
            await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
                try await perform(alternate, client: client, batches: batches)
            }
        }
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            _ = try await client.catalogResponse(.catalogIdentity, generation: access.generation)
        }
        await client.clearSession()
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform("resolve-ready", client: client, batches: batches)
        }
        #expect(wire.requests.map(\.route) == ["bootstrap", expiringRoute])
        #expect(await batches.count == 0)
    }

    @Test func failedReconnectKeepsSourceNetworkClosedUntilSuccessfulExplicitTest() async throws {
        let wire = SourceSessionWire(expiringRoute: "resolve-ready")
        let client = try await wire.makeClient()
        let batches = ExpiryBatches()
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform("resolve-ready", client: client, batches: batches)
        }
        wire.rejectBootstrap = true
        await #expect(throws: YAWFStreamError.setupRequired) {
            try await client.testConnection()
        }
        wire.rejectBootstrap = false
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform("resolve", client: client, batches: batches)
        }
        #expect(wire.requests.map(\.route) == ["bootstrap", "resolve-ready", "bootstrap"])
        try await client.testConnection()
        let stream = try await client.resolveStream(
            infoHash: SourceSessionWire.hash, preferredService: .torBox, mediaID: "tmdb-1234",
            mediaType: .series, seasonNumber: 2, episodeNumber: 3
        )
        #expect(stream.fileName == "DefaultViewer.S02E03.1080p.mp4")
        #expect(wire.requests.map(\.route) == ["bootstrap", "resolve-ready", "bootstrap", "bootstrap", "resolve"])
        #expect(wire.requests.last?.cookie == "ds_session=default")
        #expect(wire.requests.last?.csrf == "default-csrf")
    }

    @Test func catalogExpiryClosesSourcesEvenAfterCatalogRetryAuthenticates() async throws {
        let wire = SourceSessionWire(expiringRoute: "session")
        let client = try await wire.makeClient()
        let firstCatalog = try await client.catalogAccess()
        await #expect(throws: YAWFCatalogError.sessionExpired) {
            _ = try await client.catalogResponse(.catalogIdentity, generation: firstCatalog.generation)
        }
        let secondCatalog = try await client.catalogAccess()
        _ = try await client.catalogResponse(.catalogIdentity, generation: secondCatalog.generation)
        let batches = ExpiryBatches()
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform("resolve", client: client, batches: batches)
        }
        #expect(wire.requests.map(\.route) == ["bootstrap", "session", "bootstrap", "session"])
        #expect(wire.requests.last?.cookie == "ds_session=default")
    }

    @Test func reconnectGateIsScopedToTheExpiredAccountAndSurvivesSettingsSave() async throws {
        let wire = SourceSessionWire(expiringRoute: "resolve")
        let (client, settings) = try await wire.makeConnection()
        let batches = ExpiryBatches()
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform("resolve", client: client, batches: batches)
        }
        try await settings.setString(key: SettingsKeys.yawfStreamUsername, value: "other-viewer")
        await client.clearSession()
        try await perform("resolve", client: client, batches: batches)
        try await settings.setString(key: SettingsKeys.yawfStreamUsername, value: nil)
        await client.clearSession()
        await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
            try await perform("resolve", client: client, batches: batches)
        }
        #expect(wire.requests.map(\.route) == ["bootstrap", "resolve", "bootstrap", "resolve"])
    }

    private func perform(_ route: String, client: YAWFStreamClient, batches: ExpiryBatches) async throws {
        switch route {
        case "tt9912001":
            _ = try await client.search(imdbID: route, type: .series, season: 2, episode: 3, title: nil, year: nil) {
                await batches.record($0.count)
            }
        case "resolve-ready":
            _ = try await client.resolveReadyStream(
                infoHash: SourceSessionWire.hash, preferredService: .torBox, mediaID: "tmdb-1234",
                mediaType: .series, seasonNumber: 2, episodeNumber: 3
            )
        default:
            _ = try await client.resolveStream(
                infoHash: SourceSessionWire.hash, preferredService: .torBox, mediaID: "tmdb-1234",
                mediaType: .series, seasonNumber: 2, episodeNumber: 3
            )
        }
    }
}

private actor ExpiryBatches {
    private(set) var count = 0
    func record(_ number: Int) { count += number }
}

private final class SourceSessionWire: @unchecked Sendable {
    struct Request: Sendable {
        let route: String
        let cookie: String?
        let csrf: String?
    }

    static let hash = String(repeating: "c", count: 40)
    private let lock = NSLock()
    private let expiringRoute: String
    private var ledger: [Request] = []
    private var expired = false
    private var reject = false
    var requests: [Request] { lock.withLock { ledger } }
    var rejectBootstrap: Bool {
        get { lock.withLock { reject } }
        set { lock.withLock { reject = newValue } }
    }

    init(expiringRoute: String) { self.expiringRoute = expiringRoute }

    func makeClient() async throws -> YAWFStreamClient {
        try await makeConnection().0
    }

    func makeConnection() async throws -> (YAWFStreamClient, SettingsManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://profile-source.example.test/root")
        return (YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond)), settings)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let route = url.lastPathComponent
        let entry = Request(route: route, cookie: request.value(forHTTPHeaderField: "Cookie"),
                            csrf: request.value(forHTTPHeaderField: "x-csrf-token"))
        let state = lock.withLock {
            ledger.append(entry)
            let firstUnauthorized = route == expiringRoute && !expired
            expired = expired || firstUnauthorized
            return (unauthorized: firstUnauthorized, expired: expired, reject: reject)
        }
        #expect(url.host == "profile-source.example.test")
        var headers = ["Content-Type": "application/json"]
        let status: Int
        let body: String
        if state.unauthorized {
            status = 401
            headers["Set-Cookie"] = "ds_session=; Path=/; Max-Age=0; Secure; HttpOnly"
            body = #"{"error":"Session expired"}"#
        } else if route == "bootstrap" {
            status = 200
            if state.reject {
                body = #"{"setupRequired":true}"#
            } else {
                let viewer = state.expired ? "default" : "selected"
                headers["Set-Cookie"] = "ds_session=\(viewer); Path=/; Secure; HttpOnly"
                body = #"{"setupRequired":false,"session":{},"csrfToken":"\#(viewer)-csrf"}"#
            }
        } else if route == "session" {
            status = 200
            body = "{}"
        } else if route == "tt9912001" {
            status = 200
            body = #"{"rows":[{"result":{"infoHash":"\#(Self.hash)","title":"DefaultViewer.S02E03.1080p.mp4"},"cachedOn":"torbox","cacheStatus":"cached"}],"readyPlaybackProviders":["torbox"]}"#
        } else if route == "resolve" || route == "resolve-ready" {
            status = 200
            body = #"{"stream":{"streamURL":"/api/stream/fixture","playbackAuthorization":"Bearer abcdef0123456789abcdef0123456789abcdef01234567","fileName":"DefaultViewer.S02E03.1080p.mp4","debridService":"TB"}}"#
        } else {
            status = 404
            body = "{}"
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)), Data(body.utf8))
    }
}
