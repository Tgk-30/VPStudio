import Foundation
import Observation

enum YAWFServerRole: String, Decodable, Sendable {
    case owner, admin, member, restricted, unknown

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        try YAWFServerReportPolicy.text(value, maximum: 64)
        self = Self(rawValue: value) ?? .unknown
    }

    var canAdminister: Bool { self == .owner || self == .admin }
    var label: String { self == .unknown ? "Unrecognized role" : rawValue.capitalized }
}

protocol YAWFServerReport: Decodable, Equatable, Sendable {
    func validate() throws
}

enum YAWFServerReportPolicy {
    static let maximumBytes = 2 * 1_024 * 1_024

    static func canCompareMonthlyBudget(reportDays: Int, isHousehold: Bool) -> Bool {
        // Some servers filter household budget totals by the report period.
        // The own-profile endpoint calculates its monthly window separately.
        reportDays == 30 || !isHousehold
    }

    static func text(_ value: String?, maximum: Int = 512, required: Bool = true) throws {
        guard let value else {
            if required { throw YAWFStreamError.invalidResponse }
            return
        }
        guard value.utf8.count <= maximum, !required || !value.trimmingCharacters(in: .whitespaces).isEmpty,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { throw YAWFStreamError.invalidResponse }
    }

    static func date(_ value: String?) -> Date? {
        guard let value, value.utf8.count <= 64 else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func timestamp(_ value: String?, required: Bool = true) throws {
        guard let value else {
            if required { throw YAWFStreamError.invalidResponse }
            return
        }
        try text(value, maximum: 64)
        guard date(value) != nil else { throw YAWFStreamError.invalidResponse }
    }

    static func quantities(_ values: Int64?...) throws {
        guard values.compactMap({ $0 }).allSatisfy({ $0 >= 0 }) else { throw YAWFStreamError.invalidResponse }
    }

    static func unique(_ ids: [String], maximum: Int) throws {
        guard ids.count <= maximum, Set(ids).count == ids.count else { throw YAWFStreamError.invalidResponse }
        for id in ids { try text(id, maximum: 128) }
    }

    static func status(_ value: Int?) throws {
        if let value, !(100...599).contains(value) { throw YAWFStreamError.invalidResponse }
    }

    static func budget(cap: Int64?, usage: Int64?, status: String?) throws {
        try quantities(cap, usage)
        if let status, !["ok", "approaching", "over"].contains(status) { throw YAWFStreamError.invalidResponse }
    }

    static func sum(_ values: [Int64]) throws -> Int64 {
        try values.reduce(0) { total, value in
            let result = total.addingReportingOverflow(value)
            guard !result.overflow else { throw YAWFStreamError.invalidResponse }
            return result.partialValue
        }
    }
}

struct YAWFServerIdentity: YAWFServerReport {
    let username: String
    let displayName: String
    let profileId: String
    let role: YAWFServerRole

    func validate() throws {
        try YAWFServerReportPolicy.text(username, maximum: 128)
        try YAWFServerReportPolicy.text(displayName, maximum: 256)
        try YAWFServerReportPolicy.text(profileId, maximum: 128)
    }
}

struct YAWFServerUsage: YAWFServerReport {
    struct Stream: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let title: String?
        let createdAt: String
        let bytesServed: Int64
        let lastAccessedAt: String?
        let completedAt: String?
        let lastStatus: Int?
    }

    struct Profile: Decodable, Equatable, Sendable, Identifiable {
        let profileId: String
        let username: String
        let displayName: String
        let role: YAWFServerRole
        let totalBytes: Int64
        let streamCount: Int64
        let lastAccessedAt: String?
        let bandwidthCapBytes: Int64?
        let bandwidthUsageBytes: Int64?
        let bandwidthStatus: String?
        var id: String { profileId }
    }

