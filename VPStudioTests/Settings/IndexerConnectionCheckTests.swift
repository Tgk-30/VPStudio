import Foundation
import Testing
@testable import VPStudio

/// Settings → Search Providers → Test Connection, through the real
/// IndexerConnectivityTester with a stand-in transport: a pass, HTTP failures,
/// and addresses refused before or at the connection. Each failure must say
/// what went wrong and what to change, never only "Try again".
@MainActor
@Suite("Indexer connection check")
struct IndexerConnectionCheckTests {
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URLRequest] = []
        func append(_ request: URLRequest) { lock.withLock { stored.append(request) } }
        var all: [URLRequest] { lock.withLock { stored } }
    }

    private static func torznab(_ name: String, _ baseURL: String, apiKey: String? = "qa-key") -> IndexerConfig {
        IndexerConfig(id: name.lowercased(), name: name, indexerType: .torznab, baseURL: baseURL,
                      apiKey: apiKey, isActive: true, priority: 0, endpointPath: "/api", apiKeyTransport: .header)
    }

    private static func session(_ requests: Requests,
                                answer: @escaping @Sendable (URLRequest) throws -> (Int, String)) -> URLSession {
        URLProtocolHarness.makeSession { request in
            requests.append(request)
            let (status, body) = try answer(request)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (response, Data(body.utf8))
        }
    }

    @Test func aLoopbackTorznabServerThatAnswersCapsPasses() async throws {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in (200, "<caps><searching/></caps>") })

        #expect(notice.tone == .success)
        #expect(notice.message == "Connection succeeded.")
        let request = try #require(requests.all.first)
        #expect(requests.all.count == 1)
        #expect(request.url?.host() == "127.0.0.1")
        #expect(request.url?.port == 9117)
        #expect(request.url?.path() == "/api")
        #expect(URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "t" }?.value == "caps")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "qa-key")
    }

    @Test func aRefusedKeyNamesTheKeyAndWhereToFixIt() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("Home Jackett", "https://jackett.example"),
            session: Self.session(requests) { _ in (401, "") })

        #expect(requests.all.count == 1)
        #expect(notice.tone == .warning)
        #expect(notice.message == "Home Jackett refused the API key (HTTP 401). Copy the key again from your Torznab server and save it with Edit.")
    }

    @Test func aMissingEndpointNamesThePath() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in (404, "") })

        #expect(requests.all.count == 1)
        #expect(notice.tone == .warning)
        #expect(notice.message == "127.0.0.1:9117 answered, but has no Torznab endpoint at this path (HTTP 404). Check the address and endpoint path with Edit.")
    }

    @Test func aFailingServerReportsItsStatusAfterTheUsualRetries() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in (503, "") })

        #expect(requests.all.count == 3)
        #expect(notice.tone == .warning)
        #expect(notice.message == "QA Loopback answered with HTTP 503. Check that your Torznab server is working, then test again.")
    }

    @Test func aPageThatIsNotTorznabIsNotAPass() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in (200, "<html><body>Router login</body></html>") })

        #expect(requests.all.count == 1)
        #expect(notice.tone == .warning)
        #expect(notice.message == "127.0.0.1:9117 answered, but not as a Torznab server. Check the address and endpoint path with Edit.")
    }

    @Test func nothingListeningAtTheAddressSaysSo() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Dead", "http://127.0.0.1:9118"),
            session: Self.session(requests) { _ in throw URLError(.cannotConnectToHost) })

        #expect(requests.all.count == 3)
        #expect(notice.tone == .warning)
        #expect(notice.message == "Nothing answered at 127.0.0.1:9118. Check that Torznab is running and that the address and port are right.")
    }

    @Test func aRowWithoutAKeyIsRefusedBeforeAnythingIsSentAndSaysWhy() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117", apiKey: nil),
            session: Self.session(requests) { _ in (200, "<caps/>") })

        #expect(requests.all.isEmpty)
        #expect(notice.tone == .warning)
        #expect(notice.message == "Nothing was sent: QA Loopback has no API key saved. Choose Edit and paste the API key from your Torznab server.")
    }

    @Test func aRemotePlainHTTPAddressIsRefusedBeforeAnythingIsSent() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("Remote", "http://indexer.example:9117"),
            session: Self.session(requests) { _ in (200, "<caps/>") })

        #expect(requests.all.isEmpty)
        #expect(notice.tone == .warning)
        #expect(notice.message == "Nothing was sent: Remote's address can't be used. \(IndexerURLSecurityPolicy.validationMessage)")
    }

    @Test func aKeyBoundForAnotherDeviceOverPlainHTTPIsRefusedBeforeAnythingIsSent() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("LAN Prowlarr", "http://192.168.1.20:9696"),
            session: Self.session(requests) { _ in (200, "<caps/>") })

        #expect(requests.all.isEmpty)
        #expect(notice.tone == .warning)
        #expect(notice.message == "Nothing was sent: LAN Prowlarr would send its API key without encryption. \(IndexerURLSecurityPolicy.apiKeyTransportValidationMessage)")
    }

    @Test func aWrongKeyAnsweredWithHTTP200FailsWithTheServersReason() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in (200, #"<error code="100" description="Invalid API Key."/>"#) })

        #expect(requests.all.count == 1)
        #expect(notice.tone == .warning)
        #expect(notice.message == "QA Loopback refused the API key: Invalid API Key. Copy the key again from your Torznab server and save it with Edit.")
    }

    @Test func anyOtherErrorReplyFailsWithItsCodeAndReason() async {
        let requests = Requests()
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in (200, #"<error code="900" description="Unknown error"/>"#) })

        #expect(notice.tone == .warning)
        #expect(notice.message == "QA Loopback answered with an error: 900 Unknown error. Check your Torznab server, then test again.")
    }

    /// Turn AA: each row keeps its own last result until tested again or edited.
    @Test func eachRowKeepsItsOwnResultUntilTestedAgainOrEdited() {
        var results = IndexerSettingsView.ConnectionResults()
        let loopback = Self.torznab("QA Loopback", "http://127.0.0.1:9117")
        let dead = Self.torznab("QA Dead", "http://127.0.0.1:9118")
        results.record(.success("Connection succeeded."), for: loopback)
        results.record(.warning("Nothing answered at 127.0.0.1:9118."), for: dead)
        #expect(results.notice(for: loopback)?.message == "Connection succeeded.")
        #expect(results.notice(for: dead)?.message == "Nothing answered at 127.0.0.1:9118.")

        // Reordering and turning a row off keep both results.
        var moved = loopback
        moved.priority = 5
        moved.isActive = false
        results.retain([dead, moved])
        #expect(results.notice(for: moved)?.message == "Connection succeeded.")
        #expect(results.notice(for: dead) != nil)

        // Editing one row's address drops only that row's result.
        var edited = dead
        edited.baseURL = "http://127.0.0.1:9119"
        results.retain([moved, edited])
        #expect(results.notice(for: edited) == nil)
        #expect(results.notice(for: moved)?.message == "Connection succeeded.")

        // Testing a row again clears only its own result while it runs.
        results.begin(moved)
        #expect(results.notice(for: moved) == nil)
        results.record(.warning("Nothing answered at 127.0.0.1:9118."), for: dead)
        results.retain([moved, dead])
        #expect(results.notice(for: dead) != nil)
        results.retain([moved])
        #expect(results.notice(for: dead) == nil, "a removed row's result goes with it")
    }

    @Test func aPrivacyModeRefusalKeepsItsOwnExplanation() async {
        let requests = Requests()
        let explanation = "VPStudio is in Offline mode. Change it in Settings → Privacy & Data."
        let notice = await IndexerSettingsView.connectionCheck(
            for: Self.torznab("QA Loopback", "http://127.0.0.1:9117"),
            session: Self.session(requests) { _ in
                throw URLError(.notConnectedToInternet, userInfo: [NSLocalizedDescriptionKey: explanation])
            })

        #expect(notice.tone == .warning)
        #expect(notice.message == explanation)
    }
}
