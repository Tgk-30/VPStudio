import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("YAWF server account roster")
struct YAWFServerAccountsTests {
    @Test(arguments: ["owner", "admin"])
    func verifiedAdministratorsSeeOnlyValidatedReadOnlyRows(role: String) async throws {
        let fixture = AccountDirectoryFixture(role: role)
        let (client, _) = try await fixture.client()
        let directory = try await client.serverAccounts()
        #expect(directory.showsRoster)
        #expect(directory.creationAuthority != nil)
        #expect(directory.entries.map(\.id) == ["profile_current", "profile_guest", "profile_child"])
        #expect(directory.entries.last?.username == directory.identity.username)
        #expect(directory.matching("  guest ").map(\.id) == ["profile_guest"])
        #expect(directory.matching("restricted").first?.disabled == true)
        #expect(directory.matching("retired query").isEmpty)
        #expect(fixture.paths == ["/yawf/api/bootstrap", "/yawf/api/auth/session",
                                  "/yawf/api/profiles", "/yawf/api/auth/session"])
        for request in fixture.requests.dropFirst() {
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
            #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie")
        }
    }

    @Test(arguments: ["member", "restricted", "future-role", "kid-owner", "uncertain-admin"])
    func limitedSessionsNeverRequestTheRoster(role: String) async throws {
        let fixture = AccountDirectoryFixture(role: role)
        let (client, _) = try await fixture.client()
        let directory = try await client.serverAccounts()
        #expect(!directory.showsRoster)
        #expect(directory.creationAuthority == nil)
        #expect(directory.entries.map(\.id) == ["profile_current"])
        #expect(fixture.paths == ["/yawf/api/bootstrap", "/yawf/api/auth/session"])
    }

    @Test(arguments: ["role", "sessionId", "userId", "profileId", "isKid"])
    func changedIdentityRetiresTheCompleteOldRoster(field: String) async throws {
        let fixture = AccountDirectoryFixture(changedField: field)
        let (client, _) = try await fixture.client()
        await #expect(throws: YAWFServerAccountsError.connectionChanged) { try await client.serverAccounts() }
        #expect(fixture.paths.filter { $0.hasSuffix("/auth/session") }.count == 2)
    }

    @Test(arguments: ["duplicate", "malformed", "wrong-scope"])
    func invalidRosterDoesNotFallBackToShowingUnverifiedRows(change: String) async throws {
        let fixture = AccountDirectoryFixture(invalidRoster: change)
        let (client, _) = try await fixture.client()
        let error: YAWFServerAccountsError = change == "wrong-scope" ? .connectionChanged : .invalidData
        await #expect(throws: error) { try await client.serverAccounts() }
    }

    @Test(arguments: [401, 403, 404, 503])
    func reportsScopeAndConnectionErrorsWithoutExposingResponseText(status: Int) async throws {
        let fixture = AccountDirectoryFixture(rosterStatus: status)
        let (client, _) = try await fixture.client()
        let error: YAWFServerAccountsError = switch status {
        case 401: .reconnectRequired
        case 403: .accessDenied
        case 404: .unsupported
        default: .unavailable
        }
        await #expect(throws: error) { try await client.serverAccounts() }
        #expect(fixture.paths.count == 3)
        if status == 401 {
            await #expect(throws: YAWFServerAccountsError.reconnectRequired) { try await client.serverAccounts() }
            #expect(fixture.paths.count == 3)
        }
    }

    @Test func savedServerChangeWhileReceivingRowsInvalidatesTheResult() async throws {
        let held = DispatchSemaphore(value: 0)
        let fixture = AccountDirectoryFixture(rosterGate: held)
        let (client, settings) = try await fixture.client()
        let work = Task { try await client.serverAccounts() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !fixture.paths.contains("/yawf/api/profiles"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.paths.last == "/yawf/api/profiles")
        do {
            try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://other.example.test")
        } catch {
            held.signal()
            work.cancel()
            _ = await work.result
            throw error
        }
        held.signal()
        await #expect(throws: YAWFServerAccountsError.connectionChanged) { try await work.value }
        #expect(fixture.paths.last == "/yawf/api/profiles")
    }
}

@Suite("YAWF server account creation")
struct YAWFServerAccountCreationTests {
    private func draft(role: YAWFInviteRole = .member) -> YAWFServerAccountDraft {
        var result = YAWFServerAccountDraft()
        result.displayName = " Weekend viewer "
        result.username = " QA_Viewer "
        result.password = "  Fixture-only  "
        result.role = role
        return result
    }