    let days: Int
    let totalBytes: Int64
    let streamCount: Int64
    let lastAccessedAt: String?
    let sessions: [Stream]?
    let profiles: [Profile]?
    let bandwidthCapBytes: Int64?
    let bandwidthUsageBytes: Int64?
    let bandwidthStatus: String?

    func validate() throws {
        guard (1...365).contains(days) else { throw YAWFStreamError.invalidResponse }
        try YAWFServerReportPolicy.quantities(totalBytes, streamCount)
        try YAWFServerReportPolicy.timestamp(lastAccessedAt, required: false)
        try YAWFServerReportPolicy.budget(cap: bandwidthCapBytes, usage: bandwidthUsageBytes, status: bandwidthStatus)
        if let sessions {
            try YAWFServerReportPolicy.unique(sessions.map(\.id), maximum: 50)
            guard streamCount >= sessions.count else { throw YAWFStreamError.invalidResponse }
            for stream in sessions {
                try YAWFServerReportPolicy.text(stream.title, required: false)
                try YAWFServerReportPolicy.quantities(stream.bytesServed)
                try YAWFServerReportPolicy.timestamp(stream.createdAt)
                try YAWFServerReportPolicy.timestamp(stream.lastAccessedAt, required: false)
                try YAWFServerReportPolicy.timestamp(stream.completedAt, required: false)
                try YAWFServerReportPolicy.status(stream.lastStatus)
            }
        }
        if let profiles {
            try YAWFServerReportPolicy.unique(profiles.map(\.id), maximum: 1_000)
            guard try YAWFServerReportPolicy.sum(profiles.map(\.totalBytes)) == totalBytes,
                  try YAWFServerReportPolicy.sum(profiles.map(\.streamCount)) == streamCount else { throw YAWFStreamError.invalidResponse }
            for profile in profiles {
                try YAWFServerReportPolicy.text(profile.username, maximum: 128)
                try YAWFServerReportPolicy.text(profile.displayName, maximum: 256)
                try YAWFServerReportPolicy.quantities(profile.totalBytes, profile.streamCount)
                try YAWFServerReportPolicy.timestamp(profile.lastAccessedAt, required: false)
                try YAWFServerReportPolicy.budget(cap: profile.bandwidthCapBytes, usage: profile.bandwidthUsageBytes, status: profile.bandwidthStatus)
            }
        }
    }
}

struct YAWFServerHealth: YAWFServerReport {
    struct Counts: Decodable, Equatable, Sendable {
        let users, profiles, activeSessions, activeStreamSessions: Int64
        let credentials, activeInvites, auditEvents, recentStreamErrors: Int64
    }
    struct Configuration: Decodable, Equatable, Sendable {
        let cookieSecure: Bool
        let cookieSameSite: String
        let trustProxy, corsConfigured, rawStreamUrlsEnabled, webDistConfigured: Bool
        let sessionTtlSeconds: Int64
    }
    /// The server's release check (`update`) and host updater (`updater`).
    /// Older servers omit them; an unreadable block is dropped, not trusted.
    struct Release: Decodable, Equatable, Sendable {
        let currentVersion: String
        let latestVersion: String?
        let available: Bool
        let state: String
        let checkedAt: String?
    }
    struct Updater: Decodable, Equatable, Sendable {
        let supported: Bool
        let enabled: Bool
        let state: String
        let candidateVersion: String?
        let detail: String
    }
    let ok: Bool
    let serverTime: String
    let setupRequired: Bool
    let counts: Counts
    let config: Configuration
    let warnings: [String]
    let update: Release?
    let updater: Updater?

