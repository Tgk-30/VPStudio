import CryptoKit
import Foundation
import GRDB
import Synchronization
import Testing
@testable import VPStudio

/// Intercept every request, even if a harness header is unexpectedly absent.
/// Keep synthetic credentials in memory, and never emit a callback or request
/// as a test failure value.
private final class CloudProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> CloudReply
    static let handlers = Mutex<[String: Handler]>([:])
    static let key = "X-Cloud-Fixture"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    // URLSession may hand the fixture an InputStream even for a Data body.
    private func normalizedRequest() throws -> URLRequest {
        var copy = request
        guard copy.httpBody == nil, let stream = copy.httpBodyStream else { return copy }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n == 0 { break }
            guard n > 0, data.count + n <= 128 * 1024 else { throw URLError(.cannotDecodeRawData) }
            data.append(buffer, count: n)
        }
        copy.httpBody = data
        return copy
    }

    override func startLoading() {
        do {
            guard let key = request.value(forHTTPHeaderField: Self.key),
                  let handler = Self.handlers.withLock({ $0[key] }), let url = request.url else {
                throw SourceIssue.invalidResponse
            }
            let reply = try handler(normalizedRequest())
            guard let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil,
                                                 headerFields: reply.headers) else { throw SourceIssue.invalidResponse }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        }
    }
    override func stopLoading() {}
}

struct CloudReply {
    var status = 200
    var headers: [String: String] = [:]
    var body = Data()

    static func json(_ object: [String: Any]) throws -> Self {
        Self(body: try JSONSerialization.data(withJSONObject: object))
    }
}

final class CloudFixture: Sendable {
    let network: CloudTransport
    private let key: String

    init(lookup: @escaping PublicNetworkHostResolver.NumericAddressLookup = { _ in ["8.8.8.8"] },
         _ handler: @escaping @Sendable (URLRequest) throws -> CloudReply) {
        let key = UUID().uuidString
        self.key = key
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudProtocol.self]
        config.httpAdditionalHeaders = [CloudProtocol.key: key]
        CloudProtocol.handlers.withLock { $0[key] = handler }
        let state = CloudMode()
        self.state = state
        network = CloudTransport(configuration: config, lookup: lookup, mode: { state.value.withLock { $0 } })
    }

    final class CloudMode: Sendable { let value = Mutex<NetworkMode>(.standard) }
    private let state: CloudMode
    func mode(_ value: NetworkMode) { state.value.withLock { $0 = value } }

    deinit { CloudProtocol.handlers.withLock { $0[key] = nil } }

    static func client(_ kind: MediaSource.Kind) -> String {
        let id = UUID().uuidString.lowercased()
        switch kind {
        case .googleDrive: return id + ".apps.googleusercontent.com"
        case .dropbox: return String(id.replacingOccurrences(of: "-", with: "").prefix(15))
        default: return id
        }
    }

    static func store() async throws -> MediaSourceStore {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return MediaSourceStore(database: db, secrets: TestSecretStore())
    }

    func source(_ kind: MediaSource.Kind, expired: Bool = false) async throws -> CloudSource {
        let db = try await Self.store()
        let source = MediaSource(id: UUID().uuidString, kind: kind, name: kind.rawValue,
                                 address: kind.cloudOrigin, bookmark: nil, requiresAccount: true)
        let grant = CloudGrant(kind: kind, clientID: Self.client(kind), identity: UUID().uuidString,
                               access: UUID().uuidString, refresh: UUID().uuidString,
                               expiry: expired ? .distantPast : .distantFuture)
        try await db.add(source, account: grant.account)
        return CloudSource(source: source, store: db, network: network)
    }

    static func query(_ url: URL?) -> [String: String] {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [:] }
        return (parts.queryItems ?? []).reduce(into: [:]) { $0[$1.name] = $1.value }
    }
}