    @Test(arguments: ["owner", "admin"])
    func creationUsesTheConfirmedServerAndReturnsOnlyTheVerifiedNewRow(role: String) async throws {
        let fixture = AccountDirectoryFixture(role: role, creation: .normal)
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverAccounts()
        let requested: YAWFInviteRole = role == "owner" ? .admin : .restricted
        let result = try await client.createServerAccount(draft(role: requested), from: snapshot)
        #expect(result.account.id == "profile_new")
        #expect(result.account.username == "qa_viewer")
        #expect(result.account.role.rawValue == requested.rawValue)
        #expect(result.directory.entries.count == snapshot.entries.count + 1)
        #expect(result.directory.entries.first == snapshot.entries.first)
        #expect(fixture.requests.filter { $0.httpMethod == "POST" }.count == 1)
        #expect(Array(fixture.paths.suffix(5)) == [
            "/yawf/api/auth/session", "/yawf/api/profiles", "/yawf/api/auth/session",
            "/yawf/api/profiles", "/yawf/api/auth/session"
        ])
    }

    @Test func anAdministratorCannotSubmitAnAdministratorAndDuplicateUsernamesAreRejected() async throws {
        let fixture = AccountDirectoryFixture(role: "admin", creation: .normal)
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverAccounts()
        await #expect(throws: YAWFServerAccountCreationError.accessDenied) {
            try await client.createServerAccount(draft(role: .admin), from: snapshot)
        }
        var existing = draft()
        existing.username = " GUEST "
        let duplicate = existing
        await #expect(throws: YAWFServerAccountCreationError.alreadyExists) {
            try await client.createServerAccount(duplicate, from: snapshot)
        }
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func changingTheSavedServerAfterReviewSendsNoNewPassword() async throws {
        let fixture = AccountDirectoryFixture(creation: .normal)
        let (client, settings) = try await fixture.client()
        let snapshot = try await client.serverAccounts()
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://other.example.test")
        await #expect(throws: YAWFServerAccountCreationError.connectionChanged) {
            try await client.createServerAccount(draft(), from: snapshot)
        }
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func aFreshSessionDowngradeDoesNotSendTheMutation() async throws {
        let fixture = AccountDirectoryFixture(creation: .roleChanged)
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverAccounts()
        await #expect(throws: YAWFServerAccountCreationError.connectionChanged) {
            try await client.createServerAccount(draft(), from: snapshot)
        }
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: [AccountDirectoryFixture.Creation.missingRow, .wrongReply, .lostReply, .scopeChangedAfterWrite])
    func uncertainResultsNeverClaimSuccessOrRetry(mode: AccountDirectoryFixture.Creation) async throws {
        let fixture = AccountDirectoryFixture(creation: mode)
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverAccounts()
        await #expect(throws: YAWFServerAccountCreationError.unconfirmed) {
            try await client.createServerAccount(draft(), from: snapshot)
        }
        #expect(fixture.requests.filter { $0.httpMethod == "POST" }.count == 1)
    }

    @Test func draftValidationDoesNotTrimOrNormalizeThePassword() throws {
        let value = try draft().submission(under: .owner)
        #expect(value.displayName == "Weekend viewer")
        #expect(value.username == "qa_viewer")
        #expect(value.password == "  Fixture-only  ")
        var invalid = draft()
        invalid.username = "other/person"
        #expect(throws: YAWFServerAccountCreationError.invalidDraft) { try invalid.submission(under: .owner) }
        invalid = draft()
        invalid.password = "tooTiny"
        #expect(throws: YAWFServerAccountCreationError.invalidDraft) { try invalid.submission(under: .owner) }
    }
}

