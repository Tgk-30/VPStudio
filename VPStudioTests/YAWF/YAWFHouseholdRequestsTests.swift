import Foundation
import Testing
@testable import VPStudio

/// Household title requests, stream revocation and the phone remote, run
/// through the real YAWFStreamClient against a fake YAWF server.
@Suite("YAWF household requests, stream access and phone remote over HTTP", .serialized)
struct YAWFHouseholdRequestsTests {
    static let title = MediaPreview(id: "movie-tmdb-301", type: .movie, title: "Local City Lights", tmdbId: 301)

    @Test func aMemberRequestsOnceAndSeesWhatAnAdminApproved() async throws {
        let server = HouseholdServer(role: "member")
        let client = try await server.client()

        let first = try await client.requestServerTitle(Self.title)
        guard case .sent(let created) = first else { Issue.record("Expected a new request"); return }
        #expect(created.mediaId == "tt1731108")
        #expect(created.media?.title == "City Lights")
        let body = try #require(server.lastBody(for: "/yawf/api/library/requests"))
        #expect(body["mediaId"] as? String == "tt1731108")
        #expect((body["preview"] as? [String: Any])?["id"] as? String == "tt1731108")
        #expect(server.lastCSRF(for: "/yawf/api/library/requests") == "fixture-csrf")

        #expect(try await client.requestServerTitle(Self.title) == .alreadyRequested)
        #expect(server.writes(to: "/yawf/api/library/requests") == 2)

        #expect(try await client.titleRequestReviewAvailable() == false)
        await #expect(throws: YAWFTitleRequestError.administratorRequired) {
            _ = try await client.reviewTitleRequests(.pending)
        }
        #expect(try await client.householdRequestedTitles().isEmpty)