    private enum CodingKeys: String, CodingKey { case ok, serverTime, setupRequired, counts, config, warnings, update, updater }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        serverTime = try c.decode(String.self, forKey: .serverTime)
        setupRequired = try c.decode(Bool.self, forKey: .setupRequired)
        counts = try c.decode(Counts.self, forKey: .counts)
        config = try c.decode(Configuration.self, forKey: .config)
        warnings = try c.decode([String].self, forKey: .warnings)
        update = (try? c.decodeIfPresent(Release.self, forKey: .update)).flatMap { $0 }
        updater = (try? c.decodeIfPresent(Updater.self, forKey: .updater)).flatMap { $0 }
    }

    static func isVersion(_ value: String?) -> Bool {
        guard let value else { return false }
        let parts = value.split(separator: ".")
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.count <= 6 && $0.allSatisfy(\.isNumber) }
    }

    /// One plain sentence about the server's version, or nil when unknown.
    var versionSummary: String? {
        guard let update, Self.isVersion(update.currentVersion) else { return nil }
        let current = "Server \(update.currentVersion)"
        switch update.state {
        case "available" where update.available && Self.isVersion(update.latestVersion):
            return "\(current) · Version \(update.latestVersion!) is available"
        case "current": return "\(current) · Up to date"
        case "disabled": return "\(current) · Release checks are off on this server"
        default: return "\(current) · Couldn’t check for a newer release"
        }
    }

    /// The host updater's own sentence; the server only sends known wording.
    var updaterSummary: String? {
        guard let updater, updater.supported else { return nil }
        let detail = updater.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty, detail.count <= 200 else { return nil }
        return (updater.enabled ? "Automatic updates on. " : "Automatic updates off. ") + detail
    }

    func validate() throws {
        try YAWFServerReportPolicy.timestamp(serverTime)
        try YAWFServerReportPolicy.quantities(counts.users, counts.profiles, counts.activeSessions, counts.activeStreamSessions,
            counts.credentials, counts.activeInvites, counts.auditEvents, counts.recentStreamErrors, config.sessionTtlSeconds)
        try YAWFServerReportPolicy.text(config.cookieSameSite, maximum: 32)
        guard warnings.count <= 32 else { throw YAWFStreamError.invalidResponse }
        for warning in warnings { try YAWFServerReportPolicy.text(warning, maximum: 1_024) }
    }
}

struct YAWFServerOpenStreams: YAWFServerReport {
    struct Stream: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let displayName: String
        let username: String
        let title: String?
        let contentType: String?
        let createdAt, expiresAt: String
        let bytesServed: Int64
        let lastAccessedAt: String?
        let lastStatus: Int?
        // Raw lastError can contain upstream URLs or credentials; never retain it.
    }
    let streams: [Stream]

    func validate() throws {
        try YAWFServerReportPolicy.unique(streams.map(\.id), maximum: 100)
        for stream in streams {
            try YAWFServerReportPolicy.text(stream.displayName, maximum: 256)
            try YAWFServerReportPolicy.text(stream.username, maximum: 128)
            try YAWFServerReportPolicy.text(stream.title, required: false)
            try YAWFServerReportPolicy.text(stream.contentType, maximum: 128, required: false)
            try YAWFServerReportPolicy.timestamp(stream.createdAt)
            try YAWFServerReportPolicy.timestamp(stream.expiresAt)
            try YAWFServerReportPolicy.timestamp(stream.lastAccessedAt, required: false)
            try YAWFServerReportPolicy.quantities(stream.bytesServed)
            try YAWFServerReportPolicy.status(stream.lastStatus)
        }
    }
}

struct YAWFServerSignIns: YAWFServerReport {
    struct Session: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let userAgent: String?
        let createdAt, expiresAt: String
        let revokedAt: String?
        let current, active: Bool
        // IP hashes and authentication secrets are not part of this report.