@Suite("YAWF server account editing")
struct YAWFServerAccountEditTests {
    @Test(arguments: [false, true])
    func editTargetsTheExactProfileAndRechecksTheSavedResult(editsCurrent: Bool) async throws {
        let fixture = AccountDirectoryFixture(edit: .normal)
        let (client, _) = try await fixture.client()
        let snapshot = try await client.serverAccounts()
        let id = editsCurrent ? "profile_current" : "profile_child"
        let original = try #require(snapshot.entries.first { $0.id == id })
        let nextMode = editsCurrent ? original.simpleMode : false
        let edit = try YAWFServerAccountEdit(original: original, displayName: " New cinema name ", simpleMode: nextMode)
        let updated = try await client.editServerAccount(edit, from: snapshot)
        #expect(updated.entries.filter { $0.id != id } == snapshot.entries.filter { $0.id != id })
        let verified = try #require(updated.entries.first { $0.id == id })
        #expect(verified.displayName == "New cinema name")
        #expect(verified.simpleMode == nextMode)
        #expect(verified.username == original.username && verified.role == original.role && verified.disabled == original.disabled)
        #expect(updated.identity.displayName == (editsCurrent ? "New cinema name" : snapshot.identity.displayName))
        let writes = fixture.requests.filter { $0.httpMethod == "PATCH" }
        #expect(writes.map { $0.url?.path } == ["/yawf/api/profiles/\(id)"])
        let posted = try #require(writes.first)
        #expect(posted.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(fixture.patchKeys == (editsCurrent ? ["displayName"] : ["displayName", "simpleMode"]))
        #expect(Array(fixture.paths.suffix(7)) == [
            "/yawf/api/auth/session", "/yawf/api/profiles", "/yawf/api/auth/session", "/yawf/api/profiles/\(id)",
            "/yawf/api/auth/session", "/yawf/api/profiles", "/yawf/api/auth/session"
        ])
    }

    @Test func limitedOrRetiredScopeCannotEdit() async throws {
        let member = AccountDirectoryFixture(role: "member", edit: .normal)
        let (memberClient, _) = try await member.client()
        let memberDirectory = try await memberClient.serverAccounts()
        let edit = try YAWFServerAccountEdit(original: #require(memberDirectory.entries.first),
            displayName: "Unsent", simpleMode: nil)
        await #expect(throws: YAWFServerAccountEditError.accessDenied) {
            try await memberClient.editServerAccount(edit, from: memberDirectory)
        }
        #expect(member.requests.allSatisfy { $0.httpMethod == "GET" })

        let owner = AccountDirectoryFixture(edit: .normal)
        let (ownerClient, settings) = try await owner.client()
        let ownerDirectory = try await ownerClient.serverAccounts()
        let intended = try YAWFServerAccountEdit(original: #require(ownerDirectory.entries.first),
            displayName: "Unsent", simpleMode: false)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://different.example.test")
        await #expect(throws: YAWFServerAccountEditError.connectionChanged) {
            try await ownerClient.editServerAccount(intended, from: ownerDirectory)
        }
        #expect(owner.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: [AccountDirectoryFixture.Edit.changedRow, .downgraded, .lostReply, .wrongRow, .scopeChangedAfterWrite])
    func staleRowsAndUnconfirmedWritesAreNotRetried(mode: AccountDirectoryFixture.Edit) async throws {
        let fixture = AccountDirectoryFixture(edit: mode)
        let (client, _) = try await fixture.client()
        let directory = try await client.serverAccounts()
        let original = try #require(directory.entries.first { $0.id == "profile_child" })
        let edit = try YAWFServerAccountEdit(original: original, displayName: "Home cinema", simpleMode: false)
        let expected: YAWFServerAccountEditError = mode == .changedRow ? .accountChanged
            : mode == .downgraded ? .connectionChanged : .unconfirmed
        await #expect(throws: expected) {
            try await client.editServerAccount(edit, from: directory)
        }
        #expect(fixture.requests.filter { $0.httpMethod == "PATCH" }.count == (expected == .unconfirmed ? 1 : 0))
    }

    @Test func patchDoesNotInventAValueForAnUnknownViewingMode() throws {
        let entry = YAWFServerAccounts.Entry(id: "fixture", displayName: "Cinema", username: "cinema", role: .member)
        #expect(throws: YAWFServerAccountEditError.noChanges) {
            try YAWFServerAccountEdit(original: entry, displayName: " Cinema ", simpleMode: nil)
        }
        #expect(throws: YAWFServerAccountEditError.invalidDraft) {
            try YAWFServerAccountEdit(original: entry, displayName: "New", simpleMode: false)
        }
        let edit = try YAWFServerAccountEdit(original: entry, displayName: "New", simpleMode: nil)
        let bytes = try JSONEncoder().encode(edit.patch)
        #expect(String(decoding: bytes, as: UTF8.self) == #"{"displayName":"New"}"#)
    }

    #if os(visionOS)
    @Test @MainActor func accountEditReviewRendersAtStandardAndLargestText() throws {
        let entry = YAWFServerAccounts.Entry(id: "fixture", displayName: "Weekend viewer", username: "weekend",
            role: .member, simpleMode: true)
        let edit = try YAWFServerAccountEdit(original: entry, displayName: "Weekend cinema", simpleMode: false)
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = YAWFServerAccountEditReview(serverName: "Household server", edit: edit, onSave: {}, onBack: {})
                .padding(28).frame(width: 700)
                .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 700 && image.size.height > 220)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_ACCOUNT_EDIT_RENDER"] {
                let file = URL(fileURLWithPath: directory).appendingPathComponent(size.isAccessibilitySize ? "ax5.png" : "standard.png")
                try #require(image.pngData()).write(to: file)
            }
        }
    }
    #endif

}