        server.approveAll(by: "Owner")
        let approved = try await client.householdRequestedTitles()
        #expect(approved.map(\.title) == ["City Lights"])
        #expect(approved.first?.decidedByDisplayName == "Owner")
    }

    @Test func anAdminApprovesOrDeclinesWithAReasonAndALateDecisionIsReported() async throws {
        let server = HouseholdServer(role: "admin")
        server.seedPending(id: "request_a", by: "Kid")
        server.seedPending(id: "request_b", by: "Guest")
        let client = try await server.client()
        #expect(try await client.titleRequestReviewAvailable())

        let pending = try await client.reviewTitleRequests(.pending)
        #expect(pending.map(\.id) == ["request_a", "request_b"])
        #expect(server.lastQuery(for: "/yawf/api/admin/requests") == "status=pending")

        try await client.decideTitleRequest(pending[0], approve: true)
        try await client.decideTitleRequest(pending[1], approve: false, reason: "  Not for this house  ")
        #expect(server.lastBody(for: "/yawf/api/admin/requests/request_b/deny")?["reason"] as? String == "Not for this house")
        #expect(server.lastBody(for: "/yawf/api/admin/requests/request_a/approve") == nil)

        #expect(try await client.reviewTitleRequests(.pending).isEmpty)
        let declined = try await client.reviewTitleRequests(.denied)
        #expect(declined.first?.decisionReason == "Not for this house")

        // Someone else decided it between the list read and the tap.
        await #expect(throws: YAWFTitleRequestError.alreadyDecided) {
            try await client.decideTitleRequest(pending[0], approve: false)
        }
    }

    @Test func requestModelReloadsBothListsAfterADecision() async throws {
        let server = HouseholdServer(role: "owner")
        server.seedPending(id: "request_a", by: "Kid")
        let client = try await server.client()
        let model = await YAWFTitleRequestsModel()
        let calls = YAWFTitleRequestsModel.Client(
            household: { try await client.householdRequestedTitles() },
            canReview: { try await client.titleRequestReviewAvailable() },
            queue: { try await client.reviewTitleRequests($0) },
            decide: { try await client.decideTitleRequest($0, approve: $1, reason: $2) })
        await model.load(status: .pending, client: calls)
        let queue = await model.queue
        guard case .loaded(let rows) = queue, let row = rows.first else { Issue.record("Expected a queue"); return }
        #expect(await model.canReview)
        await model.decide(row, approve: true, reason: nil, status: .pending, client: calls)
        #expect(await model.queue == .loaded([]))
        let household = await model.household
        guard case .loaded(let approved) = household else { Issue.record("Expected approved titles"); return }
        #expect(approved.map(\.id) == ["request_a"])
        #expect(await model.notice?.message == "Approved “City Lights”.")
    }

    @Test func onlyAdminsCanStopAStreamAndAnEndedOneIsReportedAsSuch() async throws {
        let stream = YAWFServerOpenStreams.Stream(id: "stream_1", displayName: "Kid", username: "kid", title: "City Lights",
            contentType: "video/mp4", createdAt: "2026-12-17T10:00:00Z", expiresAt: "2026-12-17T22:00:00Z",
            bytesServed: 1_024, lastAccessedAt: nil, lastStatus: 206)
        let member = HouseholdServer(role: "member")
        await #expect(throws: YAWFStreamRevocationError.administratorRequired) {
            try await member.client().revokeServerStream(stream)
        }
        #expect(member.writes(to: "/yawf/api/admin/streams/stream_1/revoke") == 0)

        let admin = HouseholdServer(role: "admin")
        let client = try await admin.client()
        try await client.revokeServerStream(stream)
        #expect(admin.lastCSRF(for: "/yawf/api/admin/streams/stream_1/revoke") == "fixture-csrf")
        await #expect(throws: YAWFStreamRevocationError.alreadyEnded) { try await client.revokeServerStream(stream) }
    }

    @Test func twoFactorSetupAndAWrongPasswordDoesNotSignThisDeviceOut() async throws {
        let server = HouseholdServer(role: "owner")
        let client = try await server.client()
        #expect(try await client.twoFactorStatus() == .init(enabled: false, enrollmentPending: false))
        let enrollment = try await client.beginTwoFactorEnrollment()
        #expect(enrollment.groupedSecret == "JBSW Y3DP EHPK 3PXP")
        #expect(!String(describing: enrollment).contains("JBSW"))
        await #expect(throws: YAWFTwoFactorError.invalidCode) { try await client.confirmTwoFactor(code: "000000") }
        try await client.confirmTwoFactor(code: "123456")
        #expect(server.lastBody(for: "/yawf/api/auth/totp/confirm")?["code"] as? String == "123456")
        #expect(try await client.twoFactorStatus().enabled)

        await #expect(throws: YAWFTwoFactorError.incorrectPasswordOrCode) {
            try await client.disableTwoFactor(password: "wrong", code: "123456")
        }
        // Still signed in: the next call doesn't sign in again.
        let bootstraps = server.count("/yawf/api/bootstrap")
        #expect(try await client.twoFactorStatus().enabled)
        #expect(server.count("/yawf/api/bootstrap") == bootstraps)
        try await client.disableTwoFactor(password: "right", code: "123456")
        #expect(try await client.twoFactorStatus().enabled == false)

        let member = HouseholdServer(role: "member")
        await #expect(throws: YAWFTwoFactorError.administratorRequired) { _ = try await member.client().twoFactorStatus() }
        #expect(member.count("/yawf/api/auth/totp") == 0)
    }

    @Test func serverLibrarySavesMovesAndOrganizesFoldersWithConfirmation() async throws {
        let server = HouseholdServer(role: "member")
        let client = try await server.client()
        var library = try await client.serverLibrary()
        #expect(library.profileName == "Evening")
        #expect(library.browsableFolders.map { library.displayName(of: $0) } == ["All Saved", "Release Wait", "Watched"])
        #expect(library.entries.isEmpty)

        library = try await client.saveToServerLibrary(Self.title, folder: nil, from: library)
        let saved = try #require(library.entries.first)
        #expect(saved.mediaId == "tt1731108" && saved.folderId == "sys-favorites-fixture_first")
        let upsert = try #require(server.lastBody(for: "/yawf/api/library/tt1731108"))
        #expect(upsert["listType"] as? String == "favorites")
        #expect(upsert["folderId"] == nil || upsert["folderId"] is NSNull)

        library = try await client.createServerLibraryFolder(named: "  Weekend  ", from: library)
        let weekend = try #require(library.folders.first { $0.name == "Weekend" })
        #expect(weekend.canEdit)
        library = try await client.moveServerLibraryEntry(saved, to: weekend, from: library)
        #expect(library.entries(in: weekend).map(\.mediaId) == ["tt1731108"])
        #expect(!library.entries.contains { $0.id == saved.id })

        library = try await client.renameServerLibraryFolder(weekend, to: "Weekend Films", from: library)
        let renamed = try #require(library.folder(weekend.id))
        #expect(renamed.name == "Weekend Films")
        let renameBody = try #require(server.lastBody(for: "/yawf/api/library/folders/\(weekend.id)"))
        #expect(renameBody["folderKind"] as? String == "manual" && renameBody["isSystem"] as? Bool == false)

        let watched = try #require(library.browsableFolders.first { $0.folderKind == "watched" })
        await #expect(throws: YAWFServerLibraryError.protectedFolder) {
            _ = try await client.deleteServerLibraryFolder(watched, from: library)
        }
        library = try await client.deleteServerLibraryFolder(renamed, from: library)
        #expect(library.folder(weekend.id) == nil)
        // The server moved the folder's title back to All Saved.
        let back = try #require(library.entries.first)
        #expect(back.folderId == "sys-favorites-fixture_first")
        library = try await client.removeServerLibraryEntry(back, from: library)
        #expect(library.entries.isEmpty)
        #expect(server.writes(to: "/yawf/api/library/entry/\(back.id)") == 1)
    }

    @Test func phoneRemoteDrivesTheRealClientRoutes() async throws {
        let server = HouseholdServer(role: "member")
        let client = try await server.client()
        let pairing = try await client.createPhoneRemote()
        #expect(pairing.code == "042917")
        #expect(server.lastCSRF(for: "/yawf/api/remote/sessions") == "fixture-csrf")

        server.pairPhone(commands: [["type": "pause", "sequence": 1, "createdAt": "x"],
                                    ["type": "seek-relative", "value": -10, "sequence": 2, "createdAt": "x"]])
        let snapshot = try await client.phoneRemoteSnapshot(pairing.id, after: 0)
        #expect(snapshot.isPaired && snapshot.controllerName == "Pixel")
        #expect(snapshot.commands.compactMap(\.command) == [.pause, .seekRelative(-10)])
        #expect(server.lastQuery(for: "/yawf/api/remote/sessions/remote_1") == "after=0")

        try await client.publishPhoneRemoteState(pairing.id, state: .init(title: "City Lights", subtitle: nil,
            playing: false, positionSeconds: 42, durationSeconds: nil, volume: 0.5, muted: false))
        let state = try #require(server.lastBody(for: "/yawf/api/remote/sessions/remote_1/state"))
        #expect(state["subtitle"] is NSNull && state["positionSeconds"] as? Double == 42)
        #expect(server.method(for: "/yawf/api/remote/sessions/remote_1/state") == "PUT")

        try await client.endPhoneRemote(pairing.id)
        #expect(server.method(for: "/yawf/api/remote/sessions/remote_1") == "DELETE")
        // A session this client didn't create, or already ended, is never polled.
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            _ = try await client.phoneRemoteSnapshot(pairing.id, after: 2)
        }
    }
}