        var deviceLabel: String {
            guard let agent = userAgent?.lowercased(), !agent.isEmpty else { return "Unknown device" }
            let device: String?
            if ["visionos", "applevision", "vpstudio", "xros"].contains(where: { agent.contains($0) }) { device = "Apple Vision Pro" }
            else if agent.contains("iphone") { device = "iPhone" }
            else if agent.contains("ipad") { device = "iPad" }
            else if agent.contains("android") { device = "Android" }
            else if agent.contains("windows") { device = "Windows" }
            else if agent.contains("macintosh") || agent.contains("mac os") { device = "Mac" }
            else if agent.contains("linux") { device = "Linux" }
            else { device = nil }
            let browser: String?
            if ["edg/", "edgios/", "edga/"].contains(where: { agent.contains($0) }) { browser = "Edge" }
            else if ["opr/", "opera/"].contains(where: { agent.contains($0) }) { browser = "Opera" }
            else if ["firefox/", "fxios/"].contains(where: { agent.contains($0) }) { browser = "Firefox" }
            else if ["chrome/", "crios/"].contains(where: { agent.contains($0) }) { browser = "Chrome" }
            else if agent.contains("safari/") { browser = "Safari" }
            else { browser = nil }
            if let browser, let device { return "\(browser) on \(device)" }
            return device ?? browser ?? "Unknown device"
        }
    }
    let sessions: [Session]

    func validate() throws {
        try YAWFServerReportPolicy.unique(sessions.map(\.id), maximum: 100)
        guard sessions.filter(\.current).count <= 1 else { throw YAWFStreamError.invalidResponse }
        for session in sessions {
            try YAWFServerReportPolicy.text(session.userAgent, maximum: 1_024, required: false)
            try YAWFServerReportPolicy.timestamp(session.createdAt)
            try YAWFServerReportPolicy.timestamp(session.expiresAt)
            try YAWFServerReportPolicy.timestamp(session.revokedAt, required: false)
        }
    }
}

struct YAWFServerAudit: YAWFServerReport {
    struct Event: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let actorUsername, actorDisplayName: String?
        let action: String
        let targetType: String?
        let createdAt: String
        // Arbitrary metadata/target IDs can include sensitive account details.
    }
    let events: [Event]

    func validate() throws {
        try YAWFServerReportPolicy.unique(events.map(\.id), maximum: 25)
        for event in events {
            try YAWFServerReportPolicy.text(event.actorUsername, maximum: 128, required: false)
            try YAWFServerReportPolicy.text(event.actorDisplayName, maximum: 256, required: false)
            try YAWFServerReportPolicy.text(event.action, maximum: 128)
            try YAWFServerReportPolicy.text(event.targetType, maximum: 128, required: false)
            try YAWFServerReportPolicy.timestamp(event.createdAt)
        }
    }
}

enum YAWFServerReportIssue: Equatable, Sendable {
    case administratorRequired, unsupported, accessDenied, invalidData, unreachable, server(Int)

    var message: String {
        switch self {
        case .administratorRequired: "This report requires an owner or administrator account."
        case .unsupported: "This server does not provide this report. Check the server version with its operator."
        case .accessDenied: "The server denied access to this report. Your other reports remain available."
        case .invalidData: "This report couldn't be read. Try Refresh, or ask the server operator to check its version."
        case .unreachable: "This report could not be loaded. Check the connection and try Refresh."
        case .server(let status): "The server could not provide this report (HTTP \(status)). Try Refresh."
        }
    }
}

enum YAWFServerPanel<Value: Equatable & Sendable>: Equatable, Sendable {
    case available(Value)
    case unavailable(YAWFServerReportIssue)
}

struct YAWFServerOverview: Equatable, Sendable {
    let serverName: String
    let days: Int
    let identity: YAWFServerIdentity
    let usage: YAWFServerPanel<YAWFServerUsage>
    let health: YAWFServerPanel<YAWFServerHealth>
    let openStreams: YAWFServerPanel<YAWFServerOpenStreams>
    let signIns: YAWFServerPanel<YAWFServerSignIns>
    let audit: YAWFServerPanel<YAWFServerAudit>
    let otherSignIns: [YAWFOtherSignIn]
}

