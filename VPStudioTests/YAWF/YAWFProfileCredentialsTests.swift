import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("YAWF viewing profile credentials")
struct YAWFProfileCredentialsTests {
    @Test func profileOverridesDoNotWriteSharedIDsAndFallBackAfterRemoval() async throws {
        let fixture = CredentialFixture()
        let client = try await fixture.client()
        let original = try await client.serverProfileCredentials()
        let shared = try #require(original.row(for: .torbox))
        #expect(shared.scope == .server)
        let added = try await client.changeYAWFCredential(.save(shared, label: "Personal"),
            value: CredentialFixture.disposableValue, from: original)
        let current = try #require(added.row(for: .torbox))
        #expect(current.scope == .profile && current.profileId == original.identity.profileId)
        #expect(fixture.states == [.init(method: "PUT", id: nil, onlyExpectedKeys: true, exactValue: true)])

        let rotated = try await client.changeYAWFCredential(.save(current, label: "Private viewer"),
            value: CredentialFixture.disposableValue, from: added)
        let next = try #require(rotated.row(for: .torbox))
        #expect(next.id == current.id && next.label == "Private viewer")
        let removed = try await client.changeYAWFCredential(.remove(next), value: nil, from: rotated)
        #expect(removed.row(for: .torbox) == shared)
        #expect(fixture.states == [
            .init(method: "PUT", id: nil, onlyExpectedKeys: true, exactValue: true),
            .init(method: "PUT", id: current.id, onlyExpectedKeys: true, exactValue: true),
            .init(method: "DELETE", id: current.id, onlyExpectedKeys: true, exactValue: true)
        ])
    }

    @Test(arguments: [CredentialFixture.Mode.restricted, .kid, .foreignProfile])
    func disallowedAndMalformedProfileStatusFailsClosed(mode: CredentialFixture.Mode) async throws {
        let fixture = CredentialFixture(mode)
        let client = try await fixture.client()
        let expected: YAWFProfileCredentialError = mode == .foreignProfile ? .invalidResponse : .accessDenied
        await #expect(throws: expected) { try await client.serverProfileCredentials() }
        #expect(fixture.states.isEmpty)
        #expect(fixture.effectiveReads == (mode == .foreignProfile ? 1 : 0))
    }

    @Test(arguments: [CredentialFixture.Mode.switched, .stale, .lostReply, .unchangedReadback])
    func staleOrUnconfirmedSecretsNeverRetry(mode: CredentialFixture.Mode) async throws {
        let fixture = CredentialFixture(mode)
        let client = try await fixture.client()
        let original = try await client.serverProfileCredentials()
        let shared = try #require(original.row(for: .torbox))
        let expected: YAWFProfileCredentialError = mode == .switched ? .connectionChanged : mode == .stale ? .staleReview : .unconfirmed
        await #expect(throws: expected) {
            try await client.changeYAWFCredential(.save(shared, label: "Personal"),
                value: CredentialFixture.disposableValue, from: original)
        }
        #expect(fixture.states.count == (expected == .unconfirmed ? 1 : 0))
    }

    @Test func optedInHTTPStillCannotWriteCredentialValues() async throws {
        let fixture = CredentialFixture(.http)
        let client = try await fixture.client()
        let snapshot = try await client.serverProfileCredentials()
        #expect(!snapshot.usesHTTPS)
        let row = try #require(snapshot.row(for: .torbox))
        await #expect(throws: YAWFProfileCredentialError.requiresHTTPS) {
            try await client.changeYAWFCredential(.save(row, label: "Personal"),
                value: CredentialFixture.disposableValue, from: snapshot)
        }
        #expect(fixture.states.isEmpty)
    }

    @Test(arguments: ["owner", "admin"])
    func sharedEditUsesOnlyTheAdminRouteAndPreservesItsIDAndPriority(role: String) async throws {
        let fixture = CredentialFixture(role: role)
        let client = try await fixture.client()
        let before = try await client.serverProfileCredentials()
        let existing = try #require(before.row(for: .torbox))
        let after = try await client.changeYAWFCredential(.save(existing, label: "Cinema household", target: .server),
            value: CredentialFixture.disposableValue, from: before)
        let row = try #require(after.row(for: .torbox))
        #expect(row.scope == .server && row.profileId == nil && row.id == existing.id)
        #expect(row.label == "Cinema household" && row.priority == 7)
        #expect(fixture.states == [.init(method: "PUT", id: existing.id, onlyExpectedKeys: true, exactValue: true, targetsShared: true)])
    }

    @Test func missingSharedSettingCanBeAddedWithoutBorrowingAnID() async throws {
        let fixture = CredentialFixture(.missing, role: "owner")
        let client = try await fixture.client()
        let before = try await client.serverProfileCredentials()
        let existing = try #require(before.row(for: .torbox))
        #expect(existing.scope == nil && existing.id == nil)
        let after = try await client.changeYAWFCredential(.save(existing, label: "New shared", target: .server),
            value: CredentialFixture.disposableValue, from: before)
        #expect(after.row(for: .torbox)?.id == "shared_new")
        #expect(fixture.states == [.init(method: "PUT", id: nil, onlyExpectedKeys: true, exactValue: true, targetsShared: true)])
    }

    @Test(arguments: [CredentialFixture.Mode.normal, .hiddenShared, .demoted, .unchangedReadback])
    func sharedWritesFailClosedWhenAuthorityVisibilityOrReadbackIsLost(mode: CredentialFixture.Mode) async throws {
        let fixture = CredentialFixture(mode, role: mode == .normal ? "member" : "admin")
        let client = try await fixture.client()
        let before = try await client.serverProfileCredentials()
        let row = try #require(before.row(for: .torbox))
        let expected: YAWFProfileCredentialError = switch mode {
        case .normal: .accessDenied
        case .hiddenShared: .sharedSettingHidden
        case .demoted: .connectionChanged
        default: .unconfirmed
        }
        await #expect(throws: expected) {
            try await client.changeYAWFCredential(.save(row, label: "Not confirmed", target: .server),
                value: CredentialFixture.disposableValue, from: before)
        }
        #expect(fixture.states.count == (expected == .unconfirmed ? 1 : 0))
    }

    #if os(visionOS)
    @Test @MainActor func secretFreeReviewRendersAtLargestText() async throws {
        let fixture = CredentialFixture()
        let client = try await fixture.client()
        let status = try await client.serverProfileCredentials()
        let row = try #require(status.row(for: .torbox))
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = YAWFProfileCredentialReview(serverName: "Household server", profile: "Weekend viewer",
                change: .save(row, label: "Personal"), onConfirm: {}, onBack: {})
                .padding(28).frame(width: 700)
                .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 700 && image.size.height > 250)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_CREDENTIAL_REVIEW_RENDER"] {
                let file = URL(fileURLWithPath: directory).appendingPathComponent(size.isAccessibilitySize ? "ax5.png" : "standard.png")
                try #require(image.pngData()).write(to: file)
            }
        }
        #expect(fixture.states.isEmpty)
    }

    @Test @MainActor func sharedReviewShowsCrossProfileImpactWithoutASecret() async throws {
        let fixture = CredentialFixture(role: "owner")
        let client = try await fixture.client()
        let status = try await client.serverProfileCredentials()
        let row = try #require(status.row(for: .torbox))
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = YAWFProfileCredentialReview(serverName: "Household server", profile: "Weekend viewer",
                change: .save(row, label: "Household access", target: .server), onConfirm: {}, onBack: {})
                .padding(28).frame(width: 700)
                .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 700 && image.size.height > 220)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_CREDENTIAL_REVIEW_RENDER"] {
                let file = URL(fileURLWithPath: directory)
                    .appendingPathComponent(size.isAccessibilitySize ? "shared-ax5.png" : "shared-standard.png")
                try #require(image.pngData()).write(to: file)
            }
        }
        #expect(fixture.states.isEmpty)
    }
    #endif
}