@Suite("YAWF server account roles")
struct YAWFServerAccountRoleTests {
    @Test(arguments: ["owner", "admin"])
    func roleChangeUsesTheAccountRouteAndVerifiesEveryAffectedProfile(role: String) async throws {
        let fixture = AccountDirectoryFixture(role: role, roleChange: .normal)
        let (client, _) = try await fixture.client()
        let before = try await client.serverAccounts()
        let entry = try #require(before.entries.first { $0.id == "profile_guest" })
        let next: YAWFServerRole = role == "owner" ? .admin : .member
        let change = try YAWFServerAccountRoleChange(original: entry, role: next, directory: before)
        #expect(change.affectedProfiles.map(\.id) == ["profile_guest", "profile_guest_second"])
        let after = try await client.changeServerAccountRole(change, from: before)
        #expect(change.verified(in: after))
        #expect(after.identity == before.identity)
        #expect(after.entries.filter { $0.username != "guest" } == before.entries.filter { $0.username != "guest" })
        #expect(fixture.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.path } == ["/yawf/api/profiles/profile_guest/role"])
        #expect(fixture.roleSent == next.rawValue)
    }

    @Test func noSelfRoleChangeThroughAnotherProfileAndNoAdminTierChangesForAdmins() async throws {
        let fixture = AccountDirectoryFixture(role: "admin", roleChange: .normal)
        let (client, _) = try await fixture.client()
        let before = try await client.serverAccounts()
        let sibling = try #require(before.entries.first { $0.id == "profile_child" })
        let target = try #require(before.entries.first { $0.id == "profile_guest" })
        #expect(before.roleChoices(for: sibling).isEmpty)
        #expect(before.roleChoices(for: target) == [.member])
        #expect(throws: YAWFServerAccountEditError.accessDenied) {
            try YAWFServerAccountRoleChange(original: target, role: .admin, directory: before)
        }
        #expect(throws: YAWFServerAccountEditError.accessDenied) {
            try YAWFServerAccountRoleChange(original: sibling, role: .member, directory: before)
        }
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: [AccountDirectoryFixture.RoleChange.staleSibling, .partialReadback, .wrongReply, .lostReply])
    func staleOrAmbiguousRoleChangesNeverRetry(mode: AccountDirectoryFixture.RoleChange) async throws {
        let fixture = AccountDirectoryFixture(roleChange: mode)
        let (client, _) = try await fixture.client()
        let before = try await client.serverAccounts()
        let entry = try #require(before.entries.first { $0.id == "profile_guest" })
        let change = try YAWFServerAccountRoleChange(original: entry, role: .admin, directory: before)
        let expected: YAWFServerAccountEditError = mode == .staleSibling ? .accountChanged : .unconfirmed
        await #expect(throws: expected) { try await client.changeServerAccountRole(change, from: before) }
        #expect(fixture.requests.filter { $0.httpMethod == "POST" }.count == (mode == .staleSibling ? 0 : 1))
    }

    #if os(visionOS)
    @Test @MainActor func roleReviewShowsEveryAffectedProfileAtLargestText() async throws {
        let fixture = AccountDirectoryFixture(roleChange: .normal)
        let (client, _) = try await fixture.client()
        let before = try await client.serverAccounts()
        let entry = try #require(before.entries.first { $0.id == "profile_guest" })
        let change = try YAWFServerAccountRoleChange(original: entry, role: .admin, directory: before)
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = YAWFServerAccountRoleReview(serverName: "Household server", change: change, onConfirm: {}, onBack: {})
                .padding(28).frame(width: 700)
                .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 700 && image.size.height > 250)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_ACCOUNT_ROLE_RENDER"] {
                let file = URL(fileURLWithPath: directory).appendingPathComponent(size.isAccessibilitySize ? "role-ax5.png" : "role-standard.png")
                try #require(image.pngData()).write(to: file)
            }
        }
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }
    #endif
}

