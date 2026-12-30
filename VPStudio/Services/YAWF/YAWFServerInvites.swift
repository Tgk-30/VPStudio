import Foundation

enum YAWFInviteRole: String, Codable, CaseIterable, Sendable, Identifiable {
    case member, restricted, admin

    var id: Self { self }
    var title: String { self == .admin ? "Administrator" : rawValue.capitalized }

    static func available(to role: YAWFServerRole) -> [Self] {
        switch role {
        case .owner: [.member, .restricted, .admin]
        case .admin: [.member, .restricted]
        default: []
        }
    }
}

struct YAWFInviteDraft: Equatable, Sendable {
    var label = ""
    var role: YAWFInviteRole = .member
    var simpleMode = true
    var maxUses = 1
    var expiresDays = 7

    struct Submission: Encodable, Sendable {
        let label: String?
        let role: YAWFInviteRole
        let simpleMode: Bool
        let maxUses: Int
        let expiresInSeconds: Int
    }

    func submission() throws -> Submission {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.utf16.count <= 120, label.rangeOfCharacter(from: .controlCharacters) == nil,
              (1...100).contains(maxUses), (1...30).contains(expiresDays) else {
            throw YAWFInviteError.invalidDraft
        }
        return .init(label: label.isEmpty ? nil : label, role: role, simpleMode: simpleMode,
            maxUses: maxUses, expiresInSeconds: expiresDays * 86_400)
    }
}

struct YAWFServerInvite: Decodable, Equatable, Identifiable, Sendable {
    enum Status: String, Sendable {
        case active = "Active"
        case exhausted = "Fully used"
        case expired = "Expired"
        case revoked = "Revoked"
    }

    let id: String
    let label: String?
    let role: YAWFInviteRole
    let simpleMode: Bool
    let maxUses: Int
    let usedCount: Int
    let createdAt: String
    let expiresAt: String
    let revokedAt: String?
    let active: Bool

    var title: String { label ?? "\(role.title) invite" }
    var status: Status {
        if revokedAt != nil { return .revoked }
        if usedCount >= maxUses { return .exhausted }
        return active ? .active : .expired
    }

    func validate() throws {
        try YAWFServerReportPolicy.text(label, maximum: 480, required: false)
        try YAWFServerReportPolicy.timestamp(createdAt)
        try YAWFServerReportPolicy.timestamp(expiresAt)
        try YAWFServerReportPolicy.timestamp(revokedAt, required: false)
        guard YAWFInvitePolicy.isRouteID(id), (1...100).contains(maxUses), (0...maxUses).contains(usedCount),
              label.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= 120 }) ?? true,
              let started = YAWFServerReportPolicy.date(createdAt), let expiry = YAWFServerReportPolicy.date(expiresAt),
              expiry > started, !active || (revokedAt == nil && usedCount < maxUses) else {
            throw YAWFInviteError.invalidResponse
        }
    }

    /// Uses, expiry status and revocation can change while a dialog is open;
    /// compare the immutable identity before deciding whether to send DELETE.
    func representsSameInvite(as other: Self) -> Bool {
        id == other.id && createdAt == other.createdAt && expiresAt == other.expiresAt
            && label == other.label && role == other.role && maxUses == other.maxUses && simpleMode == other.simpleMode
    }

    func confirms(_ submission: YAWFInviteDraft.Submission) -> Bool {
        guard let start = YAWFServerReportPolicy.date(createdAt), let end = YAWFServerReportPolicy.date(expiresAt) else { return false }
        return label == submission.label && role == submission.role && simpleMode == submission.simpleMode
            && maxUses == submission.maxUses && usedCount == 0 && active
            && abs(end.timeIntervalSince(start) - Double(submission.expiresInSeconds)) < 2
    }
}

enum YAWFInvitePolicy {
    static let maximumListBytes = 256 * 1024

    static func isRouteID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 120 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func shareURL(token: String, base: URL) throws -> URL {
        // YAWF returns 32 random bytes encoded as an unpadded base64url token.
        guard token.utf8.count == 43, isRouteID(token),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let scheme = components.scheme, ["https", "http"].contains(scheme), components.host?.isEmpty == false else {
            throw YAWFInviteError.invalidResponse
        }
        components.queryItems = [URLQueryItem(name: "invite", value: token)]
        guard let url = components.url else { throw YAWFInviteError.invalidResponse }
        return url
    }
}

enum YAWFInviteError: LocalizedError, Equatable, Sendable {
    case administratorRequired, ownerRequired, connectionChanged, inviteChanged, inProgress
    case unsupported, denied, invalidDraft, invalidResponse, unavailable, unconfirmed

    var errorDescription: String? {
        switch self {
        case .administratorRequired: "Server invitations require an owner or administrator sign-in."
        case .ownerRequired: "Only the server owner can create administrator invitations."
        case .connectionChanged: "Your server or sign-in changed. Reload invitations before trying again."
        case .inviteChanged: "That invitation changed. Reload the list before trying again."
        case .inProgress: "Another invitation change is still in progress."
        case .unsupported: "This YAWF Stream version doesn’t provide invitations."
        case .denied: "The server didn’t authorize this action. Check your account in YAWF Stream settings."
        case .invalidDraft: "Use a label of up to 120 characters, 1–100 uses and an expiration of 1–30 days."
        case .invalidResponse: "The server returned an invalid invitation list. Reload to check again."
        case .unavailable: "Couldn’t load invitations. Check your saved server sign-in and try again."
        case .unconfirmed: "Couldn’t confirm the change. Reload the list before repeating it."
        }
    }
}
