import Foundation
import Testing
@testable import VPStudio

@Suite("YAWF server invitations")
struct YAWFServerInvitesTests {
    @Test func createsThenRevokesOneExactInviteWithVerifiedReceipts() async throws {
        let fixture = InviteFixture()
        let (client, _) = try await fixture.client()
        let start = try await client.serverInvites()
        #expect(start.invites.isEmpty)
        let draft = YAWFInviteDraft(label: "  Family evening  ", role: .restricted, simpleMode: false,
            maxUses: 2, expiresDays: 3)
        let result = try await client.createServerInvite(draft, from: start)
        #expect(result.invite.label == "Family evening")
        #expect(result.invite.role == .restricted && result.invite.maxUses == 2 && !result.invite.simpleMode)
        #expect(result.invite.active && result.administration.invites == [result.invite])
        #expect(result.shareURL.host == "invites.example.test" && result.shareURL.path == "/yawf")
        let query = URLComponents(url: result.shareURL, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.map(\.name) == ["invite"])
        #expect(query?.first?.value == InviteFixture.syntheticToken)
        #expect(!String(reflecting: result).contains(InviteFixture.syntheticToken))

        let revoked = try await client.revokeServerInvite(result.invite, from: result.administration)
        #expect(revoked.invites.first?.status == .revoked)
        let repeated = try await client.revokeServerInvite(result.invite, from: result.administration)
        #expect(repeated.invites == revoked.invites)
        let mutations = fixture.requests.filter { $0.httpMethod != "GET" }
        #expect(mutations.map(\.httpMethod) == ["POST", "DELETE"])
        #expect(mutations.map { $0.url?.path } == ["/yawf/api/admin/invites", "/yawf/api/admin/invites/invite_fixture"])
        #expect(mutations.allSatisfy {
            $0.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf"
                && $0.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie"
                && $0.value(forHTTPHeaderField: "Cache-Control") == "no-store"
        })
        #expect(fixture.expirySeconds == 3 * 86_400)
    }

    @Test(arguments: ["member", "restricted", "unknown"])
    func nonAdministratorsNeverReadTheInviteEndpoint(role: String) async throws {
        let fixture = InviteFixture(role: role)
        let (client, _) = try await fixture.client()
        await #expect(throws: YAWFInviteError.administratorRequired) { try await client.serverInvites() }
        #expect(!fixture.requests.contains { $0.url?.path.contains("/admin/") == true })
    }

    @Test func onlyTheOwnerCanSubmitAdministratorInvitations() async throws {
        let fixture = InviteFixture(role: "admin")
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverInvites()
        #expect(YAWFInviteRole.available(to: snapshot.identity.role) == [.member, .restricted])
        await #expect(throws: YAWFInviteError.ownerRequired) {
            try await client.createServerInvite(YAWFInviteDraft(role: .admin), from: snapshot)
        }
        #expect(!fixture.requests.contains { $0.httpMethod == "POST" })
        let allowed = try await client.createServerInvite(YAWFInviteDraft(role: .member), from: snapshot)
        #expect(allowed.invite.role == .member)
    }

    @Test(arguments: ["settings", "account", "session", "profile", "role", "sign-out"])
    func staleInviteGrantsNeverSendAWrite(change: String) async throws {
        let fixture = InviteFixture()
        let (client, settings) = try await fixture.client()
        let snapshot = try await client.serverInvites()
        switch change {
        case "settings": try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://another.example.test")
        case "account": fixture.changeIdentity("userId", to: "usr_different")
        case "session": fixture.changeIdentity("sessionId", to: "sess_different")
        case "profile": fixture.changeIdentity("profileId", to: "profile_different")
        case "role": fixture.changeIdentity("role", to: "admin")
        default: await client.clearSession()
        }
        await #expect(throws: YAWFInviteError.connectionChanged) {
            try await client.createServerInvite(YAWFInviteDraft(), from: snapshot)
        }
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func acknowledgingCreateWithoutTheSameListedRowDoesNotExposeALinkOrRetry() async throws {
        let fixture = InviteFixture()
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverInvites()
        fixture.hideCreatedRow()
        await #expect(throws: YAWFInviteError.unconfirmed) {
            try await client.createServerInvite(YAWFInviteDraft(), from: snapshot)
        }
        #expect(fixture.requests.filter { $0.httpMethod == "POST" }.count == 1)
    }

    @Test func mutationAuthorizationRejectionDoesNotRenewOrExposeUpstreamErrorText() async throws {
        let fixture = InviteFixture()
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverInvites()
        fixture.rejectPost()
        await #expect(throws: YAWFInviteError.denied) {
            try await client.createServerInvite(YAWFInviteDraft(), from: snapshot)
        }
        #expect(fixture.requests.filter { $0.httpMethod == "POST" }.count == 1)
        #expect(fixture.requests.filter { $0.url?.path.hasSuffix("/bootstrap") == true }.count == 1)
    }

    @Test func acknowledgingDeleteWithoutAnInactiveRowIsUnconfirmed() async throws {
        let fixture = InviteFixture()
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverInvites()
        let created = try await client.createServerInvite(YAWFInviteDraft(), from: snapshot)
        fixture.acknowledgeWithoutRevoking()
        await #expect(throws: YAWFInviteError.unconfirmed) {
            try await client.revokeServerInvite(created.invite, from: created.administration)
        }
        #expect(fixture.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }

    @Test func malformedListAndInvalidDraftFailClosed() async throws {
        let fixture = InviteFixture()
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverInvites()
        for draft in [YAWFInviteDraft(label: "line\nbreak"), YAWFInviteDraft(maxUses: 0),
                      YAWFInviteDraft(expiresDays: Int.max), YAWFInviteDraft(label: String(repeating: "x", count: 121))] {
            await #expect(throws: YAWFInviteError.invalidDraft) { try await client.createServerInvite(draft, from: snapshot) }
        }
        #expect(!fixture.requests.contains { $0.httpMethod == "POST" })
        let created = try await client.createServerInvite(YAWFInviteDraft(), from: snapshot)
        fixture.replaceListedID("wrong/id")
        await #expect(throws: YAWFInviteError.invalidResponse) { try await client.serverInvites() }
        await #expect(throws: YAWFInviteError.invalidResponse) {
            try await client.revokeServerInvite(created.invite, from: created.administration)
        }
        #expect(!fixture.requests.contains { $0.httpMethod == "DELETE" })
    }
}