final class AccountDirectoryFixture: @unchecked Sendable {
    enum Creation: Equatable, Sendable { case normal, missingRow, wrongReply, lostReply, roleChanged, scopeChangedAfterWrite }
    enum Edit: Equatable, Sendable { case normal, changedRow, downgraded, lostReply, wrongRow, scopeChangedAfterWrite }
    enum RoleChange: Equatable, Sendable { case normal, staleSibling, partialReadback, wrongReply, lostReply }
    private let lock = NSLock()
    private var calls: [URLRequest] = []
    private var createdRow: [String: Any]?
    private var editedRow: [String: Any]?
    private var sentPatchKeys: Set<String> = []
    private var sentRole: String?
    private let identity: [String: Any]
    private let rows: [[String: Any]]
    private let changedField: String?
    private let rosterStatus: Int
    private let rosterGate: DispatchSemaphore?
    private let creation: Creation?
    private let edit: Edit?
    private let roleChange: RoleChange?
    var requests: [URLRequest] { lock.withLock { calls } }
    var paths: [String] { requests.compactMap { $0.url?.path } }
    var patchKeys: Set<String> { lock.withLock { sentPatchKeys } }
    var roleSent: String? { lock.withLock { sentRole } }

    init(role: String = "owner", changedField: String? = nil, invalidRoster: String? = nil, rosterStatus: Int = 200,
         rosterGate: DispatchSemaphore? = nil, liveContractIdentity: [String: Any]? = nil,
         liveContractRows: [[String: Any]]? = nil, creation: Creation? = nil, edit: Edit? = nil,
         roleChange: RoleChange? = nil) {
        self.changedField = changedField
        self.rosterStatus = rosterStatus
        self.rosterGate = rosterGate
        self.creation = creation
        self.edit = edit
        self.roleChange = roleChange
        let actualRole = role == "kid-owner" ? "owner" : role == "uncertain-admin" ? "admin" : role
        var synthetic: [String: Any] = ["profileId": "profile_current", "username": "fixture", "displayName": "Cinema household",
            "role": actualRole, "userId": "user_current", "sessionId": "session_current",
            "isKid": role == "kid-owner", "maturityMax": role == "kid-owner" ? "PG" as Any : NSNull()]
        if role == "uncertain-admin" { synthetic.removeValue(forKey: "isKid") }
        identity = liveContractIdentity ?? synthetic
        let current: [String: Any] = ["id": "profile_current", "displayName": "Cinema household", "username": "fixture",
            "role": actualRole, "simpleMode": false, "disabled": false]
        let inactive: [String: Any] = ["id": "profile_guest", "displayName": "Family guest", "username": "guest",
            "role": "restricted", "simpleMode": true, "disabled": true]
        let child: [String: Any] = ["id": "profile_child", "displayName": "Second viewer", "username": "fixture",
            "role": actualRole, "simpleMode": true, "disabled": false]
        let syntheticRows: [[String: Any]] = switch invalidRoster {
        case "duplicate": [current, current]
        case "malformed": [current, ["id": "bad", "displayName": "line\nbreak", "username": "malformed", "role": "member"]]
        case "wrong-scope": [inactive, child]
        default: [inactive, current, child]
        }
        let guestSibling: [String: Any] = ["id": "profile_guest_second", "displayName": "Guest evening",
            "username": "guest", "role": "restricted", "simpleMode": false, "disabled": false]
        rows = liveContractRows ?? syntheticRows + (roleChange == nil ? [] : [guestSibling])
    }