@Suite("Cloud source authorization and secret lifecycle")
struct CloudAuthorizationTests {
    @Test(arguments: [MediaSource.Kind.googleDrive, .dropbox, .oneDrive])
    func signInUsesPickerOrOwnDriveWithPKCEAndStoresNoGrantInTheSource(_ kind: MediaSource.Kind) async throws {
        let client = CloudFixture.client(kind)
        let code = UUID().uuidString
        let access = UUID().uuidString
        let refresh = UUID().uuidString
        let challenge = Mutex("")
        let fixture = CloudFixture { request in
            guard let url = request.url else { throw SourceIssue.invalidResponse }
            if url.path.hasSuffix("/token") {
                guard request.httpMethod == "POST", let data = request.httpBody,
                      let body = String(data: data, encoding: .utf8), !body.contains("client_secret"),
                      body.contains("client_id=" + client), body.contains("code=" + code),
                      let part = body.split(separator: "&").first(where: { $0.hasPrefix("code_verifier=") }) else {
                    throw SourceIssue.invalidResponse
                }
                let verifier = part.dropFirst("code_verifier=".count)
                let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
                guard verifier.count == 43, hash == challenge.withLock({ $0 }) else { throw SourceIssue.invalidResponse }
                return try .json(["access_token": access, "refresh_token": refresh, "expires_in": 3600,
                                  "token_type": "Bearer", "account_id": UUID().uuidString])
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + access else {
                throw SourceIssue.authentication
            }
            switch url.path {
            case "/drive/v3/about": return try .json(["user": ["permissionId": UUID().uuidString]])
            case "/drive/v3/files": return try .json(["files": []])
            case "/2/files/list_folder": return try .json(["entries": [], "has_more": false, "cursor": UUID().uuidString])
            case "/v1.0/me/drive": return try .json(["id": UUID().uuidString])
            case "/v1.0/me/drive/root/children": return try .json(["value": []])
            default: throw SourceIssue.invalidResponse
            }
        }
        defer { withExtendedLifetime(fixture) {} }
        let store = try await CloudFixture.store()
        let browser = SourceBrowser(store: store, cloudNetwork: fixture.network)
        let saved = try await browser.connectCloud(kind: kind, name: "", clientID: client, replacing: nil) { url, scheme in
            let query = CloudFixture.query(url)
            guard let redirect = query["redirect_uri"], let state = query["state"], state.count == 43,
                  let digest = query["code_challenge"], query["code_challenge_method"] == "S256",
                  query["response_type"] == "code", query["client_id"] == client, query["client_secret"] == nil,
                  redirect.hasPrefix(scheme + ":") else { throw SourceIssue.invalidResponse }
            challenge.withLock { $0 = digest }
            switch kind {
            case .googleDrive:
                guard query["scope"] == "https://www.googleapis.com/auth/drive.file",
                      query["trigger_onepick"] == "true", query["allow_multiple"] == "true",
                      query["prompt"] == "consent" else { throw SourceIssue.invalidResponse }
            case .oneDrive:
                guard query["scope"] == "Files.Read offline_access" else { throw SourceIssue.invalidResponse }
            case .dropbox:
                guard query["scope"] == "files.metadata.read files.content.read", query["token_access_type"] == "offline"
                else { throw SourceIssue.invalidResponse }
            default: throw SourceIssue.invalidResponse
            }
            guard let callback = URL(string: redirect + "?code=" + code + "&state=" + state + "&picked_file_ids=film")
            else { throw SourceIssue.invalidResponse }
            return callback
        }
        let stored = try await store.account(for: saved)?.cloud
        let matched = stored?.access == access && stored?.refresh == refresh && stored?.clientID == client
        #expect(matched)
        let rows = try await store.all()
        let persistence = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        let clean = [access, refresh, code, client].allSatisfy { !persistence.contains($0) }
        #expect(clean && rows.count == 1)
        try await store.forget(saved)
        let removed = try await store.secrets.getSecret(for: saved.secretKey) == nil
        #expect(removed)
        #expect(try await store.all().isEmpty)
    }

    @Test func cancelledOrMismatchedCallbacksNeverExchangeCodes() async throws {
        let hits = Mutex(0)
        let fixture = CloudFixture { _ in hits.withLock { $0 += 1 }; return CloudReply(status: 500) }
        let auth = try CloudAuthorization(kind: .googleDrive, clientID: CloudFixture.client(.googleDrive))
        for attempt in 0...6 {
            do {
                _ = try await auth.signIn(using: fixture.network) { url, _ in
                    let fields = CloudFixture.query(url)
                    guard let state = fields["state"], let redirect = fields["redirect_uri"] else {
                        throw SourceIssue.invalidResponse
                    }
                    if attempt == 0 { throw CancellationError() }
                    let target = attempt == 1 ? redirect + "/other" : redirect
                    let code = UUID().uuidString
                    let value = attempt == 2 ? UUID().uuidString : state
                    var callback = target + "?code=" + code + "&state=" + value
                    if attempt != 3 { callback += "&picked_file_ids=a" }
                    if attempt == 4 { callback += "&state=" + state }
                    if attempt == 5 { callback += "#unexpected" }
                    if attempt == 6 { callback += "&error=access_denied" }
                    guard let result = URL(string: callback) else { throw SourceIssue.invalidResponse }
                    return result
                }
                Issue.record("Unexpected callback accepted")
            } catch is CancellationError { #expect(attempt == 0) }
            catch let issue as SourceIssue { #expect(issue == (attempt == 3 ? .cloudSelection : .authentication)) }
        }
        #expect(hits.withLock { $0 } == 0)
    }

    @Test func simultaneousReadersShareOneRotationAndResetOrForgetCannotResurrectIt() async throws {
        let hits = Mutex(0)
        let fresh = UUID().uuidString
        let fixture = CloudFixture { request in
            guard let body = request.httpBody.map({ String(decoding: $0, as: UTF8.self) }),
                  body.contains("grant_type=refresh_token"), !body.contains("client_secret") else {
                throw SourceIssue.invalidResponse
            }
            hits.withLock { $0 += 1 }
            return try .json(["access_token": UUID().uuidString, "token_type": "bearer",
                              "expires_in": 3_600, "refresh_token": fresh])
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.oneDrive, expired: true)
        let access = CloudAccess.shared
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    let grant = try await access.grant(for: drive.source, store: drive.store, network: drive.network)
                    return grant.refresh == fresh
                }
            }
            for try await matched in group { #expect(matched) }
        }
        #expect(hits.withLock { $0 } == 1)
        guard let saved = try await drive.store.account(for: drive.source)?.cloud else { throw SourceIssue.storage }
        try await drive.store.forget(drive.source)
        await #expect(throws: SourceIssue.authentication) {
            try await access.replace(saved, previous: saved, source: drive.source, store: drive.store)
        }
        let reset = try await fixture.source(.dropbox)
        guard let old = try await reset.store.account(for: reset.source)?.cloud else { throw SourceIssue.storage }
        await reset.store.gate.beginReset(nextGeneration: 1)
        try await reset.store.secrets.deleteAllSecrets()
        await reset.store.gate.finishReset()
        await #expect(throws: SourceIssue.authentication) {
            try await access.replace(old, previous: old, source: reset.source, store: reset.store)
        }
        let absent = try await reset.store.secrets.getSecret(for: reset.source.secretKey) == nil
        #expect(absent)
    }
    @Test func reconnectCannotSwitchAccountsOrClientRegistrations() async throws {
        let fixture = CloudFixture { _ in throw SourceIssue.invalidResponse }
        let drive = try await fixture.source(.oneDrive)
        guard let old = try await drive.store.account(for: drive.source)?.cloud else { throw SourceIssue.storage }
        for changedClient in [false, true] {
            let swapped = CloudGrant(kind: old.kind, clientID: changedClient ? UUID().uuidString : old.clientID,
                                     identity: changedClient ? old.identity : UUID().uuidString,
                                     access: UUID().uuidString, refresh: UUID().uuidString, expiry: .distantFuture)
            await #expect(throws: SourceIssue.cloudAccount) {
                try await CloudAccess.shared.replace(swapped, previous: nil, source: drive.source, store: drive.store)
            }
        }
        let unchanged = try await drive.store.account(for: drive.source)?.cloud == old
        #expect(unchanged)
    }
}