enum YAWFServerActivityPresentation {
    static func title(for action: String) -> String {
        let known = ["auth.setup_owner": "Owner account created", "auth.login": "Signed in", "auth.logout": "Signed out",
            "auth.logout_all": "Signed out everywhere", "auth.session.revoke": "Device signed out",
            "profile.create": "Profile created", "profile.update": "Profile updated",
            "profile.disable": "Profile disabled", "invite.create": "Invite created", "invite.revoke": "Invite revoked"]
        return known[action] ?? action.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " · ").capitalized
    }
}

@MainActor @Observable
final class YAWFServerOverviewModel {
    struct SignOutRequest: Identifiable, Equatable {
        let id = UUID()
        let target: YAWFOtherSignIn
    }

    enum SignOutNotice: Equatable {
        case success(String), warning(String)
    }

    private(set) var overview: YAWFServerOverview?
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var signOutRequest: SignOutRequest?
    private(set) var signOutNotice: SignOutNotice?
    @ObservationIgnored private var requestID = UUID()

    func requestSignOut(_ target: YAWFOtherSignIn) {
        guard !isLoading, error == nil, signOutRequest == nil,
              overview?.otherSignIns.contains(target) == true else { return }
        signOutNotice = nil
        signOutRequest = SignOutRequest(target: target)
    }

    func performSignOut(
        _ request: SignOutRequest,
        days: Int,
        signOut: @Sendable (YAWFOtherSignIn) async throws -> YAWFSignOutResult,
        reload: @Sendable (Int) async throws -> YAWFServerOverview
    ) async {
        guard !Task.isCancelled, signOutRequest == request else { return }
        defer { if signOutRequest == request { signOutRequest = nil } }
        let notice: SignOutNotice
        do {
            let result = try await signOut(request.target)
            notice = .success(result == .signedOut
                ? "\(request.target.session.deviceLabel) signed out."
                : "This device was already signed out or expired.")
        } catch is CancellationError {
            return
        } catch {
            notice = .warning((error as? YAWFSignOutError ?? .unconfirmed).localizedDescription)
        }
        guard !Task.isCancelled, signOutRequest == request else { return }
        await refresh(days: days, load: reload)
        guard !Task.isCancelled, signOutRequest == request else { return }
        signOutNotice = notice
    }

    func refresh(days: Int, load: @Sendable (Int) async throws -> YAWFServerOverview) async {
        let id = UUID()
        requestID = id
        isLoading = true
        error = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let value = try await load(days)
            guard !Task.isCancelled, requestID == id else { return }
            overview = value
            updatedAt = Date()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            if Self.requiresSignIn(error) { overview = nil; updatedAt = nil }
            self.error = Self.errorMessage(error)
        }
    }

    func invalidate() {
        requestID = UUID()
        overview = nil
        updatedAt = nil
        error = nil
        isLoading = false
        signOutRequest = nil
        signOutNotice = nil
    }

    static func requiresSignIn(_ error: any Error) -> Bool {
        guard let error = error as? YAWFStreamError else { return false }
        return switch error {
        case .notEnabled, .invalidServerURL, .insecureHTTPRequiresOptIn, .insecureHTTPLocalOnly, .setupRequired,
             .credentialsRequired, .twoFactorCodeRequired, .signInRequired, .invalidTwoFactorCode,
             .invalidResponse: true
        case .server(let status, _): status == 401 || status == 403
        default: false
        }
    }

    static func errorMessage(_ error: any Error) -> String {
        guard let error = error as? YAWFStreamError else { return "Could not load server reports. Try Refresh." }
        switch error {
        case .server(401, _): return "Your YAWF sign-in expired. Refresh or reconnect in YAWF Stream settings."
        case .server(403, _): return "This account no longer has access. Reconnect in YAWF Stream settings."
        case .server(404, _), .server(405, _), .server(501, _): return "This server does not support account reports. Check its version with the operator."
        case .server(let status, _): return "Server reports could not be loaded (HTTP \(status)). Try Refresh."
        case .network: return "Could not reach the saved YAWF server. Check the connection and try Refresh."
        default: return error.localizedDescription
        }
    }
}
