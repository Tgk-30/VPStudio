import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("YAWF Search Assistant profile isolation")
struct YAWFSearchAssistantTests {
    @Test func checksRealServerCatalogAndSendsOnlyTheExplicitPrompt() async throws {
        let fixture = Fixture()
        let workspace = SearchAssistantWorkspace(server: try await fixture.access())
        #expect(workspace.state == .checkingProfile && !workspace.canShowPrompt)
        workspace.submit("Must not send before profile verification")
        await workspace.prepare()
        #expect(workspace.state == .ready && fixture.posts.isEmpty && fixture.searchCount == 0)
        workspace.submit("  An uplifting film  ")
        try await waitUntil { !workspace.isWorking }
        guard case .results(let picks) = workspace.state else { Issue.record("Expected verified results"); return }
        let pick = try #require(picks.first)
        #expect(picks.count == 1 && pick.preview.id == "movie-tmdb-82" && pick.preview.title == "Amélie")
        #expect(pick.preview.posterPath == "/verified.jpg" && pick.reason == "For a warm evening.")
        #expect(await workspace.confirmedDestination(for: pick) == pick.preview)
        #expect(fixture.posts == ["An uplifting film"] && fixture.searchCount == 1)

        workspace.retryCatalog()
        try await waitUntil { !workspace.isWorking }
        #expect(workspace.state == .results(picks))
        #expect(fixture.posts == ["An uplifting film"] && fixture.searchCount == 2)
    }

    @Test(arguments: ["kid", "maturity", "restricted-role", "unknown-rules"])
    func restrictedOrUnprovenProfilesCannotSendPrompts(lane: String) async throws {
        let fixture = Fixture(lane: lane)
        let workspace = SearchAssistantWorkspace(server: try await fixture.access())
        await workspace.prepare()
        #expect(workspace.state == .profileUnavailable && !workspace.canShowPrompt)
        workspace.submit("Private prompt")
        workspace.retryCatalog()
        #expect(fixture.posts.isEmpty && fixture.searchCount == 0)
    }

    @Test(arguments: ["before-submit", "after-prompt", "after-catalog"])
    func profileSwitchCannotReturnResultsOrResendThePrompt(stage: String) async throws {
        let fixture = Fixture(lane: stage)
        let workspace = SearchAssistantWorkspace(server: try await fixture.access())
        await workspace.prepare()
        try #require(workspace.state == .ready)
        if stage == "before-submit" { fixture.switchProfile() }
        workspace.submit("Original profile prompt")
        try await waitUntil { !workspace.isWorking }
        #expect(workspace.state == .profileUnavailable && !workspace.canShowPrompt)
        workspace.retryCatalog()
        workspace.submit("Do not carry into another profile")
        #expect(fixture.posts == (stage == "before-submit" ? [] : ["Original profile prompt"]))
        #expect(fixture.searchCount == (stage == "after-catalog" ? 1 : 0))
    }

    @Test func aVisibleResultCannotOpenAfterAProfileChange() async throws {
        let fixture = Fixture()
        let workspace = SearchAssistantWorkspace(server: try await fixture.access())
        await workspace.prepare()
        workspace.submit("A film")
        try await waitUntil { !workspace.isWorking }
        guard case .results(let picks) = workspace.state else { Issue.record("Expected verified results"); return }
        let pick = try #require(picks.first)
        fixture.switchProfile()
        #expect(await workspace.confirmedDestination(for: pick) == nil)
        #expect(workspace.state == .profileUnavailable && workspace.destination(for: pick) == nil)
    }

    @Test(arguments: [401, 403])
    func refusedPostDoesNotRetryWithAnotherSession(status: Int) async throws {
        let fixture = Fixture(status: status)
        let workspace = SearchAssistantWorkspace(server: try await fixture.access())
        await workspace.prepare()
        workspace.submit("A film")
        try await waitUntil { !workspace.isWorking }
        #expect(workspace.state == .profileUnavailable)
        #expect(fixture.posts == ["A film"] && fixture.searchCount == 0 && fixture.bootstraps == 1)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private final class Fixture: @unchecked Sendable {
        private let lock = NSLock()
        private let lane: String?
        private let status: Int
        private var profile = "fixture_first"
        private var prompts: [String] = []
        private var catalogReads = 0
        private var bootstrapReads = 0

        init(lane: String? = nil, status: Int = 200) { self.lane = lane; self.status = status }
        var posts: [String] { lock.withLock { prompts } }
        var searchCount: Int { lock.withLock { catalogReads } }
        var bootstraps: Int { lock.withLock { bootstrapReads } }
        func switchProfile() { lock.withLock { profile = "fixture_second" } }

        func access() async throws -> YAWFCatalogAccess {
            let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await database.migrate()
            let settings = SettingsManager(database: database, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
            try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://assistant.example.test/yawf")
            let client = YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: reply))
            return try await client.catalogAccess()
        }

        private func reply(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            let url = try #require(request.url)
            try #require(url.host == "assistant.example.test")
            return try lock.withLock {
                var identity: [String: Any] = ["username": "fixture", "role": lane == "restricted-role" ? "restricted" : "member",
                    "userId": "user_fixture", "sessionId": "session_fixture", "profileId": profile, "displayName": "Evening",
                    "maturityMax": lane == "maturity" ? "PG" as Any : NSNull()]
                if lane != "unknown-rules" { identity["isKid"] = lane == "kid" }
                let data: [String: Any]
                var headers = ["Content-Type": "application/json"]
                var code = 200
                switch (request.httpMethod, url.path) {
                case ("GET", "/yawf/api/bootstrap"):
                    bootstrapReads += 1
                    headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/yawf; HttpOnly; Secure"
                    data = ["setupRequired": false, "session": identity, "csrfToken": "fixture-csrf"]
                case ("GET", "/yawf/api/auth/session"):
                    data = ["session": identity]
                case ("POST", "/yawf/api/ai/recommend"):
                    #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                    #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("ds_session=fixture-cookie") == true)
                    let fields = try #require(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    #expect(Set(fields.keys) == ["prompt", "count"] && fields["count"] as? Int == 8)
                    prompts.append(try #require(fields["prompt"] as? String))
                    code = status
                    data = code == 200 ? ["recommendations": [["title": "Amelie", "year": 2001,
                        "reason": "For a warm evening.", "mediaType": NSNull(), "mediaId": "tt9999999", "posterPath": "/fabricated.jpg"]]]
                        : ["error": "Fixture refused request"]
                    if lane == "after-prompt" { profile = "fixture_second" }
                case ("GET", "/yawf/api/search"):
                    #expect(url.query?.contains("type=all") == true && url.query?.contains("q=Amelie") == true)
                    catalogReads += 1
                    data = ["items": [
                        ["id": "tmdb-83", "tmdbId": 83, "type": "series", "title": "Amélie", "year": 2025],
                        ["id": "tmdb-82", "tmdbId": 82, "type": "movie", "title": "Amélie", "year": 2001, "posterPath": "/verified.jpg"]
                    ], "page": 1, "totalPages": 1, "totalResults": 2]
                    if lane == "after-catalog" { profile = "fixture_second" }
                default:
                    Issue.record("Unexpected request: \(request.httpMethod ?? "?") \(url.path)")
                    throw URLError(.unsupportedURL)
                }
                let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers))
                return (response, try JSONSerialization.data(withJSONObject: data))
            }
        }

        private static func body(_ request: URLRequest) throws -> Data {
            if let body = request.httpBody { return body }
            let stream = try #require(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 1_024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
                if count == 0 { return data }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
    }
}
