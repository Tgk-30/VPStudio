import Foundation

enum YAWFCredentialProvider: String, Decodable, Hashable, Sendable {
    case tmdb, omdb, real_debrid, all_debrid, premiumize, torbox, openai, anthropic, ollama, opensubtitles, trakt

    var title: String {
        switch self {
        case .tmdb: "TMDB"
        case .omdb: "OMDb"
        case .real_debrid: "Real-Debrid"
        case .all_debrid: "AllDebrid"
        case .premiumize: "Premiumize"
        case .torbox: "TorBox"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .ollama: "Ollama"
        case .opensubtitles: "OpenSubtitles"
        case .trakt: "Trakt"
        }
    }
}

struct YAWFCredentialSummary: Decodable, Equatable, Sendable {
    enum Scope: String, Decodable, Sendable { case server, profile }

    let provider: YAWFCredentialProvider
    let scope: Scope?
    let id: String?
    let label: String?
    let profileId: String?
    let priority: Int?
    let isActive: Bool?
    let updatedAt: String?

    func validate(profileID: String) throws {
        guard let scope else {
            guard id == nil, label == nil, profileId == nil, priority == nil, isActive == nil, updatedAt == nil
            else { throw YAWFProfileCredentialError.invalidResponse }
            return
        }
        guard let id, YAWFInvitePolicy.isRouteID(id), let priority, (0...1_000).contains(priority),
              isActive == true, profileId == (scope == .profile ? profileID : nil)
        else { throw YAWFProfileCredentialError.invalidResponse }
        try YAWFServerReportPolicy.text(label, maximum: 480)
        try YAWFServerReportPolicy.text(updatedAt, maximum: 64)
    }
}

struct YAWFProfileCredentials: Sendable {
    struct Payload: Decodable { let credentials: [YAWFCredentialSummary] }

    let serverName: String
    let identity: YAWFServerIdentity
    let authority: YAWFProfileCredentialAuthority
    let usesHTTPS: Bool
    let rows: [YAWFCredentialSummary]

    init(serverName: String, identity: YAWFServerIdentity, authority: YAWFProfileCredentialAuthority,
         usesHTTPS: Bool, payload: Payload) throws {
        try YAWFServerReportPolicy.unique(payload.credentials.map(\.provider.rawValue), maximum: 20)
        try YAWFServerReportPolicy.unique(payload.credentials.compactMap(\.id), maximum: 20)
        for entry in payload.credentials { try entry.validate(profileID: identity.profileId) }
        self.serverName = serverName
        self.identity = identity
        self.authority = authority
        self.usesHTTPS = usesHTTPS
        rows = payload.credentials.sorted { $0.provider.title.localizedStandardCompare($1.provider.title) == .orderedAscending }
    }

    func row(for provider: YAWFCredentialProvider) -> YAWFCredentialSummary? {
        rows.first { $0.provider == provider }
    }

    var canManageShared: Bool { identity.role.canAdminister }
}

enum YAWFProfileCredentialChange: Equatable, Sendable {
    case save(YAWFCredentialSummary, label: String, target: YAWFCredentialSummary.Scope = .profile)
    case remove(YAWFCredentialSummary)

    var row: YAWFCredentialSummary {
        switch self {
        case .save(let row, _, _), .remove(let row): row
        }
    }

    var target: YAWFCredentialSummary.Scope {
        switch self {
        case .save(_, _, let target): target
        case .remove: .profile
        }
    }
}

enum YAWFProfileCredentialError: LocalizedError, Equatable {
    case notConfigured, reconnectRequired, accessDenied, requiresHTTPS, sharedSettingHidden, connectionChanged, staleReview, inProgress,
         invalidDraft, invalidResponse, unsupported, unavailable, unconfirmed

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Save a YAWF Stream connection first."
        case .reconnectRequired: "Sign in again in YAWF Stream settings."
        case .accessDenied: "This viewing profile can’t manage server credential overrides."
        case .requiresHTTPS: "Use an HTTPS connection to change server credentials."
        case .sharedSettingHidden: "This profile’s override hides the shared setting. Switch to a viewing profile without that override before editing the shared credential."
        case .connectionChanged: "The saved server or active viewing profile changed. Reload to check which profile is active."
        case .staleReview: "The credential changed on the server. Reload and review the current entry."
        case .inProgress: "A credential request is already running."
        case .invalidDraft: "Enter a label and a nonempty credential value."
        case .invalidResponse: "The server’s credential status couldn’t be verified."
        case .unsupported: "This server does not accept that credential request."
        case .unavailable: "Couldn’t reach the saved server to check credentials."
        case .unconfirmed: "The server may have applied the change. Reload before trying again."
        }
    }
}