final class HouseholdServer: @unchecked Sendable {
    private let lock = NSLock()
    private let role: String
    private var requests: [URLRequest] = []
    private var rows: [[String: Any]] = []
    private var revoked: Set<String> = []
    private var remotePaired = false
    private var remoteCommands: [[String: Any]] = []
    private var totpEnabled = false
    private var folders: [[String: Any]] = [
        HouseholdServer.folder("sys-favorites-fixture_first", "Library", kind: "system_root", parent: nil),
        HouseholdServer.folder("sys-favorites-watched-fixture_first", "Watched", kind: "watched",
                               parent: "sys-favorites-fixture_first"),
        HouseholdServer.folder("sys-favorites-release-wait-fixture_first", "Release Wait", kind: "release_wait",
                               parent: "sys-favorites-fixture_first")
    ]
    private var library: [[String: Any]] = []
    private var nextID = 0

    static func folder(_ id: String, _ name: String, kind: String, parent: String?) -> [String: Any] {
        ["id": id, "name": name, "parentId": parent as Any? ?? NSNull(), "listType": "favorites", "folderKind": kind,
         "isSystem": kind != "manual", "createdAt": "2026-12-17T10:00:00Z", "updatedAt": "2026-12-17T10:00:00Z"]
    }
    private var totpPending = false

    init(role: String) { self.role = role }