private final class InviteFixture: @unchecked Sendable {
    static let syntheticToken = String(repeating: "A", count: 43)
    private let lock = NSLock()
    private var identity: [String: String]
    private var storage: [URLRequest] = []
    private var record: [String: Any]?
    private var expiry: Int?
    private var listDisabled = false
    private var postDenied = false
    private var noRevoke = false
    var requests: [URLRequest] { lock.withLock { storage } }
    var expirySeconds: Int? { lock.withLock { expiry } }

    init(role: String = "owner") {
        identity = ["userId": "usr_fixture", "sessionId": "sess_fixture", "profileId": "profile_fixture",
                    "username": "fixture", "displayName": "Fixture server administrator", "role": role]
    }

    func changeIdentity(_ key: String, to value: String) { lock.withLock { identity[key] = value } }
    func hideCreatedRow() { lock.withLock { listDisabled = true } }
    func rejectPost() { lock.withLock { postDenied = true } }
    func acknowledgeWithoutRevoking() { lock.withLock { noRevoke = true } }
    func replaceListedID(_ id: String) { lock.withLock { record?["id"] = id } }

    func client() async throws -> (YAWFStreamClient, SettingsManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://invites.example.test/yawf")
        return (YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond)), settings)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let bytes = try Self.body(request)
        return try lock.withLock {
            storage.append(request)
            let url = try #require(request.url)
            #expect(url.host == "invites.example.test")
            let body: [String: Any]
            var status = 200
            var headers = ["Content-Type": "application/json"]
            switch (request.httpMethod, url.path) {
            case ("GET", "/yawf/api/bootstrap"):
                headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/yawf; Secure; HttpOnly"
                body = ["setupRequired": false, "session": identity, "csrfToken": "fixture-csrf"]
            case ("GET", "/yawf/api/auth/session"):
                body = ["session": identity]
            case ("GET", "/yawf/api/admin/invites"):
                body = ["invites": listDisabled ? [] : record.map { [$0] } ?? []]
            case ("POST", "/yawf/api/admin/invites"):
                if postDenied {
                    status = 401
                    body = ["message": Self.syntheticToken]
                    break
                }
                let draft = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let seconds = try #require(draft["expiresInSeconds"] as? Int)
                expiry = seconds
                let start = Date(timeIntervalSince1970: 1_795_123_900)
                let formatter = ISO8601DateFormatter()
                let invite: [String: Any] = ["id": "invite_fixture", "label": draft["label"] ?? NSNull(),
                    "role": try #require(draft["role"]), "simpleMode": try #require(draft["simpleMode"]),
                    "maxUses": try #require(draft["maxUses"]), "usedCount": 0, "createdAt": formatter.string(from: start),
                    "expiresAt": formatter.string(from: start.addingTimeInterval(Double(seconds))), "revokedAt": NSNull(), "active": true]
                record = invite
                body = ["invite": invite, "token": Self.syntheticToken]
            case ("DELETE", "/yawf/api/admin/invites/invite_fixture"):
                if !noRevoke {
                    record?["active"] = false
                    record?["revokedAt"] = "2026-11-19T18:50:00Z"
                }
                body = ["ok": true]
            default:
                Issue.record("Unexpected fixture route")
                status = 404
                body = [:]
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: headers)), try JSONSerialization.data(withJSONObject: body))
        }
    }

    private static func body(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 2048)
        while true {
            let read = stream.read(&bytes, maxLength: bytes.count)
            if read < 0 { throw URLError(.cannotDecodeContentData) }
            if read == 0 { return data }
            data.append(contentsOf: bytes.prefix(read))
        }
    }
}