final class CredentialFixture: @unchecked Sendable {
    enum Mode: Equatable, Sendable {
        case normal, restricted, kid, foreignProfile, switched, stale, lostReply, unchangedReadback, http,
             missing, hiddenShared, demoted
    }
    struct Write: Equatable, Sendable {
        let method: String
        let id: String?
        let onlyExpectedKeys: Bool
        let exactValue: Bool
        var targetsShared = false
    }
    static let disposableValue = "  disposable test value  "
    private let mode: Mode
    private let role: String
    private let lock = NSLock()
    private var writes: [Write] = []
    private var sessionReads = 0
    private var reads = 0
    private var current: [String: Any]?
    private var updatedShared: [String: Any]?
    var states: [Write] { lock.withLock { writes } }
    var effectiveReads: Int { lock.withLock { reads } }

    init(_ mode: Mode = .normal, role: String = "member") {
        self.mode = mode
        self.role = role
    }

    func client() async throws -> YAWFStreamClient {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP, value: mode == .http)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL,
            value: mode == .http ? "http://credentials.local/yawf" : "https://credentials.example.test/yawf")
        return .init(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: handle))
    }

    private func summary(id: String, scope: String, label: String, profileID: String? = nil, priority: Int = 0) -> [String: Any] {
        ["provider": "torbox", "id": id, "scope": scope, "label": label, "profileId": profileID as Any? ?? NSNull(),
         "isActive": true, "priority": priority, "updatedAt": "2026-12-01T00:00:00Z"]
    }

    private func identity(profileID: String, demoted: Bool = false) -> [String: Any] {
        ["profileId": profileID, "username": "viewer", "displayName": "Home viewer",
         "role": mode == .restricted ? "restricted" : demoted ? "member" : role, "userId": "user_viewer", "sessionId": "session_viewer",
         "isKid": mode == .kid, "maturityMax": NSNull()]
    }

    private func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        #expect(url.host == (mode == .http ? "credentials.local" : "credentials.example.test"))
        var headers = ["Content-Type": "application/json"]
        let payload: [String: Any]
        switch (request.httpMethod, url.path) {
        case ("GET", "/yawf/api/bootstrap"):
            headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/yawf; HttpOnly" + (mode == .http ? "" : "; Secure")
            payload = ["setupRequired": false, "session": identity(profileID: "profile_viewer"), "csrfToken": "fixture-csrf"]
        case ("GET", "/yawf/api/auth/session"):
            let count = lock.withLock { sessionReads += 1; return sessionReads }
            payload = ["session": identity(profileID: mode == .switched && count > 2 ? "profile_other" : "profile_viewer",
                                           demoted: mode == .demoted && count > 2)]
        case ("GET", "/yawf/api/credentials/effective"):
            let row = lock.withLock { () -> [String: Any] in
                reads += 1
                if mode == .foreignProfile { return summary(id: "private_other", scope: "profile", label: "Other", profileID: "profile_other") }
                if mode == .hiddenShared { return summary(id: "personal", scope: "profile", label: "Own", profileID: "profile_viewer") }
                if let current, mode != .unchangedReadback { return current }
                if let updatedShared, mode != .unchangedReadback { return updatedShared }
                if mode == .missing { return ["provider": "torbox"] }
                return summary(id: "shared_server", scope: "server", label: mode == .stale && reads > 1 ? "Different" : "Shared", priority: 7)
            }
            payload = ["credentials": [row]]
        case ("PUT", "/yawf/api/profile/credentials"), ("PUT", "/yawf/api/admin/credentials"):
            #expect(url.scheme == "https")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
            let input = try #require(try JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
            let id = input["id"] as? String
            let label = try #require(input["label"] as? String)
            let target = url.path == "/yawf/api/admin/credentials"
            let priority = try #require(input["priority"] as? Int)
            let info = target
                ? summary(id: id ?? "shared_new", scope: "server", label: label, priority: priority)
                : summary(id: id ?? "private_viewer", scope: "profile", label: label, profileID: "profile_viewer", priority: priority)
            lock.withLock {
                writes.append(.init(method: "PUT", id: id,
                    onlyExpectedKeys: Set(input.keys) == (id == nil ? ["provider", "label", "value", "priority"]
                        : ["id", "provider", "label", "value", "priority"]) && input["provider"] as? String == "torbox",
                    exactValue: input["value"] as? String == Self.disposableValue, targetsShared: target))
                if target { updatedShared = info } else { current = info }
            }
            if mode == .lostReply { throw URLError(.networkConnectionLost) }
            payload = ["credential": info]
        case ("DELETE", "/yawf/api/profile/credentials/private_viewer"):
            #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            lock.withLock {
                writes.append(.init(method: "DELETE", id: url.lastPathComponent, onlyExpectedKeys: true,
                                    exactValue: request.httpBody == nil && request.httpBodyStream == nil))
                current = nil
            }
            payload = ["ok": true]
        default:
            throw URLError(.unsupportedURL)
        }
        let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers))
        return (reply, try JSONSerialization.data(withJSONObject: payload))
    }

    private static func body(_ request: URLRequest) throws -> Data {
        if let bytes = request.httpBody { return bytes }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 512)
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count <= 0 { break }
            result.append(contentsOf: bytes.prefix(count))
        }
        return result
    }
}
