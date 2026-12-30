import CryptoKit
import Foundation

extension MediaSource.Kind {
    var isCloud: Bool { cloudOrigin != nil }

    var cloudOrigin: String? {
        switch self {
        case .googleDrive: "https://www.googleapis.com"
        case .dropbox: "https://api.dropboxapi.com"
        case .oneDrive: "https://graph.microsoft.com"
        default: nil
        }
    }
}

/// Codable only because SourceAccount is stored as one value in SecretStore.
struct CloudGrant: Codable, Sendable, Equatable {
    let kind: MediaSource.Kind
    let clientID: String
    let identity: String
    let access: String
    let refresh: String
    let expiry: Date

    var account: SourceAccount { SourceAccount(username: "", password: "", cloud: self) }
}

struct CloudAuthorization: Sendable {
    typealias Present = @MainActor @Sendable (URL, String) async throws -> URL

    let kind: MediaSource.Kind
    let clientID: String
    let redirect: String
    let authorization: String
    let token: String
    private let scope: String
    private let options: [String: String]

    init(kind: MediaSource.Kind, clientID: String, bundleID: String = Bundle.main.bundleIdentifier ?? "") throws {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientID = id
        self.kind = kind
        switch kind {
        case .googleDrive:
            let suffix = ".apps.googleusercontent.com"
            guard id.hasSuffix(suffix), !id.contains("_"), SourceSession.validID(String(id.dropLast(suffix.count))) else {
                throw SourceIssue.cloudIdentifier
            }
            redirect = "com.googleusercontent.apps.\(id.dropLast(suffix.count)):/oauth2redirect"
            authorization = "https://accounts.google.com/o/oauth2/v2/auth"
            token = "https://oauth2.googleapis.com/token"
            scope = "https://www.googleapis.com/auth/drive.file"
            options = ["access_type": "offline", "prompt": "consent", "trigger_onepick": "true", "allow_multiple": "true"]
        case .dropbox:
            guard (6...64).contains(id.utf8.count),
                  id.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else {
                throw SourceIssue.cloudIdentifier
            }
            redirect = "db-\(id)://2/token"
            authorization = "https://www.dropbox.com/oauth2/authorize"
            token = "https://api.dropboxapi.com/oauth2/token"
            scope = "files.metadata.read files.content.read"
            options = ["token_access_type": "offline"]
        case .oneDrive:
            guard UUID(uuidString: id) != nil, !bundleID.isEmpty else { throw SourceIssue.cloudIdentifier }
            redirect = "msauth.\(bundleID)://auth"
            authorization = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
            token = "https://login.microsoftonline.com/common/oauth2/v2.0/token"
            scope = "Files.Read offline_access"
            options = ["response_mode": "query"]
        default: throw SourceIssue.cloudIdentifier
        }
    }

    func signIn(using network: CloudTransport, present: Present) async throws -> CloudGrant {
        let state = Self.random()
        let verifier = Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var parameters = options
        parameters["response_type"] = "code"
        parameters["scope"] = scope
        parameters["client_id"] = clientID
        parameters["redirect_uri"] = redirect
        parameters["state"] = state
        parameters["code_challenge_method"] = "S256"
        parameters["code_challenge"] = challenge
        guard let scheme = URL(string: redirect)?.scheme,
              let url = URL(string: authorization + "?" + Self.form(parameters)) else { throw SourceIssue.cloudIdentifier }
        try network.checkPublic(url)
        try Task.checkCancellation()
        let callback = try await present(url, scheme)
        try Task.checkCancellation()
        let code = try authorizationCode(callback, state: state)
        return try await exchange(["grant_type": "authorization_code", "code": code, "code_verifier": verifier,
                                   "redirect_uri": redirect], previous: nil, network: network)
    }

    func refresh(_ previous: CloudGrant, using network: CloudTransport) async throws -> CloudGrant {
        guard previous.kind == kind, previous.clientID == clientID else { throw SourceIssue.authentication }
        return try await exchange(["grant_type": "refresh_token", "refresh_token": previous.refresh],
                                  previous: previous, network: network)
    }

    private func authorizationCode(_ url: URL, state: String) throws -> String {
        guard url.absoluteString.utf8.count <= 64 * 1024,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.fragment == nil,
              let items = parts.queryItems, items.count <= 32 else { throw SourceIssue.authentication }
        parts.query = nil
        guard let expected = URLComponents(string: redirect),
              parts.scheme?.lowercased() == expected.scheme?.lowercased(),
              parts.host == expected.host, parts.percentEncodedPath == expected.percentEncodedPath,
              parts.user == nil, parts.password == nil, parts.port == nil,
              Set(items.map(\.name)).count == items.count else {
            throw SourceIssue.authentication
        }
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard fields["state"] == state, fields["error"] == nil, let code = fields["code"], !code.isEmpty,
              fields["access_token"] == nil, fields["refresh_token"] == nil else { throw SourceIssue.authentication }
        if kind == .googleDrive {
            guard let picked = fields["picked_file_ids"], !picked.isEmpty else { throw SourceIssue.cloudSelection }
        }
        return code
    }

    private struct Tokens: Decodable {
        let access_token: String
        let token_type: String
        let expires_in: Int
        let refresh_token: String?
        let account_id: String?
    }

    private func exchange(_ fields: [String: String], previous: CloudGrant?,
                          network: CloudTransport) async throws -> CloudGrant {
        var body = fields
        body["client_id"] = clientID
        var request = try network.request(token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.form(body).utf8)
        let reply: Tokens
        do {
            let result = try await network.send(request, maximum: 128 * 1024)
            reply = try JSONDecoder().decode(Tokens.self, from: result.data)
        } catch is DecodingError { throw SourceIssue.authentication }
        catch CloudHTTPFailure.expired { throw SourceIssue.authentication }
        catch SourceIssue.invalidResponse { throw SourceIssue.authentication }
        guard let refresh = reply.refresh_token ?? previous?.refresh,
              reply.token_type.lowercased() == "bearer", (1...31_536_000).contains(reply.expires_in),
              [reply.access_token, refresh].allSatisfy({ value in
                  (1...32768).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
              }) else { throw SourceIssue.authentication }
        let identity: String
        if let previous {
            guard reply.account_id == nil || reply.account_id == previous.identity else { throw SourceIssue.authentication }
            identity = previous.identity
        } else if kind == .dropbox {
            guard let id = reply.account_id else { throw SourceIssue.authentication }
            identity = id
        } else {
            struct Owner: Decodable {
                struct User: Decodable { let permissionId: String? }
                let id: String?
                let user: User?
            }
            let endpoint = kind == .oneDrive ? "https://graph.microsoft.com/v1.0/me/drive?$select=id"
                : "https://www.googleapis.com/drive/v3/about?fields=user(permissionId)"
            var ownerRequest = try network.request(endpoint)
            ownerRequest.setValue("Bearer " + reply.access_token, forHTTPHeaderField: "Authorization")
            let result = try await network.send(ownerRequest, maximum: 64 * 1024)
            let owner = try? JSONDecoder().decode(Owner.self, from: result.data)
            guard let id = kind == .oneDrive ? owner?.id : owner?.user?.permissionId else { throw SourceIssue.authentication }
            identity = id
        }
        guard (1...1024).contains(identity.utf8.count) else { throw SourceIssue.authentication }
        return CloudGrant(kind: kind, clientID: clientID, identity: identity, access: reply.access_token, refresh: refresh,
                          expiry: Date().addingTimeInterval(TimeInterval(reply.expires_in)))
    }

    private static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }
}