    func client() async throws -> (YAWFStreamClient, SettingsManager) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://accounts.example.test/yawf")
        return (.init(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond)), settings)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        #expect(request.httpMethod == "GET"
            || (creation != nil && request.httpMethod == "POST" && url.path == "/yawf/api/profiles")
            || (roleChange != nil && request.httpMethod == "POST" && url.path == "/yawf/api/profiles/profile_guest/role")
            || (edit != nil && request.httpMethod == "PATCH" && url.path.hasPrefix("/yawf/api/profiles/")))
        #expect(url.host == "accounts.example.test")
        let body: [String: Any]
        var status = 200
        var headers = ["Content-Type": "application/json"]
        let sessionReads = lock.withLock {
            calls.append(request)
            return calls.filter { $0.url?.path == "/yawf/api/auth/session" }.count
        }
        switch url.path {
        case "/yawf/api/bootstrap":
            headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/yawf; Secure; HttpOnly"
            body = ["setupRequired": false, "session": identity, "csrfToken": "fixture-csrf"]
        case "/yawf/api/auth/session":
            var current = identity
            if sessionReads > 1, let changedField {
                if changedField == "isKid" { current[changedField] = true }
                else { current[changedField] = changedField == "role" ? "member" : "fixture_changed" }
            }
            if sessionReads > 2 && creation == .roleChanged { current["role"] = "member" }
            if creation == .scopeChangedAfterWrite && lock.withLock({ createdRow != nil }) { current["isKid"] = true }
            if sessionReads > 2 && edit == .downgraded { current["role"] = "member" }
            if let edited = lock.withLock({ editedRow }) {
                if edit == .scopeChangedAfterWrite { current["sessionId"] = "session_replaced" }
                if edited["id"] as? String == current["profileId"] as? String { current["displayName"] = edited["displayName"] }
            }
            body = ["session": current]
        case "/yawf/api/profiles" where request.httpMethod == "POST":
            #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            let bytes = try Self.requestBody(request)
            let draft = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(draft["username"] as? String == "qa_viewer")
            #expect(draft["password"] as? String == "  Fixture-only  ")
            let row: [String: Any] = ["id": "profile_new", "username": "qa_viewer", "displayName": "Weekend viewer",
                "role": draft["role"] ?? "member", "simpleMode": draft["simpleMode"] ?? true, "disabled": false]
            lock.withLock { createdRow = row }
            if creation == .lostReply { throw URLError(.networkConnectionLost) }
            body = ["profile": creation == .wrongReply ? rows[0] : row]
        case "/yawf/api/profiles/profile_guest/role" where request.httpMethod == "POST":
            #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            let bytes = try Self.requestBody(request)
            let changes = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: String])
            #expect(Set(changes.keys) == ["role"])
            let role = try #require(changes["role"])
            lock.withLock { sentRole = role }
            if roleChange == .lostReply { throw URLError(.networkConnectionLost) }
            body = ["ok": true, "role": roleChange == .wrongReply ? "restricted" : role]
        case let path where request.httpMethod == "PATCH" && path.hasPrefix("/yawf/api/profiles/"):
            #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            let bytes = try Self.requestBody(request)
            let changes = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(!changes.isEmpty && Set(changes.keys).isSubset(of: ["displayName", "simpleMode"]))
            var row = try #require(rows.first { $0["id"] as? String == url.lastPathComponent })
            for (key, value) in changes { row[key] = value }
            lock.withLock {
                editedRow = row
                sentPatchKeys = Set(changes.keys)
            }
            if edit == .lostReply { throw URLError(.networkConnectionLost) }
            body = ["ok": true]
        case "/yawf/api/profiles":
            if let rosterGate, rosterGate.wait(timeout: .now() + 4) == .timedOut {
                throw URLError(.timedOut)
            }
            status = rosterStatus
            let appended = creation == .missingRow ? nil : lock.withLock { createdRow }
            let edited = edit == .wrongRow ? nil : lock.withLock { editedRow }
            let newRole = lock.withLock { sentRole }
            let listed = rows.map { row in
                if let edited, row["id"] as? String == edited["id"] as? String { return edited }
                if edit == .changedRow, sessionReads > 2, row["id"] as? String == "profile_child" {
                    var other = row
                    other["displayName"] = "Already renamed elsewhere"
                    return other
                }
                if row["username"] as? String == "guest" {
                    let isSibling = row["id"] as? String == "profile_guest_second"
                    var other = row
                    if roleChange == .staleSibling, isSibling, sessionReads > 2 { other["displayName"] = "Unreviewed profile" }
                    if let newRole, roleChange != .partialReadback || !isSibling { other["role"] = newRole }
                    return other
                }
                return row
            }
            body = status == 200 ? ["profiles": listed + (appended.map { [$0] } ?? [])] : ["message": "Sensitive fixture response"]
        default:
            throw URLError(.unsupportedURL)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: headers))
        return (response, try JSONSerialization.data(withJSONObject: body))
    }

    private static func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        return bytes
    }
}