    func client() async throws -> YAWFStreamClient {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://household.example.test/yawf")
        return YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond))
    }

    func seedPending(id: String, by name: String) {
        lock.withLock { rows.append(Self.row(id: id, status: "pending", by: name)) }
    }
    func approveAll(by name: String) {
        lock.withLock {
            for index in rows.indices where rows[index]["status"] as? String == "pending" {
                rows[index]["status"] = "approved"
                rows[index]["decidedByDisplayName"] = name
                rows[index]["decidedAt"] = "2026-12-17T11:00:00Z"
            }
        }
    }
    func pairPhone(commands: [[String: Any]]) { lock.withLock { remotePaired = true; remoteCommands = commands } }

    private func matching(_ path: String) -> [URLRequest] { lock.withLock { requests.filter { $0.url?.path == path } } }
    func writes(to path: String) -> Int { matching(path).filter { $0.httpMethod != "GET" }.count }
    func lastCSRF(for path: String) -> String? { matching(path).last?.value(forHTTPHeaderField: "x-csrf-token") }
    func lastQuery(for path: String) -> String? { matching(path).last?.url?.query }
    func method(for path: String) -> String? { matching(path).last?.httpMethod }
    func count(_ path: String) -> Int { matching(path).count }
    func lastBody(for path: String) -> [String: Any]? {
        guard let request = matching(path).last, let data = Self.body(request) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func row(id: String, status: String, by name: String) -> [String: Any] {
        ["id": id, "mediaId": "tt1731108", "status": status, "requestedAt": "2026-12-17T10:00:00Z",
         "decisionReason": NSNull(), "decidedAt": NSNull(), "requestedByDisplayName": name, "decidedByDisplayName": NSNull(),
         "preview": ["id": "tt1731108", "title": "City Lights", "type": "movie", "year": 2021, "tmdbId": 301]]
    }

    static func body(_ request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        return try lock.withLock {
            requests.append(request)
            let identity: [String: Any] = ["username": "fixture", "role": role, "userId": "user_fixture",
                "sessionId": "session_fixture", "profileId": "fixture_first", "displayName": "Evening",
                "isKid": false, "maturityMax": NSNull()]
            var status = 200
            var headers = ["Content-Type": "application/json"]
            let admin = role == "owner" || role == "admin"
            let response: Any
            let path = url.path
            switch (request.httpMethod ?? "GET", path) {
            case ("GET", "/yawf/api/bootstrap"):
                headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/yawf; HttpOnly; Secure"
                response = ["setupRequired": false, "session": identity, "csrfToken": "fixture-csrf"]
            case ("GET", "/yawf/api/auth/session"):
                response = ["session": identity]
            case ("GET", "/yawf/api/media/detail"):
                response = ["item": ["id": "tt1731108", "title": "City Lights", "type": "movie", "year": 2021, "tmdbId": 301]]
            case ("POST", "/yawf/api/library/requests"):
                if rows.contains(where: { $0["mediaId"] as? String == "tt1731108" }) {
                    status = 409
                    response = ["error": "You've already requested this title."]
                } else {
                    let row = Self.row(id: "request_new", status: "pending", by: "Evening")
                    rows.append(row)
                    response = ["request": row]
                }
            case ("GET", "/yawf/api/library/requested"):
                response = ["items": rows.filter { $0["status"] as? String == "approved" }]
            case ("GET", "/yawf/api/admin/requests"):
                if admin {
                    let wanted = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? "pending"
                    response = ["requests": rows.filter { $0["status"] as? String == wanted }]
                } else { status = 403; response = ["error": "Admin required"] }
            case ("POST", let p) where p.hasPrefix("/yawf/api/admin/requests/"):
                let parts = p.split(separator: "/")
                let id = String(parts[4]), approve = parts[5] == "approve"
                if !admin { status = 403; response = ["error": "Admin required"] }
                else if let index = rows.firstIndex(where: { $0["id"] as? String == id && $0["status"] as? String == "pending" }) {
                    rows[index]["status"] = approve ? "approved" : "denied"
                    rows[index]["decidedAt"] = "2026-12-17T11:00:00Z"
                    rows[index]["decidedByDisplayName"] = "Evening"
                    if !approve, let body = Self.body(request),
                       let reason = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] {
                        rows[index]["decisionReason"] = reason
                    }
                    response = ["ok": true]
                } else { status = 404; response = ["error": "Pending request not found."] }
            case ("POST", let p) where p.hasPrefix("/yawf/api/admin/streams/"):
                let id = String(p.split(separator: "/")[4])
                if !admin { status = 403; response = ["error": "Admin required"] }
                else if revoked.insert(id).inserted { response = ["ok": true] }
                else { status = 404; response = ["error": "Active stream session not found."] }
            case ("GET", "/yawf/api/auth/totp"):
                response = ["enabled": totpEnabled, "enrollmentPending": totpPending]
            case ("POST", "/yawf/api/auth/totp/enroll"):
                totpPending = true
                response = ["secret": "JBSWY3DPEHPK3PXP",
                            "otpauthUrl": "otpauth://totp/YAWF%20Stream%3Afixture?secret=JBSWY3DPEHPK3PXP&issuer=YAWF%20Stream"]
            case ("POST", "/yawf/api/auth/totp/confirm"):
                let fields = Self.body(request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if !totpPending { status = 409; response = ["error": "Start two-factor enrollment first."] }
                else if fields?["code"] as? String != "123456" { status = 400; response = ["error": "Invalid authenticator code."] }
                else { totpEnabled = true; totpPending = false; response = ["ok": true, "enabled": true] }
            case ("POST", "/yawf/api/auth/totp/disable"):
                let fields = Self.body(request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if fields?["currentPassword"] as? String == "right", fields?["code"] as? String == "123456" {
                    totpEnabled = false
                    response = ["ok": true, "enabled": false]
                } else { status = 401; response = ["error": "Password or authenticator code is incorrect."] }
            case ("GET", "/yawf/api/library/folders"):
                #expect(url.query == "listType=favorites")
                response = ["folders": folders]
            case ("GET", "/yawf/api/library"):
                #expect(url.query == "listType=favorites")
                response = ["items": library]
            case ("POST", "/yawf/api/library/folders"):
                let fields = try #require(Self.body(request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
                nextID += 1
                let created = Self.folder("folder_\(nextID)", (fields["name"] as? String) ?? "", kind: "manual",
                                          parent: "sys-favorites-fixture_first")
                folders.append(created)
                response = ["folder": created]
            case ("PUT", let p) where p.hasPrefix("/yawf/api/library/folders/"):
                let id = String(p.split(separator: "/").last!)
                let fields = try #require(Self.body(request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
                if let index = folders.firstIndex(where: { $0["id"] as? String == id }) { folders[index]["name"] = fields["name"] }
                response = ["ok": true]
            case ("DELETE", let p) where p.hasPrefix("/yawf/api/library/folders/"):
                let id = String(p.split(separator: "/").last!)
                folders.removeAll { $0["id"] as? String == id }
                for index in library.indices where library[index]["folderId"] as? String == id {
                    library[index]["folderId"] = "sys-favorites-fixture_first"
                }
                response = ["ok": true]
            case ("DELETE", let p) where p.hasPrefix("/yawf/api/library/entry/"):
                let id = String(p.split(separator: "/").last!)
                library.removeAll { $0["id"] as? String == id }
                response = ["ok": true]
            case ("PUT", let p) where p.hasPrefix("/yawf/api/library/"):
                let mediaID = String(p.split(separator: "/").last!)
                let fields = try #require(Self.body(request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
                #expect(fields["listType"] as? String == "favorites")
                let folder = (fields["folderId"] as? String) ?? "sys-favorites-fixture_first"
                if !library.contains(where: { $0["mediaId"] as? String == mediaID && $0["folderId"] as? String == folder }) {
                    nextID += 1
                    library.append(["id": "lib_\(nextID)", "mediaId": mediaID, "folderId": folder, "listType": "favorites",
                                    "addedAt": "2026-12-17T10:00:00Z", "preview": fields["preview"] as Any])
                }
                response = ["ok": true]
            case ("POST", "/yawf/api/remote/sessions"):
                response = ["session": ["id": "remote_1", "pairingCode": "042917",
                    "pairingExpiresAt": "2099-01-01T00:15:00.000Z", "expiresAt": "2099-01-01T12:00:00.000Z"]]
            case ("GET", "/yawf/api/remote/sessions/remote_1"):
                response = ["session": ["paired": remotePaired, "controllerName": remotePaired ? "Pixel" as Any : NSNull(),
                    "expiresAt": "2099-01-01T12:00:00.000Z", "state": [:] as [String: Any], "commands": remoteCommands]]
            case ("PUT", "/yawf/api/remote/sessions/remote_1/state"):
                response = ["state": [:] as [String: Any]]
            case ("DELETE", "/yawf/api/remote/sessions/remote_1"):
                response = ["ok": true]
            default:
                Issue.record("Unexpected \(request.httpMethod ?? "?") \(path)")
                status = 404
                response = ["error": "Not found"]
            }
            let data = try JSONSerialization.data(withJSONObject: response)
            let reply = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
            return (reply, data)
        }
    }
}
