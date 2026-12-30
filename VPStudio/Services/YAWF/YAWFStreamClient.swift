import CryptoKit
import Foundation

struct YAWFStreamConfiguration: Equatable, Sendable {
    let isEnabled: Bool
    let serverURL: URL
    let username: String?
    let password: String?
    let allowsInsecureHTTP: Bool

    static func load(
        from settingsManager: SettingsManager,
        requiresEnabled: Bool = true
    ) async throws -> YAWFStreamConfiguration {
        let isEnabled = try await settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled)
        if requiresEnabled, !isEnabled {
            throw YAWFStreamError.notEnabled
        }

        let allowsInsecureHTTP = try await settingsManager.getBool(
            key: SettingsKeys.yawfStreamAllowInsecureHTTP
        )
        let rawURL = try await settingsManager.getString(key: SettingsKeys.yawfStreamBaseURL)
        let serverURL = try YAWFStreamURLPolicy.normalizedServerURL(
            rawURL,
            allowsInsecureHTTP: allowsInsecureHTTP
        )
        return YAWFStreamConfiguration(
            isEnabled: isEnabled,
            serverURL: serverURL,
            username: normalizedCredential(
                try await settingsManager.getString(key: SettingsKeys.yawfStreamUsername)
            ),
            password: normalizedCredential(
                try await settingsManager.getString(key: SettingsKeys.yawfStreamPassword)
            ),
            allowsInsecureHTTP: allowsInsecureHTTP
        )
    }

    fileprivate static func normalizedCredential(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// What survives a relaunch: the session cookies the server issued, bound to
/// this server and account, and whether that account signs in with a code.
/// Kept only in the keychain (`yawfStreamSavedSession` is a secret settings
/// key). Without cookies it is a marker: how this account signs in again.
struct YAWFSavedSession: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var description: String { "YAWFSavedSession(redacted)" }
    var debugDescription: String { description }

    struct Cookie: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        var description: String { "Cookie(redacted)" }
        var debugDescription: String { description }

        let name: String
        let value: String
        let expires: Date?
    }

    let server: String
    let username: String
    var cookies: [Cookie]
    var usesSecondFactor: Bool
    /// A sign-in by the app itself was begun and has not succeeded since.
    var mustAsk: Bool

    /// The one state in which the app may send the stored password by itself.
    var allowsSilentSignIn: Bool { !usesSecondFactor && !mustAsk }

    /// Nil for `usesSecondFactor`: not known, so the app asks.
    init?(configuration: YAWFStreamConfiguration, cookies: [Cookie], usesSecondFactor: Bool?) {
        guard let username = configuration.username else { return nil }
        server = configuration.serverURL.absoluteString
        self.username = username.lowercased()
        self.cookies = cookies
        self.usesSecondFactor = usesSecondFactor ?? false
        mustAsk = usesSecondFactor == nil
    }

    func belongs(to configuration: YAWFStreamConfiguration) -> Bool {
        server == configuration.serverURL.absoluteString && username == configuration.username?.lowercased()
    }

    /// The saved session for exactly this server and account, if any. A
    /// keychain that cannot be read is an error, never "no session"; an
    /// unreadable value is no record, and without one the app asks.
    static func load(from settings: SettingsManager, for configuration: YAWFStreamConfiguration) async throws -> Self? {
        let raw: String?
        let ended: Bool
        do {
            raw = try await settings.getString(key: SettingsKeys.yawfStreamSavedSession)
            ended = try await settings.getBool(key: SettingsKeys.yawfStreamSavedSessionEnded)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw YAWFStreamError.savedSessionUnreadable
        }
        guard let raw, var saved = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)),
              saved.belongs(to: configuration) else { return nil }
        if ended { saved.cookies = []; saved.mustAsk = true }
        return saved
    }

    /// Puts `value` in place of whatever was kept. False means that earlier
    /// cookies could not be removed; they are then marked as ended.
    static func replace(with value: Self?, in settings: SettingsManager) async -> Bool {
        do {
            let text = try value.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            try await settings.setSavedYAWFSession(text)
        } catch {
            do { try await settings.setSavedYAWFSession(nil) } catch {
                try? await settings.setBool(key: SettingsKeys.yawfStreamSavedSessionEnded, value: true)
                return false
            }
        }
        if (try? await settings.getBool(key: SettingsKeys.yawfStreamSavedSessionEnded)) != false {
            try? await settings.setBool(key: SettingsKeys.yawfStreamSavedSessionEnded, value: false)
        }
        return true
    }
}

struct YAWFStreamConnectionDraft: Sendable {
    let isEnabled: Bool
    let serverURL: URL?
    let username: String?
    let password: String?
    let allowsInsecureHTTP: Bool
    /// Only when the connection is turned off: the address in the form can't
    /// be used, so the saved one stays as it is.
    var leavesSavedAddress = false

    func configuration() throws -> YAWFStreamConfiguration {
        let url = try YAWFStreamURLPolicy.normalizedServerURL(serverURL?.absoluteString,
            allowsInsecureHTTP: allowsInsecureHTTP)
        guard let username = YAWFStreamConfiguration.normalizedCredential(username),
              let password = YAWFStreamConfiguration.normalizedCredential(password) else {
            throw YAWFStreamError.credentialsRequired
        }
        return .init(isEnabled: isEnabled, serverURL: url, username: username, password: password,
            allowsInsecureHTTP: allowsInsecureHTTP)
    }
}

enum YAWFConnectionUpdateError: LocalizedError, Equatable {
    case saveUnconfirmed

    var errorDescription: String? {
        "Couldn’t confirm the saved connection. Reload Settings before trying again."
    }
}

enum YAWFStreamURLPolicy {
    static func normalizedServerURL(
        _ rawValue: String?,
        allowsInsecureHTTP: Bool
    ) throws -> URL {
        guard let rawValue,
              !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              var components = URLComponents(
                string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
              ),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            throw YAWFStreamError.invalidServerURL
        }

        guard scheme == "https" || allowsInsecureHTTP else {
            throw YAWFStreamError.insecureHTTPRequiresOptIn
        }
        // Whatever the switch says: the password and the session go without
        // encryption only to the viewer's own network.
        guard scheme == "https" || LocalNetworkAddress.allowsPlainHTTP(host) else {
            throw YAWFStreamError.insecureHTTPLocalOnly
        }

        components.scheme = scheme
        components.host = host.lowercased()
        let trimmedPath = components.percentEncodedPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = trimmedPath.isEmpty ? "" : "/\(trimmedPath)"
        guard let normalizedURL = components.url else {
            throw YAWFStreamError.invalidServerURL
        }
        return normalizedURL
    }
}

enum YAWFStreamError: LocalizedError, Equatable {
    case notEnabled
    case invalidServerURL
    case insecureHTTPRequiresOptIn
    case insecureHTTPLocalOnly
    case setupRequired
    case credentialsRequired
    case twoFactorCodeRequired
    /// There is no usable session and the app may not send the password by
    /// itself: the viewer signs in, with a code where the account uses one.
    case signInRequired(needsCode: Bool)
    case savedSessionUnreadable
    case savedSessionNotRemoved
    case invalidTwoFactorCode
    case invalidResponse
    case invalidStreamCapability
    case sourceReconnectRequired
    case subtitleCatalogChanged
    case server(statusCode: Int, message: String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notEnabled:
            return "YAWF Stream is disabled in Settings."
        case .invalidServerURL:
            return "Enter a valid YAWF Stream server URL without credentials, a query, or a fragment."
        case .insecureHTTPRequiresOptIn:
            return "This server uses HTTP. Enable insecure local HTTP only for a server you trust."
        case .insecureHTTPLocalOnly:
            return "This address needs HTTPS. HTTP works only for this device, a private IP address, a name without a dot such as nas, or a name ending in .local."
        case .setupRequired:
            return "Finish creating the owner account in YAWF Stream before connecting VPStudio."
        case .credentialsRequired:
            return "Enter the YAWF Stream username and password."
        case .twoFactorCodeRequired:
            return "Enter the current six-digit YAWF Stream two-factor code."
        case .signInRequired(needsCode: true):
            return "Your session ended. Enter your sign-in code to continue."
        case .signInRequired(needsCode: false):
            return "You’re signed out of YAWF Stream. Sign in from YAWF Stream settings to continue."
        case .savedSessionUnreadable:
            return "Couldn’t read your YAWF Stream sign-in on this device. Unlock the device and try again."
        case .savedSessionNotRemoved:
            return "Couldn’t remove the saved YAWF Stream session from this device. Nothing else was changed. Try again."
        case .invalidTwoFactorCode:
            return "The YAWF Stream two-factor code was rejected."
        case .invalidResponse:
            return "YAWF Stream returned an invalid response."
        case .invalidStreamCapability:
            return "YAWF Stream did not return a valid native-player stream capability."
        case .sourceReconnectRequired:
            return "Your YAWF Stream session ended. Use Sign In & Save in YAWF Stream settings, then confirm your viewing profile before choosing a source."
        case .subtitleCatalogChanged:
            return "The YAWF Stream connection changed. Search again before downloading."
        case .server(_, let message):
            return message
        case .network(let message):
            return message
        }
    }
}

/// A result is issued by a successful catalog request and cannot be retained
/// across account/server changes or used as a direct OpenSubtitles file ID.
struct YAWFSubtitleCatalogEntry: Identifiable, Sendable {
    let subtitle: Subtitle
    fileprivate let fileID: String
    fileprivate let searchIMDbID: String?
    fileprivate let destination: UUID
    fileprivate let catalogScope: String

    var id: String { subtitle.id }
    var playbackLibraryKey: ExternalSubtitleCatalogKey {
        .yawfStream(destination: destination, fileID: fileID, imdbID: searchIMDbID, catalogScope: catalogScope)
    }
}

fileprivate struct YAWFSignInAuthority: Decodable, Equatable, Sendable {
    let userId: String?
    let sessionId: String?

    var isComplete: Bool {
        [userId, sessionId].allSatisfy { id in
            guard let id else { return false }
            return Self.isRouteID(id)
        }
    }

    static func isRouteID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 120 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

struct YAWFAccountCreationAuthority: Equatable, Sendable {
    fileprivate let connection: UUID
    fileprivate let session: YAWFSignInAuthority
}

struct YAWFProfileCredentialAuthority: Equatable, Sendable {
    fileprivate let connection: UUID
    fileprivate let session: YAWFSignInAuthority
}

struct YAWFHistoryAuthority: Equatable, Sendable {
    fileprivate let connection: UUID
    fileprivate let session: YAWFSignInAuthority
    fileprivate let profileID: String
    fileprivate let role: YAWFServerRole

    var permitsProfileNames: Bool { role == .owner || role == .admin || role == .member }
    var permitsViewingLimits: Bool { role == .owner || role == .admin }
}

/// The durable key follows a profile across sign-ins. In-flight selections
/// must additionally belong to the same connection, session and privacy epoch.
struct YAWFGuideViewer: Equatable, Sendable {
    fileprivate let authority: YAWFHistoryAuthority
    let privacy: PlaybackTrackingAuthority
    let storageID: String
}

struct YAWFServerAssistantScope: Sendable {
    fileprivate let authority: YAWFHistoryAuthority
    fileprivate let client: YAWFStreamClient
}

struct YAWFHomeNextEpisode: Equatable, Sendable {
    fileprivate let candidate: YAWFHomeContinueWatching.NextCandidate
    let episode: Episode
    let preview: MediaPreview

    func belongs(to candidate: YAWFHomeContinueWatching.NextCandidate?) -> Bool {
        candidate == self.candidate
    }
}

/// A live series episode admitted by the server. This is not restored
/// from a window archive and does not grant the general online catalog.
struct YAWFPlayingHistoryEpisode: Equatable, Sendable {
    let id = UUID()
    let episode: Episode
    fileprivate let authority: YAWFHistoryAuthority
    fileprivate let privacy: PlaybackTrackingAuthority
    fileprivate let catalog: YAWFDetailResumeCatalog
    fileprivate let title: String
    fileprivate var firstPlayPreview: YAWFWatchlist.Preview?

    var canSaveFirstProgress: Bool { firstPlayPreview != nil }
}

struct YAWFHistoryEpisodeAdvance: Sendable {
    let request: PlayerSessionRequest
    fileprivate let from: YAWFPlayingHistoryEpisode
    fileprivate let origin: YAWFHistoryNextOrigin
    fileprivate let source: TorrentResult
    fileprivate let resumeSelection: YAWFHistoryResumeSources?
    fileprivate var completedPosition: YAWFExactSearchResume? = nil
    fileprivate let start: PlayerResumeChoice

    func replacing(_ active: PlayerSessionRequest) -> PlayerSessionRequest? {
        guard !active.isTransportRedactedRestoration, active.playbackScope == .serverHistory,
              active.playbackScope.admits(active.stream),
              active.playingHistoryEpisode == from, active.episodeId == from.episode.id,
              let next = request.playingHistoryEpisode, next.episode.id != from.episode.id,
              next.authority == from.authority, next.catalog == from.catalog, next.privacy == from.privacy,
              request.playbackScope == .serverHistory, request.playbackScope.admits(request.stream),
              request.episodeId == next.episode.id else { return nil }
        var replacement = request
        replacement.id = active.id
        return replacement
    }
}

fileprivate enum YAWFHistoryNextOrigin: Equatable, Sendable {
    case finished(YAWFExactSearchResume), playing(YAWFPlayingHistoryEpisode)
    case selected(YAWFPlayingHistoryEpisode, Episode)

    var privacy: PlaybackTrackingAuthority {
        switch self {
        case .finished(let completion): completion.privacyAuthority
        case .playing(let current), .selected(let current, _): current.privacy
        }
    }
}

struct YAWFReadyVersions: Equatable, Sendable {
    let choices: [TorrentResult]
    let hiddenByFilters: Int
    var hasUnverifiedCacheHint = false

    var filterMessage: String? {
        guard hiddenByFilters > 0 else { return nil }
        return hiddenByFilters == 1 ? "1 ready version is hidden by your Playback filters."
            : "\(hiddenByFilters) ready versions are hidden by your Playback filters."
    }
}

struct YAWFDetailNextOffer: Equatable, Sendable {
    let episode: Episode
    let versions: YAWFReadyVersions
    fileprivate let origin: YAWFHistoryNextOrigin
    fileprivate var completedPosition: YAWFExactSearchResume? = nil

    var choices: [TorrentResult] { versions.choices }
    var replaysCompletedEpisode: Bool { completedPosition != nil }
}

enum YAWFDetailNextRead: Equatable, Sendable {
    case noReleasedSuccessor
    case alreadyWatched(Episode)
    case unverifiedPosition(Episode)
    case resume(YAWFExactSearchResume)
    case sources(YAWFDetailNextOffer)
}

struct YAWFHistoryResumeSources: Sendable {
    let entry: YAWFViewingHistory.Entry
    let versions: YAWFReadyVersions
    fileprivate let authority: YAWFHistoryAuthority
    fileprivate let media: MediaItem
    fileprivate let episode: Episode?
    fileprivate let progressCheckpoint: YAWFHistoryProgressCheckpoint?
    fileprivate let scopedPrivacy: PlaybackTrackingAuthority?
    fileprivate let detailCatalog: YAWFDetailResumeCatalog?

    var canSaveProgress: Bool { progressCheckpoint != nil }
    var choices: [TorrentResult] { versions.choices }
}

/// Authority to renew the exact ready file of one accepted History playback.
/// It grants neither general online features nor permission to save history.
struct YAWFHistoryPlaybackLink: Sendable {
    fileprivate let authority: YAWFHistoryAuthority
    fileprivate let scopedPrivacy: PlaybackTrackingAuthority?
    fileprivate let original: StreamInfo

    func permits(_ stream: StreamInfo) -> Bool {
        original == stream && original.matchesPlaybackRequest(stream)
            && PlaybackSessionScope.serverHistory.admits(stream)
    }
}

/// A live compare-and-save receipt minted from the exact server row and viewer.
/// The revision is never recovered from SwiftUI window restoration.
struct YAWFHistoryProgressCheckpoint: Equatable, Sendable {
    fileprivate let authority: YAWFHistoryAuthority
    fileprivate let key: YAWFViewingHistory.Entry.Key
    fileprivate let revision: String
}

enum YAWFHistoryResumeError: LocalizedError, Equatable {
    case checkpointChanged, missingEpisodeIdentity, sourceUnavailable, readyRouteUnavailable

    var errorDescription: String? {
        switch self {
        case .checkpointChanged: "This position changed on the server. Refresh history before resuming."
        case .missingEpisodeIdentity: "The server could not verify the title or episode for this position."
        case .sourceUnavailable: "That source is no longer ready. Refresh the ready sources and try again."
        case .readyRouteUnavailable: "This server did not provide ready-only playback. No download was started."
        }
    }
}

enum YAWFHomeHistoryRead: Equatable, Sendable {
    case current(YAWFHomeContinueWatching?)
    case keepReadOnly
    case unavailable
}

/// A target from an authenticated report, not a caller-provided identifier.
struct YAWFOtherSignIn: Identifiable, Equatable, Sendable {
    let session: YAWFServerSignIns.Session
    fileprivate let authority: YAWFSignInAuthority
    fileprivate let connection: UUID
    var id: String { session.id }
}

enum YAWFSignOutResult: Equatable, Sendable {
    case signedOut, alreadyInactive
}

enum YAWFSignOutError: LocalizedError, Equatable {
    case connectionChanged, reportChanged, inProgress, denied, unsupported, unconfirmed

    var errorDescription: String? {
        switch self {
        case .connectionChanged: "Your server or sign-in changed. Refresh Sign-ins before trying again."
        case .reportChanged: "That device is no longer in the same sign-in list. Refresh to see your current devices."
        case .inProgress: "Another device sign-out is still in progress."
        case .denied: "YAWF Stream did not authorize the sign-out. Reconnect in YAWF Stream settings if needed."
        case .unsupported: "This server does not support signing out other devices."
        case .unconfirmed: "Couldn’t confirm sign-out. Check the refreshed list before trying again."
        }
    }
}

struct YAWFInviteAdministration: Sendable {
    let identity: YAWFServerIdentity
    let serverName: String
    let invites: [YAWFServerInvite]
    fileprivate let authority: YAWFSignInAuthority
    fileprivate let connection: UUID
}

struct YAWFCreatedInvite: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let invite: YAWFServerInvite
    let administration: YAWFInviteAdministration
    let shareURL: URL

    var description: String { "YAWFCreatedInvite(link redacted)" }
    var debugDescription: String { description }
}

actor YAWFStreamClient {
    private static let maximumResponseBytes = 16 * 1_024 * 1_024
    private let settingsManager: SettingsManager
    private let session: URLSession
    private let translationSession: URLSession
    nonisolated let experienceFeed = YAWFExperienceFeed()
    private var experienceRevision: UInt64 = 0
    private var translationConsentID = UUID() {
        didSet {
            experienceRevision &+= 1
            experienceFeed.publish(nil)
        }
    }
    private var activeConfiguration: YAWFStreamConfiguration?
    /// The session in use, if any. Ending it, signing in and taking up a kept
    /// one all put a new value here.
    private var held = HeldSession()
    private var csrfToken: String? { held.csrf }
    private var cookiesByName: [String: HTTPCookie] { held.cookies }
    private var usesSecondFactor: Bool? { held.usesSecondFactor }
    /// Saves and removals of the kept session, in the order they were asked
    /// for: a sign-out must not be undone by a save that began before it.
    private var savedSessionWrite: Task<Bool, Never>?
    /// An ended session is still in the keychain. It is not used again.
    private(set) var savedSessionNotRemoved = false
    /// False for the short-lived client that tries out a connection: a refusal
    /// there says nothing about the session kept for the present one.
    private let keepsSavedSession: Bool
    private let beforeSendingChange: (@Sendable (URLRequest) async -> Void)?
    /// The session a 401 ended last, for requests that ran beside it.
    private var endedSession: (generation: UUID, configuration: YAWFStreamConfiguration)?
    private var isSigningOutDevice = false
    private var isMutatingInvites = false
    private var isMutatingServerAccount = false
    private var isMutatingYAWFCredential = false
    private var catalogAuthentication: (generation: UUID, work: Task<Void, any Error>)?
    private var profileTransition: UUID?
    private var isMutatingViewingProfiles = false
    /// Remote sessions this client created, each bound to the sign-in that made it.
    private var phoneRemoteAuthorities: [String: YAWFHistoryAuthority] = [:]
    private var explicitConnectionTest: UUID?
    private var isUpdatingSavedConnection = false
    private var expiredSourceAccounts: Set<SourceAccount> = []
    // A link can be renewed only by the active session that issued it. Keep
    // bounded, ephemeral fingerprints, never the capability token or URL.
    private var issuedPlaybackLinks: [(fingerprint: SHA256.Digest, generation: UUID)] = []

    private struct SourceAccount: Hashable {
        let server: URL
        let username: String?

        init(_ configuration: YAWFStreamConfiguration) {
            server = configuration.serverURL
            username = configuration.username
        }
    }

    private struct SourceConnection {
        let configuration: YAWFStreamConfiguration
        let generation: UUID
        let cookie: String?
    }

    private struct IdentityResponse: Decodable {
        let session: YAWFServerIdentity
        let authority: YAWFSignInAuthority?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            session = try container.decode(YAWFServerIdentity.self, forKey: .session)
            authority = try? container.decode(YAWFSignInAuthority.self, forKey: .session)
        }

        private enum CodingKeys: String, CodingKey { case session }
    }

    private struct ProfileSessionResponse: Decodable {
        struct Rules: Decodable, Equatable {
            let isKid: Bool?
            let maturityMax: String?
        }

        let identity: IdentityResponse
        let rules: Rules
        let profiles: YAWFViewingProfiles.Payload?

        var canEditWatchlist: Bool {
            rules.isKid == false && rules.maturityMax == nil && identity.session.role != .unknown
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            identity = try IdentityResponse(from: decoder)
            rules = try container.decode(Rules.self, forKey: .session)
            profiles = try container.decodeIfPresent(YAWFViewingProfiles.Payload.self, forKey: .profiles)
        }

        private enum CodingKeys: String, CodingKey { case session, profiles }
    }

    /// `beforeSendingChange` is for tests, nil in the app: it stands where a
    /// change that is already written waits for its last look at the settings.
    init(settingsManager: SettingsManager, session: URLSession = YAWFStreamClient.makeSession(),
         beforeSendingChange: (@Sendable (URLRequest) async -> Void)? = nil) {
        self.init(settingsManager: settingsManager, session: session, keepsSavedSession: true,
                  beforeSendingChange: beforeSendingChange)
    }

    private init(settingsManager: SettingsManager, session: URLSession, keepsSavedSession: Bool,
                 beforeSendingChange: (@Sendable (URLRequest) async -> Void)? = nil) {
        self.settingsManager = settingsManager
        self.beforeSendingChange = beforeSendingChange
        self.keepsSavedSession = keepsSavedSession
        self.session = session
        let translationConfiguration = session.configuration
        translationConfiguration.timeoutIntervalForRequest = 120
        translationConfiguration.timeoutIntervalForResource = 600
        translationConfiguration.urlCache = nil
        translationConfiguration.httpCookieStorage = nil
        translationConfiguration.httpShouldSetCookies = false
        self.translationSession = URLSession(configuration: translationConfiguration)
    }

    enum ConnectionSaveIntent: Sendable {
        case settingsOnly
        case signIn(code: String?)
    }

    /// A session and its number. Another session, or none, is another value,
    /// and a value never changes its number, so no change of session can keep
    /// the old one. The number alone decides what a reply may do: one that was
    /// sent under a different number touches neither this session nor the kept
    /// one (`perform`).
    private struct HeldSession {
        let number = UUID()
        private(set) var csrf: String?
        private(set) var cookies: [String: HTTPCookie]
        /// Whether it was opened with a two-factor code, here or in the launch
        /// that saved it. Nil when no sign-in has told.
        private(set) var usesSecondFactor: Bool?

        init(csrf: String? = nil, cookies: [String: HTTPCookie] = [:], usesSecondFactor: Bool? = nil) {
            self.csrf = csrf
            self.cookies = cookies
            self.usesSecondFactor = usesSecondFactor
        }

        // What the server may add to the same session.
        mutating func confirm(csrf: String) { self.csrf = csrf }
        mutating func refresh(_ received: [HTTPCookie]) { for cookie in received { cookies[cookie.name] = cookie } }
        mutating func learn(usesSecondFactor: Bool?) { self.usesSecondFactor = usesSecondFactor }
    }

    private struct VerifiedConnection: Sendable {
        let configuration: YAWFStreamConfiguration
        let csrf: String
        let cookies: [String: HTTPCookie]
        let usesSecondFactor: Bool?
    }

    func saveConnection(_ draft: YAWFStreamConnectionDraft, intent: ConnectionSaveIntent) async throws {
        try Task.checkCancellation()
        guard !isUpdatingSavedConnection, explicitConnectionTest == nil,
              profileTransition == nil, !isMutatingViewingProfiles else {
            throw YAWFCatalogError.connectionChanged
        }
        isUpdatingSavedConnection = true
        defer { isUpdatingSavedConnection = false }

        let verified: VerifiedConnection?
        switch intent {
        case .signIn(let code):
            let configuration = try draft.configuration()
            // A candidate never receives or clears the current profile's
            // cookies. Keep the existing connection usable until commitment.
            let candidate = YAWFStreamClient(settingsManager: settingsManager, session: session, keepsSavedSession: false)
            verified = try await candidate.verifyConnectionDraft(configuration, code: code)
        case .settingsOnly:
            if draft.isEnabled { _ = try draft.configuration() }
            verified = nil
        }
        try Task.checkCancellation()
        guard explicitConnectionTest == nil, profileTransition == nil, !isMutatingViewingProfiles else {
            throw YAWFCatalogError.connectionChanged
        }

        explicitConnectionTest = UUID()
        defer { explicitConnectionTest = nil }
        // Once admitted, let the short local commit finish even if the
        // navigation disappears. The settings mutation permit fences Reset.
        try await Task {
            let retained = verified == nil ? retainedSignIn(for: draft) : nil
            let newSession = verified ?? retained
            if newSession == nil, await !isSavedConnection(draft) {
                // Turned off, or another server or account: the session ends
                // here. A read that is opening it now stops first, or its
                // answer would put the session back while the settings are
                // written. Nothing else changes if it can't be removed.
                let pending = catalogAuthentication?.work
                catalogAuthentication = nil
                pending?.cancel()
                _ = await pending?.result
                guard await forgetSession(for: draft) else { throw YAWFStreamError.savedSessionNotRemoved }
            }
            do {
                try await settingsManager.saveYAWFConnection(draft)
                if let newSession {
                    let saved = try await YAWFStreamConfiguration.load(from: settingsManager, requiresEnabled: false)
                    guard saved == newSession.configuration else { throw YAWFConnectionUpdateError.saveUnconfirmed }
                }
            } catch {
                clearSession()
                throw YAWFConnectionUpdateError.saveUnconfirmed
            }
            // The one in use may have ended while the settings were written:
            // what is held now counts, not what was held before.
            let session = verified ?? (retained == nil ? nil : retainedSignIn(for: draft))
            clearSession()
            if let newSession = session {
                activeConfiguration = newSession.configuration
                held = HeldSession(csrf: newSession.csrf, cookies: newSession.cookies,
                                   usesSecondFactor: newSession.usesSecondFactor)
                if verified != nil { expiredSourceAccounts.remove(SourceAccount(newSession.configuration)) }
                // Keep this session for later launches.
                await saveSession(newSession.configuration)
            }
        }.value
    }

    /// Saving the connection as it is keeps the session, open or not yet used.
    /// So does turning it on: turning it off has removed any session before.
    private func isSavedConnection(_ draft: YAWFStreamConnectionDraft) async -> Bool {
        guard draft.isEnabled, let next = try? draft.configuration(),
              let saved = try? await YAWFStreamConfiguration.load(from: settingsManager, requiresEnabled: false) else {
            return false
        }
        return saved.serverURL == next.serverURL && saved.username == next.username && saved.password == next.password
    }

    private func retainedSignIn(for draft: YAWFStreamConnectionDraft) -> VerifiedConnection? {
        guard draft.isEnabled, let previous = activeConfiguration,
              let next = try? draft.configuration(), let csrfToken, !cookiesByName.isEmpty,
              previous.serverURL == next.serverURL, previous.username == next.username,
              previous.password == next.password, previous.allowsInsecureHTTP == next.allowsInsecureHTTP,
              !expiredSourceAccounts.contains(SourceAccount(previous)) else { return nil }
        return .init(configuration: next, csrf: csrfToken, cookies: cookiesByName, usesSecondFactor: usesSecondFactor)
    }

    private func verifyConnectionDraft(_ configuration: YAWFStreamConfiguration, code: String?) async throws -> VerifiedConnection {
        synchronize(with: configuration)
        try await signIn(configuration: configuration, totpCode: code)
        guard let csrfToken, !cookiesByName.isEmpty else { throw YAWFStreamError.invalidResponse }
        let request = URLRequest(url: apiURL(["api", "auth", "session"], configuration: configuration))
        let bytes = try await perform(request, configuration: configuration, maximumBytes: 64 * 1_024,
            redirectPolicy: .never)
        let identity = try decode(IdentityResponse.self, from: bytes)
        try identity.session.validate()
        guard let username = configuration.username,
              identity.session.username.caseInsensitiveCompare(username) == .orderedSame else {
            throw YAWFStreamError.invalidResponse
        }
        return .init(configuration: configuration, csrf: csrfToken, cookies: cookiesByName,
                     usesSecondFactor: usesSecondFactor)
    }

    func testConnection(totpCode: String? = nil) async throws {
        let configuration = try await YAWFStreamConfiguration.load(
            from: settingsManager,
            requiresEnabled: false
        )
        try Task.checkCancellation()
        guard !isUpdatingSavedConnection, explicitConnectionTest == nil, profileTransition == nil, !isMutatingViewingProfiles else {
            throw YAWFCatalogError.connectionChanged
        }
        clearSession()
        synchronize(with: configuration)
        let generation = translationConsentID
        explicitConnectionTest = generation
        defer { explicitConnectionTest = nil }
        do {
            try await signIn(configuration: configuration, totpCode: totpCode, permittedConnectionTest: generation)
            let saved = try await YAWFStreamConfiguration.load(from: settingsManager, requiresEnabled: false)
            try Task.checkCancellation()
            guard saved == configuration, activeConfiguration == configuration, translationConsentID == generation else {
                throw YAWFCatalogError.connectionChanged
            }
            expiredSourceAccounts.remove(SourceAccount(configuration))
        } catch {
            if translationConsentID == generation { clearSession() }
            throw error
        }
    }

    func clearSession() {
        catalogAuthentication?.work.cancel()
        catalogAuthentication = nil
        translationConsentID = UUID()
        activeConfiguration = nil
        held = HeldSession()
        endedSession = nil
    }

    struct SignInNeed: Equatable, Sendable {
        /// False while the next read may still sign in by itself.
        let mustAsk: Bool
        let needsCode: Bool
        /// The keychain refused to remove an ended session.
        let sessionNotRemoved: Bool
    }

    func signInNeed() async -> SignInNeed {
        var saved: YAWFSavedSession?
        if let configuration = try? await YAWFStreamConfiguration.load(from: settingsManager) {
            await settleSavedSession()
            saved = try? await YAWFSavedSession.load(from: settingsManager, for: configuration)
        }
        return .init(mustAsk: savedSessionNotRemoved || saved?.allowsSilentSignIn != true,
                     needsCode: saved?.usesSecondFactor == true, sessionNotRemoved: savedSessionNotRemoved)
    }

    /// The viewer pressed Sign In on a page that found no usable session.
    /// Signs the saved account in with the saved password and the code just
    /// entered, if any, and keeps the new session for later launches.
    func signInAgain(code: String?) async throws {
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        guard !isUpdatingSavedConnection, explicitConnectionTest == nil, profileTransition == nil,
              !isMutatingViewingProfiles else { throw YAWFCatalogError.connectionChanged }
        synchronize(with: configuration)
        guard csrfToken == nil else { return }
        // No read may look for a session beside this sign-in: it would find
        // none and clear the cookies this sign-in has just received.
        let signingIn = UUID()
        explicitConnectionTest = signingIn
        defer { explicitConnectionTest = nil }
        let pending = catalogAuthentication?.work
        catalogAuthentication = nil
        pending?.cancel()
        _ = await pending?.result
        try Task.checkCancellation()
        guard activeConfiguration == configuration else { throw YAWFCatalogError.connectionChanged }
        guard csrfToken == nil else { return }
        held = HeldSession()
        do {
            try await signIn(configuration: configuration, totpCode: code, permittedConnectionTest: signingIn)
        } catch YAWFStreamError.twoFactorCodeRequired {
            await forgetSession(of: configuration, usesSecondFactor: true)
            throw YAWFStreamError.twoFactorCodeRequired
        }
        guard activeConfiguration == configuration, csrfToken != nil, !cookiesByName.isEmpty else {
            throw YAWFCatalogError.connectionChanged
        }
        expiredSourceAccounts.remove(SourceAccount(configuration))
        await saveSession(configuration)
    }

    @discardableResult
    private func keep(_ value: YAWFSavedSession?) async -> Bool {
        await keep { value }
    }

    /// `record` runs in turn, after every earlier save and removal.
    @discardableResult
    private func keep(_ record: @escaping @Sendable () async -> YAWFSavedSession?) async -> Bool {
        let previous = savedSessionWrite
        let write = Task {
            _ = await previous?.value
            let replaced = await YAWFSavedSession.replace(with: record(), in: settingsManager)
            savedSessionNotRemoved = !replaced
            return replaced
        }
        savedSessionWrite = write
        return await write.value
    }

    /// Removes the kept cookies and leaves the marker, so a later launch knows
    /// what to ask for. False if the keychain refused.
    @discardableResult
    private func forgetSession(of configuration: YAWFStreamConfiguration, usesSecondFactor: Bool?) async -> Bool {
        await keep(YAWFSavedSession(configuration: configuration, cookies: [], usesSecondFactor: usesSecondFactor))
    }

    /// For a connection saved without signing in. The marker stays, but only
    /// for the account it was made for.
    private func forgetSession(for draft: YAWFStreamConnectionDraft) async -> Bool {
        guard let next = try? draft.configuration() else { return await keep(nil) }
        await settleSavedSession()
        guard var saved = try? await YAWFSavedSession.load(from: settingsManager, for: next) else { return await keep(nil) }
        saved.cookies = []
        return await keep(saved)
    }

    /// What a 401 to a request means. Only `perform` acts on it.
    private enum UnauthorizedMeaning {
        case sessionEnded
        /// The same, for a page that keeps the server it chose: after the
        /// viewer signs in again, its next request needs no new choice.
        case sessionEndedKeepingDestination
        /// The answer is about a password or code in this request, not about
        /// the session: a refused sign-in, and turning two-factor off on
        /// servers that answer a wrong password there with 401.
        case credentialRefused
    }

    /// The session is over, here and in the keychain. The record that stays
    /// says "ask": the next sign-in is the viewer's. Called by `perform` only,
    /// so that no request can forget it.
    private func endSession(of configuration: YAWFStreamConfiguration, keepingDestination: Bool) async {
        let usedSecondFactor = usesSecondFactor
        if keepingDestination {
            held = HeldSession()
        } else {
            let generation = translationConsentID
            clearSession()
            endedSession = (generation, configuration)
        }
        expiredSourceAccounts.insert(SourceAccount(configuration))
        guard keepsSavedSession else { return }
        await keep { [settingsManager] in
            let saved = try? await YAWFSavedSession.load(from: settingsManager, for: configuration)
            var record = YAWFSavedSession(configuration: configuration, cookies: [],
                                          usesSecondFactor: usedSecondFactor ?? saved?.usesSecondFactor)
            record?.mustAsk = true
            return record
        }
    }

    /// For a request that was under way, or about to start, when another one
    /// found the session ended: the same answer, not a silent cancellation.
    private func supersededError(_ configuration: YAWFStreamConfiguration, generation: UUID?) -> any Error {
        guard let endedSession, endedSession.configuration == configuration,
              generation == endedSession.generation || generation == nil && activeConfiguration == nil else {
            return CancellationError()
        }
        return YAWFStreamError.server(statusCode: 401, message: "Your YAWF Stream session ended. Sign in again to continue.")
    }

    /// Waits until every save and removal asked for so far is done.
    private func settleSavedSession() async {
        while let write = savedSessionWrite {
            _ = await write.value
            if write == savedSessionWrite { return }
        }
    }

    /// Keeps the current session for this account (keychain), unless the
    /// connection changed meanwhile. Expired cookies are not kept.
    private func saveSession(_ configuration: YAWFStreamConfiguration) async {
        guard activeConfiguration == configuration, csrfToken != nil else { return }
        let now = Date()
        let cookies = cookiesByName.values.filter { $0.expiresDate.map { $0 > now } ?? true }
            .sorted { $0.name < $1.name }
            .map { YAWFSavedSession.Cookie(name: $0.name, value: $0.value, expires: $0.expiresDate) }
        guard !cookies.isEmpty,
              let saved = YAWFSavedSession(configuration: configuration, cookies: cookies, usesSecondFactor: usesSecondFactor)
        else { return }
        await keep(saved)
    }

    private func keptCookies(_ saved: YAWFSavedSession, for configuration: YAWFStreamConfiguration) -> [String: HTTPCookie] {
        guard let host = configuration.serverURL.host else { return [:] }
        let now = Date()
        var kept: [String: HTTPCookie] = [:]
        for cookie in saved.cookies where cookie.expires.map({ $0 > now }) ?? true {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: cookie.name, .value: cookie.value,
                                                            .domain: host, .path: "/"]
            if let expires = cookie.expires { properties[.expires] = expires }
            if configuration.serverURL.scheme == "https" { properties[.secure] = "TRUE" }
            if let cookie = HTTPCookie(properties: properties) { kept[cookie.name] = cookie }
        }
        return kept
    }

    func catalogAccess() async throws -> YAWFCatalogAccess {
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        synchronize(with: configuration)
        return YAWFCatalogAccess(client: self, generation: translationConsentID)
    }

    func serverAssistantScope(using access: YAWFCatalogAccess) async throws -> YAWFServerAssistantScope {
        guard access.client === self, profileTransition == nil else { throw YAWFCatalogError.connectionChanged }
        let session: ProfileSessionResponse = try await access.read(.catalogIdentity)
        try session.identity.session.validate()
        guard let identity = session.identity.authority, identity.isComplete else { throw YAWFCatalogError.accessDenied }
        let authority = YAWFHistoryAuthority(connection: access.generation, session: identity,
            profileID: session.identity.session.profileId, role: session.identity.session.role)
        try checkAssistantProfile(session, authority: authority)
        _ = try await historyResumeTransport(authority)
        guard profileTransition == nil else { throw YAWFCatalogError.connectionChanged }
        return .init(authority: authority, client: self)
    }

    func verifyServerAssistantScope(_ scope: YAWFServerAssistantScope) async throws {
        _ = try await serverAssistantTransport(scope)
    }

    func serverAssistantRecommendations(_ prompt: String, scope: YAWFServerAssistantScope) async throws -> [SearchAssistantSuggestion] {
        struct Body: Encodable {
            let prompt: String
            let count: Int
        }
        struct Reply: Decodable {
            let recommendations: [SearchAssistantSuggestion]
        }
        guard let prompt = SearchAssistantPromptPolicy.validPrompt(prompt) else { throw YAWFStreamError.invalidResponse }
        let transport = try await serverAssistantTransport(scope)
        try Task.checkCancellation()
        var request = URLRequest(url: apiURL(["api", "ai", "recommend"], configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(Body(prompt: prompt, count: SearchAssistantCatalog.maximumPicks))
        // A failed request must not be replayed under a fresh account.
        let data = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
        try await confirmAssistantProfile(transport)
        let rows = try decode(Reply.self, from: data).recommendations
        guard rows.count <= SearchAssistantCatalog.maximumPicks else { throw YAWFStreamError.invalidResponse }
        return rows
    }

    private func serverAssistantTransport(_ scope: YAWFServerAssistantScope) async throws -> HistoryResumeTransport {
        guard scope.client === self, profileTransition == nil else { throw YAWFCatalogError.connectionChanged }
        let transport = try await historyResumeTransport(scope.authority)
        try await confirmAssistantProfile(transport)
        return transport
    }

    private func confirmAssistantProfile(_ transport: HistoryResumeTransport) async throws {
        let data = try await historyResumeRead(["api", "auth", "session"], transport: transport)
        let response = try decode(ProfileSessionResponse.self, from: data)
        try response.identity.session.validate()
        try checkAssistantProfile(response, authority: transport.authority)
        guard profileTransition == nil else { throw YAWFCatalogError.connectionChanged }
    }

    private func checkAssistantProfile(_ response: ProfileSessionResponse, authority: YAWFHistoryAuthority) throws {
        guard response.identity.authority == authority.session, response.identity.session.profileId == authority.profileID,
              response.identity.session.role == authority.role else { throw YAWFCatalogError.connectionChanged }
        guard authority.permitsProfileNames, response.rules.isKid == false,
              response.rules.maturityMax == nil else { throw YAWFCatalogError.accessDenied }
    }

    func viewingHistory() async throws -> YAWFViewingHistory {
        try await viewingHistory(catalogAccess: catalogAccess())
    }

    func homeContinueWatching(catalogAccess access: YAWFCatalogAccess,
                             audience: YAWFDiscoveryAudience) async throws -> YAWFHomeContinueWatching? {
        guard access.client === self else { throw YAWFCatalogError.connectionChanged }
        guard let privacy = try await settingsManager.playbackTrackingAuthority() else { return nil }
        let history = try await viewingHistory(catalogAccess: access)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return nil }
        try Task.checkCancellation()
        return .init(history: history, privacyAuthority: privacy, audience: audience)
    }

    func refreshHomeContinueWatching(catalogAccess access: YAWFCatalogAccess, audience: YAWFDiscoveryAudience,
                                     previous: YAWFExactSearchResume?) async throws -> YAWFHomeHistoryRead {
        do {
            return .current(try await homeContinueWatching(catalogAccess: access, audience: audience))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard access.client === self, let previous, previous.authority.connection == access.generation,
                  let failure = error as? YAWFStreamError else { return .unavailable }
            switch failure {
            case .network:
                break
            case let .server(status, _) where status == 408 || status == 429 || (500...599).contains(status):
                break
            default:
                return .unavailable
            }
            // A failed history read doesn't confirm which viewer is signed in.
            // Keep old positions visible only if the same authority still owns them.
            do {
                guard try await settingsManager.playbackTrackingAuthority() == previous.privacyAuthority
                else { return .unavailable }
                let transport = try await historyResumeTransport(previous.authority)
                _ = try await checkHistoryResumeIdentity(transport)
                guard try await settingsManager.playbackTrackingAuthority() == previous.privacyAuthority
                else { return .unavailable }
                try Task.checkCancellation()
                return .keepReadOnly
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return .unavailable
            }
        }
    }

    func homeNextEpisode(after candidate: YAWFHomeContinueWatching.NextCandidate,
                         today: ReleaseCalendarDay = .today()) async throws -> YAWFHomeNextEpisode? {
        guard let episode = try await nextSearchEpisode(after: candidate.completion, target: candidate.target, today: today),
              let preview = candidate.destination(for: episode),
              try await canOfferUnstartedHomeEpisode(episode, after: candidate) else { return nil }
        return .init(candidate: candidate, episode: episode, preview: preview)
    }

    func canOpenHomeNextEpisode(_ next: YAWFHomeNextEpisode, catalogAccess access: YAWFCatalogAccess,
                                audience: YAWFDiscoveryAudience) async throws -> Bool {
        guard audience == .full,
              let refreshed = try await homeContinueWatching(catalogAccess: access, audience: audience),
              refreshed.nextCandidate == next.candidate,
              next.candidate.destination(for: next.episode) == next.preview else { return false }
        return try await canOfferUnstartedHomeEpisode(next.episode, after: next.candidate)
    }

    private func canOfferUnstartedHomeEpisode(_ episode: Episode, after candidate: YAWFHomeContinueWatching.NextCandidate)
        async throws -> Bool {
        let completion = candidate.completion
        guard try await settingsManager.playbackTrackingAuthority() == completion.privacyAuthority else { return false }
        let transport = try await historyResumeTransport(completion.authority)
        let first = YAWFViewingHistory.Entry.Key(media: candidate.target.desktopKey.media, episode: episode.id)
        let second = YAWFViewingHistory.Entry.Key(media: candidate.target.key.media, episode: episode.id)
        // The global Home ledger is bounded. A played successor may be
        // outside it; don't call it Next just because it is not in that list.
        async let desktopPlayed = hasPlayedHomeEpisode(first, tmdbID: candidate.target.tmdbID, transport: transport)
        async let typedPlayed = hasPlayedHomeEpisode(second, tmdbID: candidate.target.tmdbID, transport: transport)
        let played = try await (desktopPlayed, typedPlayed)
        guard !played.0, !played.1 else { return false }
        // The same profile can become movies-only while the card is visible.
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        try Task.checkCancellation()
        return try await settingsManager.playbackTrackingAuthority() == completion.privacyAuthority
    }

    private func hasPlayedHomeEpisode(_ key: YAWFViewingHistory.Entry.Key, tmdbID: Int,
                                      transport: HistoryResumeTransport) async throws -> Bool {
        let replies = try await historyEpisodeReplies(for: key, tmdbID: tmdbID, transport: transport)
        for (requested, bytes) in replies {
            let response = try decode(ExactHistoryResponse.self, from: bytes)
            guard let item = response.item else { continue }
            guard let entry = try YAWFViewingHistory.validatedEntries([item], limit: 1).first,
                  entry.id == requested, entry.type == .series else { throw YAWFStreamError.invalidResponse }
            if entry.completed || entry.position > 0 { return true }
        }
        return false
    }

    private func viewingHistory(catalogAccess access: YAWFCatalogAccess) async throws -> YAWFViewingHistory {
        let before: IdentityResponse = try await access.read(.catalogIdentity)
        try before.session.validate()
        guard let authority = before.authority, authority.isComplete else {
            throw YAWFStreamError.invalidResponse
        }
        let history: YAWFViewingHistory.Payload = try await access.read(.viewingHistory)
        let after: IdentityResponse = try await access.read(.catalogIdentity)
        try after.session.validate()
        guard after.authority == authority, before.session.profileId == after.session.profileId,
              before.session.role == after.session.role else { throw YAWFCatalogError.connectionChanged }
        return try YAWFViewingHistory(identity: after.session,
            authority: YAWFHistoryAuthority(connection: access.generation, session: authority,
                                             profileID: after.session.profileId, role: after.session.role),
            payload: history)
    }

    func exactSearchResume(_ target: YAWFExactSearchResumeTarget,
                           catalogAccess access: YAWFCatalogAccess) async throws -> YAWFExactSearchResume? {
        guard access.client === self else { throw YAWFCatalogError.connectionChanged }
        guard let privacy = try await settingsManager.playbackTrackingAuthority() else { return nil }
        let before: IdentityResponse = try await access.read(.catalogIdentity)
        try before.session.validate()
        guard let scope = before.authority, scope.isComplete else { throw YAWFStreamError.invalidResponse }
        let authority = YAWFHistoryAuthority(connection: access.generation, session: scope,
                                             profileID: before.session.profileId, role: before.session.role)
        let transport = try await historyResumeTransport(authority)
        return try await readExactResume(target, transport: transport, privacy: privacy)
    }

    func guideViewer(for access: YAWFCatalogAccess) async throws -> YAWFGuideViewer? {
        guard profileTransition == nil, let privacy = try await settingsManager.playbackTrackingAuthority() else { return nil }
        let (transport, session) = try await watchlistTransport(matching: access)
        let authority = transport.authority
        guard session.canEditWatchlist, let user = authority.session.userId,
              try await settingsManager.playbackTrackingAuthority() == privacy, profileTransition == nil,
              translationConsentID == access.generation else { return nil }
        let key = ExternalSubtitleCatalogKey.digest([
            "series-guide", transport.configuration.serverURL.absoluteString, user, authority.profileID
        ])
        return YAWFGuideViewer(authority: authority, privacy: privacy, storageID: key)
    }

    func serverTitleResume(_ selected: MediaPreview, catalogAccess: YAWFCatalogAccess? = nil,
                           rechecking selection: YAWFExactSearchResume? = nil) async throws -> YAWFDetailResumeRead {
        guard let privacy = try await settingsManager.playbackTrackingAuthority() else { return .hidden }
        let (transport, before) = try await watchlistTransport(matching: catalogAccess)
        if let selection {
            guard selection.authority == transport.authority else { throw YAWFCatalogError.connectionChanged }
            guard selection.privacyAuthority == privacy else { return .hidden }
        }
        guard before.canEditWatchlist else { return .restricted }
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return .hidden }
        let verified = try await verifyWatchlistTitle(selected, transport: transport)
        guard let catalog = YAWFDetailResumeCatalog(verified: verified) else {
            throw YAWFWatchlistError.unsupportedTitle
        }
        let result = try await readExactResume(.init(verified: catalog), transport: transport, privacy: privacy)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return .hidden }
        try Task.checkCancellation()
        guard let result else { return .none }
        if result.entry.completed { return catalog.type == .movie ? .watchedMovie : .watchedEpisode(result) }
        return result.entry.canChooseResumeSource ? .saved(result) : .none
    }

    // A raw Mac title can have both s2e3 and 42-s2e3. Fetch the pair
    // together on the pinned session; the response must match its own GET.
    private func historyEpisodeReplies(for key: YAWFViewingHistory.Entry.Key, tmdbID: Int,
                                       excluding current: YAWFViewingHistory.Entry.Key? = nil,
                                       transport: HistoryResumeTransport) async throws -> [(YAWFViewingHistory.Entry.Key, Data)] {
        let keys = [key, key.desktopVariant(tmdbID: tmdbID)].compactMap { $0 }.filter { $0 != current }
        guard let first = keys.first else { return [] }
        let path = ["api", "history", first.media]
        async let primary = historyResumeRead(path, query: historyEpisodeQuery(for: first) ?? [], transport: transport)
        guard keys.count == 2 else { return [(first, try await primary)] }
        let other = keys[1]
        let sibling = try await historyResumeRead(path, query: historyEpisodeQuery(for: other) ?? [], transport: transport)
        return [(first, try await primary), (other, sibling)]
    }

    private func readExactResume(_ target: YAWFExactSearchResumeTarget, transport: HistoryResumeTransport,
                                 privacy: PlaybackTrackingAuthority, recheckingQueue: Bool = false) async throws -> YAWFExactSearchResume? {
        // The desktop saves the search preview's raw TMDB ID. Native
        // rows can use the type-scoped catalog ID. Details can additionally
        // prove an IMDb alias from the live catalog. Never scan recent history.
        var replies: [(YAWFViewingHistory.Entry.Key, Data)] = []
        for key in target.lookupKeys {
            guard try await settingsManager.playbackTrackingAuthority() == privacy else { return nil }
            if target.selectsLastPlayedEpisode {
                let bytes = try await historyResumeRead(["api", "history", key.media, "entries"], transport: transport)
                replies.append((key, bytes))
            } else {
                replies += try await historyEpisodeReplies(for: key, tmdbID: target.tmdbID, transport: transport)
            }
        }
        // Verify the owner before interpreting even a malformed ledger. A
        // legacy session without profile rules can still offer real progress.
        let followsQueue = target.selectsLastPlayedEpisode && target.detailCatalog == nil
        let allowsQueue: Bool
        if followsQueue {
            allowsQueue = try await checkedHistoryProfile(transport).canEditWatchlist
            if recheckingQueue && !allowsQueue { throw YAWFCatalogError.accessDenied }
        } else {
            _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: target.detailCatalog != nil)
            allowsQueue = false
        }
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return nil }
        try Task.checkCancellation()
        var entries: [YAWFViewingHistory.Entry] = []
        for (key, bytes) in replies {
            if target.selectsLastPlayedEpisode {
                let ledger = try decode(YAWFViewingHistory.Payload.self, from: bytes)
                let validated = try YAWFViewingHistory.validatedEntries(ledger.items,
                    limit: YAWFViewingHistory.perTitleLimit)
                guard validated.allSatisfy({ $0.id.media == key.media }) else { throw YAWFStreamError.invalidResponse }
                entries.append(contentsOf: validated)
                continue
            }
            let exact = try decode(ExactHistoryResponse.self, from: bytes)
            guard let item = exact.item else { continue }
            guard let entry = try YAWFViewingHistory.validatedEntries([item], limit: 1).first,
                  entry.id == key else { throw YAWFStreamError.invalidResponse }
            // Numeric movie/series IDs can overlap in the raw desktop key.
            // Missing or different type is not evidence of the requested film.
            if key == target.desktopKey, target.type == .movie, entry.type != .movie { continue }
            guard entry.type == target.type else { throw YAWFStreamError.invalidResponse }
            entries.append(entry)
        }
        // A series-title search and Home use the same two ledgers. An exact
        // episode query and Details' Last Watched must never follow the queue.
        guard let latest = target.latestPosition(in: entries, includeCompleted: target.detailCatalog != nil,
                                                 includeQueued: followsQueue),
              !latest.queuedNext || allowsQueue else { return nil }
        return .init(entry: latest, authority: transport.authority, privacyAuthority: privacy, detailCatalog: target.detailCatalog)
    }

    /// A Mac queue names the target itself, not its predecessor. Verify that
    /// exact episode on demand and recheck both forms of history after the
    /// guide read. This grants navigation, never a stream or a saved position.
    func canOpenQueuedHomeEpisode(_ selection: YAWFExactSearchResume,
                                  today: ReleaseCalendarDay = .today()) async throws -> Bool {
        try await verifiedQueuedEpisode(selection, today: today, recheckHistory: true) != nil
    }

    private func verifiedQueuedEpisode(_ selection: YAWFExactSearchResume, today: ReleaseCalendarDay,
                                       recheckHistory: Bool) async throws -> Episode? {
        let entry = selection.entry
        guard entry.queuedNext, let target = YAWFExactSearchResumeTarget(homeSeries: entry),
              let coordinate = target.verifiedCoordinate(for: entry),
              let episodeID = entry.guideEpisodeID(tmdbID: target.tmdbID),
              try await settingsManager.playbackTrackingAuthority() == selection.privacyAuthority else { return nil }
        let transport = try await historyResumeTransport(selection.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        let guide = try await historyGuideEpisodes(tmdb: target.tmdbID, imdb: nil, season: coordinate.season,
                                                   transport: transport, privacy: selection.privacyAuthority)
        let matches = guide.filter { $0.id == episodeID }
        guard matches.count == 1, let episode = matches.first, episode.mediaId == target.desktopKey.media,
              episode.seasonNumber == coordinate.season, episode.episodeNumber == coordinate.episode,
              let release = episode.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)), release <= today else {
            throw YAWFHistoryResumeError.missingEpisodeIdentity
        }
        if recheckHistory {
            guard try await readExactResume(target, transport: transport, privacy: selection.privacyAuthority,
                                            recheckingQueue: true) == selection else { return nil }
        } else {
            _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
            guard try await settingsManager.playbackTrackingAuthority() == selection.privacyAuthority else { return nil }
            try Task.checkCancellation()
        }
        return episode
    }

    func canOpenQueuedSearchEpisode(_ selection: YAWFExactSearchResume, episode: Episode,
                                    today: ReleaseCalendarDay = .today()) async throws -> Bool {
        try await verifiedQueuedEpisode(selection, today: today, recheckHistory: true) == episode
    }

    /// Opening saved episode Details has no source grant to recheck the
    /// viewer. Confirm the live identity before applying that navigation.
    func canOpenSavedSearchEpisode(_ result: YAWFExactSearchResume, requiresFullCatalog: Bool = false) async throws -> Bool {
        guard !result.entry.queuedNext, result.entry.coordinate != nil,
              try await settingsManager.playbackTrackingAuthority() == result.privacyAuthority else { return false }
        let transport = try await historyResumeTransport(result.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: requiresFullCatalog)
        try Task.checkCancellation()
        return try await settingsManager.playbackTrackingAuthority() == result.privacyAuthority
    }

    func nextSearchEpisode(after result: YAWFExactSearchResume, target: YAWFExactSearchResumeTarget,
                           today: ReleaseCalendarDay = .today()) async throws -> Episode? {
        if result.entry.queuedNext {
            guard target == YAWFExactSearchResumeTarget(homeSeries: result.entry) else { return nil }
            do {
                return try await verifiedQueuedEpisode(result, today: today, recheckHistory: false)
            } catch YAWFHistoryResumeError.missingEpisodeIdentity {
                // A missing or not-yet-released episode isn't a service outage.
                return nil
            }
        }
        guard target.selectsLastPlayedEpisode, result.entry.completed,
              let coordinate = target.verifiedCoordinate(for: result.entry), coordinate.season > 0,
              try await settingsManager.playbackTrackingAuthority() == result.privacyAuthority else { return nil }
        let transport = try await historyResumeTransport(result.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: result.detailCatalog != nil)
        guard let next = try await releasedHistorySuccessor(after: coordinate, episodeID: result.entry.guideEpisodeID(tmdbID: target.tmdbID),
            tmdb: target.tmdbID, imdb: result.detailCatalog?.imdbID, transport: transport,
            privacy: result.privacyAuthority, today: today) else { return nil }
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: result.detailCatalog != nil)
        guard try await settingsManager.playbackTrackingAuthority() == result.privacyAuthority else { return nil }
        try Task.checkCancellation()
        return next
    }

    // History reads must stay on the pinned viewer's transport, including any
    // additional identity check for a TMDB-only Search or continuation guide.
    private func historyGuideEpisodes(tmdb: Int, imdb: String?, season: Int, transport: HistoryResumeTransport,
                                      privacy: PlaybackTrackingAuthority?, knownSeasons: [Season]? = nil) async throws -> [Episode] {
        func read(_ endpoint: YAWFCatalogEndpoint) async throws -> Data {
            try Task.checkCancellation()
            if let privacy, try await settingsManager.playbackTrackingAuthority() != privacy { throw CancellationError() }
            return try await historyResumeRead(endpoint.path, query: endpoint.query, transport: transport)
        }
        let data = try await read(.episodes(tmdb, season: season))
        let response = try decode(YAWFEpisodeGuide.Episodes.self, from: data)
        try YAWFEpisodeGuide.validate(numbering: response.numbering, version: response.guideVersion, tmdbID: tmdb)
        var verified = imdb
        var seasons = knownSeasons
        if response.numbering == "cinemeta" {
            if verified == nil {
                struct Detail: Decodable { let item: YAWFCatalogProvider.Title }
                let data = try await read(.detail("tmdb-\(tmdb)", type: .series))
                let item = try decode(Detail.self, from: data).item
                try item.validate()
                guard item.type == .series, item.tmdbId == tmdb else { throw YAWFStreamError.invalidResponse }
                verified = item.id
            }
            if seasons == nil, YAWFEpisodeGuide.sequelSeason(mediaID: verified, season: season) != nil {
                let data = try await read(.seasons(tmdb))
                seasons = try decode(YAWFEpisodeGuide.Seasons.self, from: data).validated(tmdbID: tmdb)
            }
        }
        return try response.validated(tmdbID: tmdb, imdbID: verified, season: season, seasons: seasons)
    }

    private func releasedHistorySuccessor(after coordinate: EpisodePlaybackCoordinate, episodeID: String?,
                                          tmdb: Int, imdb: String?, transport: HistoryResumeTransport,
                                          privacy: PlaybackTrackingAuthority, today: ReleaseCalendarDay) async throws -> Episode? {
        func episodes(_ season: Int, seasons: [Season]? = nil) async throws -> [Episode] {
            try await historyGuideEpisodes(tmdb: tmdb, imdb: imdb, season: season, transport: transport,
                                          privacy: privacy, knownSeasons: seasons)
        }
        let current = try await episodes(coordinate.season)
        guard let snapshot = EpisodeSuccessorSnapshot(coordinate: coordinate, expectedEpisodeID: episodeID,
              episodes: current, mediaIDs: ["tmdb-\(tmdb)"]) else { return nil }
        let next: Episode?
        switch snapshot.withinSeason {
        case .next(let episode): next = episode
        case .unverified: return nil
        case .checkBoundary:
            // The authenticated season list must establish a finale and an
            // immediately following season. Don't jump over a missing guide.
            try Task.checkCancellation()
            guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
            let endpoint = YAWFCatalogEndpoint.seasons(tmdb)
            let data = try await historyResumeRead(endpoint.path, query: endpoint.query, transport: transport)
            let seasons = try decode(YAWFEpisodeGuide.Seasons.self, from: data).validated(tmdbID: tmdb)
            guard seasons.first(where: { $0.seasonNumber == coordinate.season })?.episodeCount == coordinate.episode,
                  let following = snapshot.followingSeason(in: seasons) else { return nil }
            next = snapshot.opener(of: following, in: try await episodes(following, seasons: seasons))
        }
        guard let next, let released = next.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)),
              released <= today else { return nil }
        return next
    }

    private struct DetailSuccessor {
        let catalog: YAWFDetailResumeCatalog
        let preview: YAWFWatchlist.Preview
        let episode: Episode
        let transport: HistoryResumeTransport
    }

    private func verifiedDetailSuccessor(after completion: YAWFExactSearchResume,
                                         today: ReleaseCalendarDay) async throws -> DetailSuccessor? {
        guard completion.entry.completed, let catalog = completion.detailCatalog,
              catalog.type == .series, catalog.imdbID != nil,
              try await settingsManager.playbackTrackingAuthority() == completion.privacyAuthority
        else { throw CancellationError() }
        let transport = try await historyResumeTransport(completion.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        let verified = try await verifyPlaybackCatalog(catalog, title: completion.entry.title, transport: transport)
        let target = YAWFExactSearchResumeTarget(verified: catalog)
        guard try await readExactResume(target, transport: transport, privacy: completion.privacyAuthority) == completion
        else { throw YAWFHistoryResumeError.checkpointChanged }
        guard let next = try await nextSearchEpisode(after: completion, target: target, today: today) else { return nil }
        return .init(catalog: catalog, preview: verified, episode: next, transport: transport)
    }

    private enum DetailSuccessorPosition {
        case unstarted, watched(YAWFExactSearchResume), unverified, resume(YAWFExactSearchResume)
    }

    private func playingGuideAccess(_ current: YAWFPlayingHistoryEpisode)
        async throws -> (HistoryResumeTransport, YAWFWatchlist.Preview) {
        guard try await settingsManager.playbackTrackingAuthority() == current.privacy,
              current.catalog.type == .series, current.catalog.imdbID != nil else { throw CancellationError() }
        let transport = try await historyResumeTransport(current.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        let title = try await verifyPlaybackCatalog(current.catalog, title: current.title, transport: transport)
        guard try await settingsManager.playbackTrackingAuthority() == current.privacy else { throw CancellationError() }
        try Task.checkCancellation()
        return (transport, title)
    }

    private func confirmPlayingGuideAccess(_ current: YAWFPlayingHistoryEpisode, transport: HistoryResumeTransport) async throws {
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        guard try await settingsManager.playbackTrackingAuthority() == current.privacy else { throw CancellationError() }
        try Task.checkCancellation()
    }

    func serverPlayingSeasons(_ current: YAWFPlayingHistoryEpisode) async throws -> [Season] {
        let (transport, _) = try await playingGuideAccess(current)
        let endpoint = YAWFCatalogEndpoint.seasons(current.catalog.tmdbID)
        let bytes = try await historyResumeRead(endpoint.path, query: endpoint.query, transport: transport)
        let seasons = try decode(YAWFEpisodeGuide.Seasons.self, from: bytes).validated(tmdbID: current.catalog.tmdbID)
        try await confirmPlayingGuideAccess(current, transport: transport)
        return seasons.sorted { $0.seasonNumber < $1.seasonNumber }
    }

    private func playingGuideEpisodes(_ season: Int, current: YAWFPlayingHistoryEpisode,
                                      transport: HistoryResumeTransport) async throws -> [Episode] {
        guard (0...200).contains(season) else { throw YAWFStreamError.invalidResponse }
        let tmdb = current.catalog.tmdbID
        let rows = try await historyGuideEpisodes(tmdb: tmdb, imdb: current.catalog.imdbID, season: season,
                                                  transport: transport, privacy: current.privacy)
        try await confirmPlayingGuideAccess(current, transport: transport)
        return rows.sorted { $0.episodeNumber < $1.episodeNumber }
    }

    func serverPlayingEpisodes(_ season: Int, current: YAWFPlayingHistoryEpisode) async throws -> [Episode] {
        let (transport, _) = try await playingGuideAccess(current)
        return try await playingGuideEpisodes(season, current: current, transport: transport)
    }

    func serverPlayingGuideProgress(_ current: YAWFPlayingHistoryEpisode) async throws -> YAWFPlayerGuideProgress {
        let (transport, _) = try await playingGuideAccess(current)
        var entries: [YAWFViewingHistory.Entry] = []
        for mediaID in current.catalog.mediaIDs {
            guard try await settingsManager.playbackTrackingAuthority() == current.privacy else { throw CancellationError() }
            let bytes = try await historyResumeRead(["api", "history", mediaID, "entries"], transport: transport)
            let payload = try decode(YAWFViewingHistory.Payload.self, from: bytes)
            let rows = try YAWFViewingHistory.validatedEntries(payload.items, limit: YAWFViewingHistory.perTitleLimit)
            guard rows.allSatisfy({ $0.id.media == mediaID }) else { throw YAWFStreamError.invalidResponse }
            entries.append(contentsOf: rows)
        }
        try await confirmPlayingGuideAccess(current, transport: transport)
        return .init(catalog: current.catalog, entries: entries)
    }

    private func verifiedPlayingSelection(_ episode: Episode, current: YAWFPlayingHistoryEpisode,
                                          today: ReleaseCalendarDay) async throws -> DetailSuccessor {
        guard episode.id != current.episode.id,
              let released = episode.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)), released <= today,
              episode.mediaId == "tmdb-\(current.catalog.tmdbID)" else { throw YAWFHistoryResumeError.sourceUnavailable }
        let (transport, title) = try await playingGuideAccess(current)
        let rows = try await playingGuideEpisodes(episode.seasonNumber, current: current, transport: transport)
        guard rows.contains(episode) else { throw YAWFHistoryResumeError.checkpointChanged }
        return .init(catalog: current.catalog, preview: title, episode: episode, transport: transport)
    }

    private func verifiedPlayingSuccessor(after current: YAWFPlayingHistoryEpisode,
                                          today: ReleaseCalendarDay) async throws -> DetailSuccessor? {
        guard try await settingsManager.playbackTrackingAuthority() == current.privacy,
              let coordinate = EpisodePlaybackCoordinate(season: current.episode.seasonNumber, episode: current.episode.episodeNumber),
              coordinate.season > 0 else { throw CancellationError() }
        let transport = try await historyResumeTransport(current.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        let title = try await verifyPlaybackCatalog(current.catalog, title: current.title, transport: transport)
        guard let next = try await releasedHistorySuccessor(after: coordinate, episodeID: current.episode.id,
            tmdb: current.catalog.tmdbID, imdb: current.catalog.imdbID, transport: transport,
            privacy: current.privacy, today: today) else { return nil }
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        guard try await settingsManager.playbackTrackingAuthority() == current.privacy else { throw CancellationError() }
        return .init(catalog: current.catalog, preview: title, episode: next, transport: transport)
    }

    private func verifiedHistorySuccessor(from origin: YAWFHistoryNextOrigin, today: ReleaseCalendarDay)
        async throws -> DetailSuccessor? {
        switch origin {
        case .finished(let completion): try await verifiedDetailSuccessor(after: completion, today: today)
        case .playing(let current): try await verifiedPlayingSuccessor(after: current, today: today)
        case .selected(let current, let episode): try await verifiedPlayingSelection(episode, current: current, today: today)
        }
    }

    private func detailSuccessorPosition(_ next: DetailSuccessor,
                                         privacy: PlaybackTrackingAuthority) async throws -> DetailSuccessorPosition {
        let target = YAWFExactSearchResumeTarget(verified: next.catalog, episodeID: next.episode.id)
        var entries: [YAWFViewingHistory.Entry] = []
        for key in target.lookupKeys {
            guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
            let replies = try await historyEpisodeReplies(for: key, tmdbID: target.tmdbID, transport: next.transport)
            for (requested, bytes) in replies {
                guard let item = try decode(ExactHistoryResponse.self, from: bytes).item else { continue }
                guard let entry = try YAWFViewingHistory.validatedEntries([item], limit: 1).first,
                      entry.id == requested, target.verifiedCoordinate(for: entry) != nil
                else { throw YAWFStreamError.invalidResponse }
                entries.append(entry)
            }
        }
        _ = try await checkHistoryResumeIdentity(next.transport, needsUnrestrictedProfile: true)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
        try Task.checkCancellation()
        if entries.allSatisfy({ !$0.completed && $0.position == 0 }) { return .unstarted }
        guard let latest = target.latestPosition(in: entries, includeCompleted: true) else { return .unverified }
        let selection = YAWFExactSearchResume(entry: latest, authority: next.transport.authority,
            privacyAuthority: privacy, detailCatalog: next.catalog)
        return latest.completed ? .watched(selection) : .resume(selection)
    }

    func serverTitleNext(after completion: YAWFExactSearchResume,
                         today: ReleaseCalendarDay = .today()) async throws -> YAWFDetailNextRead {
        try await historyNextRead(from: .finished(completion), today: today)
    }

    func serverPlayingNext(after current: YAWFPlayingHistoryEpisode,
                           today: ReleaseCalendarDay = .today()) async throws -> YAWFDetailNextRead {
        try await historyNextRead(from: .playing(current), today: today)
    }

    func serverPlayingSelection(_ episode: Episode, from current: YAWFPlayingHistoryEpisode,
                                today: ReleaseCalendarDay = .today()) async throws -> YAWFDetailNextRead {
        try await historyNextRead(from: .selected(current, episode), today: today)
    }

    private func historyVersions(imdb: String, type: MediaType, episode: Episode?,
                                 transport: HistoryResumeTransport) async throws -> YAWFReadyVersions {
        let source = PlaybackSourceQuery(imdbID: imdb, type: type, season: episode?.seasonNumber,
                                         episode: episode?.episodeNumber, title: "", year: nil).providerQuery
        guard let sourceID = source.imdbID else { throw YAWFStreamError.invalidResponse }
        var query = [URLQueryItem(name: "type", value: type.rawValue)]
        var coordinate: EpisodePlaybackCoordinate?
        if let season = source.season, let number = source.episode {
            coordinate = EpisodePlaybackCoordinate(season: season, episode: number)
            query.append(.init(name: "season", value: String(season)))
            query.append(.init(name: "episode", value: String(number)))
            if sourceID == YAWFEpisodeGuide.parentIMDb {
                query.append(.init(name: "episodeGuide", value: YAWFEpisodeGuide.version))
            }
        }
        let data = try await historyResumeRead(["api", "streams", sourceID], query: query, transport: transport)
        return try await readyHistoryChoices(data, requestedEpisode: coordinate)
    }

    private func historyNextRead(from origin: YAWFHistoryNextOrigin, today: ReleaseCalendarDay) async throws -> YAWFDetailNextRead {
        guard let next = try await verifiedHistorySuccessor(from: origin, today: today),
              let imdb = next.catalog.imdbID else { return .noReleasedSuccessor }
        let privacy = origin.privacy
        let completed: YAWFExactSearchResume?
        switch try await detailSuccessorPosition(next, privacy: privacy) {
        case .watched(let selection):
            guard case .selected = origin else { return .alreadyWatched(next.episode) }
            completed = selection
        case .unverified: return .unverifiedPosition(next.episode)
        case .resume(let selection): return .resume(selection)
        case .unstarted: completed = nil
        }
        let versions = try await historyVersions(imdb: imdb, type: .series, episode: next.episode, transport: next.transport)
        _ = try await checkHistoryResumeIdentity(next.transport, needsUnrestrictedProfile: true)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
        try Task.checkCancellation()
        return .sources(.init(episode: next.episode, versions: versions, origin: origin, completedPosition: completed))
    }

    func resolveServerTitleNext(_ source: TorrentResult, offer: YAWFDetailNextOffer,
                                today: ReleaseCalendarDay = .today()) async throws -> PlayerSessionRequest {
        guard case .finished = offer.origin else { throw YAWFHistoryResumeError.sourceUnavailable }
        return try await resolveHistoryNext(source, offer: offer, today: today)
    }

    func resolveServerPlayingNext(_ source: TorrentResult, offer: YAWFDetailNextOffer, from current: YAWFPlayingHistoryEpisode,
                                  selectedEpisode: Episode? = nil,
                                  today: ReleaseCalendarDay = .today()) async throws -> YAWFHistoryEpisodeAdvance {
        let origin = selectedEpisode.map { YAWFHistoryNextOrigin.selected(current, $0) } ?? .playing(current)
        guard offer.origin == origin else { throw YAWFHistoryResumeError.sourceUnavailable }
        let request = try await resolveHistoryNext(source, offer: offer, today: today)
        return .init(request: request, from: current, origin: origin, source: source, resumeSelection: nil,
            completedPosition: offer.completedPosition, start: .startOver)
    }

    func resolveSavedServerPlayingNext(_ source: TorrentResult, selection: YAWFHistoryResumeSources,
                                       from current: YAWFPlayingHistoryEpisode, start: PlayerResumeChoice = .resume,
                                       selectedEpisode: Episode? = nil,
                                       today: ReleaseCalendarDay = .today()) async throws -> YAWFHistoryEpisodeAdvance {
        let origin = selectedEpisode.map { YAWFHistoryNextOrigin.selected(current, $0) } ?? .playing(current)
        guard selection.authority == current.authority, selection.scopedPrivacy == current.privacy,
              selection.detailCatalog == current.catalog,
              let next = try await verifiedHistorySuccessor(from: origin, today: today),
              next.episode.id == selection.entry.guideEpisodeID(tmdbID: next.catalog.tmdbID),
              selection.episode?.id == next.episode.id
        else { throw YAWFHistoryResumeError.checkpointChanged }
        let request = try await resolveHistoryResume(source, selection: selection, start: start)
        return .init(request: request, from: current, origin: origin, source: source, resumeSelection: selection, start: start)
    }

    /// Native staging can take longer than a ready grant. Recheck the same
    /// successor and saved-position intent without resolving another link.
    func confirmServerPlayingAdvance(_ advance: YAWFHistoryEpisodeAdvance,
                                    today: ReleaseCalendarDay = .today()) async throws {
        let request = advance.request
        let current = advance.from
        guard let next = try await verifiedHistorySuccessor(from: advance.origin, today: today),
              next.episode == request.playingHistoryEpisode?.episode, next.episode.id == request.episodeId
        else { throw YAWFHistoryResumeError.checkpointChanged }
        let transport = next.transport
        if let selection = advance.resumeSelection {
            let identity = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
            let route: HistoryCheckpointRoute = selection.progressCheckpoint == nil ? .legacy : .conditional
            let confirmed = try await checkResumeHistory(selection.entry, identity: identity, transport: transport,
                scopedPrivacy: selection.scopedPrivacy, detailCatalog: selection.detailCatalog, route: route)
            let expected = advance.start == .startOver ? 0 : selection.entry.position
            guard confirmed == selection.progressCheckpoint, confirmed == request.serverProgressCheckpoint,
                  request.initialServerResume == expected,
                  request.renewableHistoryLink(for: request.stream, episodeID: next.episode.id) != nil
            else { throw YAWFHistoryResumeError.checkpointChanged }
        } else {
            try await requireStartPosition(next, privacy: current.privacy, completed: advance.completedPosition)
        }
        try await requireHistoryPlaybackFilters(advance.source, resolved: request.stream)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        guard try await settingsManager.playbackTrackingAuthority() == current.privacy else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func resolveHistoryNext(_ source: TorrentResult, offer: YAWFDetailNextOffer,
                                    today: ReleaseCalendarDay) async throws -> PlayerSessionRequest {
        guard offer.choices.contains(source), let service = readyHistoryProvider(source) else {
            throw YAWFHistoryResumeError.sourceUnavailable
        }
        let privacy = offer.origin.privacy
        guard let next = try await verifiedHistorySuccessor(from: offer.origin, today: today),
              next.episode == offer.episode, let imdb = next.catalog.imdbID
        else { throw YAWFHistoryResumeError.checkpointChanged }
        try await requireStartPosition(next, privacy: privacy, completed: offer.completedPosition)
        let episode = next.episode
        let body = ResolveRequest(infoHash: source.infoHash, preferredService: service.rawValue, mediaId: imdb,
            mediaType: MediaType.series.rawValue, season: episode.seasonNumber, episode: episode.episodeNumber)
        try await requireHistoryPlaybackFilters(source)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
        let result = try await requestHistoryReadyStream(body, transport: next.transport)
        try await requireStartPosition(next, privacy: privacy, completed: offer.completedPosition)
        // The release chosen for the next episode may say "3D" where its file doesn't.
        let stream = try makeStreamInfo(from: result, configuration: next.transport.configuration,
            infoHash: source.infoHash, preferredService: service, mediaID: imdb, mediaType: .series,
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber, readyOnly: true,
            connectionGeneration: next.transport.authority.connection, registeringLink: false)
            .claiming3D(from: source.title, catalogueTitle: next.preview.title)
        try await requireHistoryPlaybackFilters(source, resolved: stream)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
        try Task.checkCancellation()
        var request = PlayerSessionRequest(stream: stream, mediaTitle: next.preview.title,
            mediaId: "series-omdb-\(imdb)", tmdbId: next.catalog.tmdbID, episodeId: episode.id,
            episodeDisplayTitle: episode.displayTitle, episodeDetails: .init(episode))
        request.playbackScope = .serverHistory
        request.historyPlaybackLink = .init(authority: next.transport.authority, scopedPrivacy: privacy, original: stream)
        request.playingHistoryEpisode = .init(episode: episode, authority: next.transport.authority,
            privacy: privacy, catalog: next.catalog, title: next.preview.title,
            firstPlayPreview: offer.completedPosition == nil ? next.preview : nil)
        return request
    }

    private func requireStartPosition(_ next: DetailSuccessor, privacy: PlaybackTrackingAuthority,
                                      completed: YAWFExactSearchResume?) async throws {
        switch (try await detailSuccessorPosition(next, privacy: privacy), completed) {
        case (.unstarted, nil): return
        case (.watched(let verified), .some(let expected)) where verified == expected: return
        default: throw YAWFHistoryResumeError.checkpointChanged
        }
    }

    func serverWatchlist() async throws -> YAWFWatchlist {
        // catalogAccess already verified this session response against the
        // saved connection and its cookie. Use it to bracket the list read
        // instead of reading /api/auth/session twice before fetching rows.
        let (transport, before) = try await watchlistTransport()
        return try await readServerWatchlist(transport, before: before)
    }

    func serverWatchlistTitle(_ selected: MediaPreview) async throws -> YAWFWatchlistTitle {
        guard YAWFWatchlist.catalogID(selected) != nil else { throw YAWFWatchlistError.unsupportedTitle }
        let (transport, _) = try await watchlistTransport()
        let verified = try await verifyWatchlistTitle(selected, transport: transport)
        let list = try await readServerWatchlist(transport)
        return .init(selected: selected, title: verified, list: list)
    }

    func serverWatchlistActivity(for list: YAWFWatchlist) async throws -> [String: YAWFWatchlist.Activity] {
        guard list.canEdit, list.entries.contains(where: { $0.preview != nil }),
              let privacy = try await settingsManager.playbackTrackingAuthority() else { return [:] }
        let transport = try await historyResumeTransport(list.authority)
        let before = try await watchlistIdentity(transport)
        guard before.canEditWatchlist else { throw YAWFWatchlistError.changed }
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return [:] }
        let history = YAWFCatalogEndpoint.viewingHistory
        let data = try await historyResumeRead(history.path, query: history.query, transport: transport)
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return [:] }
        let after = try await watchlistIdentity(transport)
        guard before.rules == after.rules, before.identity.session == after.identity.session else {
            throw YAWFWatchlistError.changed
        }
        guard try await settingsManager.playbackTrackingAuthority() == privacy else { return [:] }
        try Task.checkCancellation()
        let verified = try YAWFViewingHistory(identity: after.identity.session, authority: list.authority,
            payload: decode(YAWFViewingHistory.Payload.self, from: data))
        return list.activity(from: verified, privacy: privacy)
    }

    private func watchlistTransport(matching expectedAccess: YAWFCatalogAccess? = nil) async throws
        -> (HistoryResumeTransport, ProfileSessionResponse) {
        let access = try await catalogAccess()
        guard expectedAccess == nil || expectedAccess == access else { throw YAWFCatalogError.connectionChanged }
        let session: ProfileSessionResponse = try await access.read(.catalogIdentity)
        let identity = session.identity.session
        try identity.validate()
        guard let scope = session.identity.authority, scope.isComplete else { throw YAWFStreamError.invalidResponse }
        let authority = YAWFHistoryAuthority(connection: access.generation, session: scope,
                                             profileID: identity.profileId, role: identity.role)
        return (try await historyResumeTransport(authority), session)
    }

    private func readServerWatchlist(_ transport: HistoryResumeTransport,
                                     before checkedIdentity: ProfileSessionResponse? = nil) async throws -> YAWFWatchlist {
        let before: ProfileSessionResponse
        if let checkedIdentity { before = checkedIdentity }
        else { before = try await watchlistIdentity(transport) }
        let bytes = try await historyResumeRead(["api", "library", "watchlist"], transport: transport)
        let payload = try decode(YAWFWatchlist.Payload.self, from: bytes)
        let after = try await watchlistIdentity(transport)
        guard before.identity.session == after.identity.session, before.rules == after.rules else {
            throw YAWFWatchlistError.changed
        }
        return try .init(identity: after.identity.session, authority: transport.authority,
            serverName: transport.configuration.serverURL.host ?? "Configured server",
            canEdit: after.canEditWatchlist, payload: payload)
    }

    private func watchlistIdentity(_ transport: HistoryResumeTransport) async throws -> ProfileSessionResponse {
        let bytes = try await historyResumeRead(["api", "auth", "session"], transport: transport)
        let response = try decode(ProfileSessionResponse.self, from: bytes)
        let identity = response.identity.session
        try identity.validate()
        guard response.identity.authority == transport.authority.session,
              identity.profileId == transport.authority.profileID, identity.role == transport.authority.role else {
            throw YAWFWatchlistError.changed
        }
        return response
    }

    func editServerWatchlist(_ edit: YAWFWatchlist.Edit, from snapshot: YAWFWatchlist) async throws -> YAWFWatchlist {
        try await editServerWatchlist(edit, from: snapshot, titleScope: nil)
    }

    func editServerWatchlistTitle(_ target: YAWFWatchlistTitle) async throws -> YAWFWatchlistTitle {
        guard let edit = target.edit else { throw YAWFWatchlistError.changed }
        let list = try await editServerWatchlist(edit, from: target.list, titleScope: target)
        return .init(selected: target.selected, title: target.title, list: list)
    }

    private func editServerWatchlist(_ edit: YAWFWatchlist.Edit, from snapshot: YAWFWatchlist,
                                     titleScope: YAWFWatchlistTitle?) async throws -> YAWFWatchlist {
        guard snapshot.canEdit, !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil else {
            throw YAWFWatchlistError.changed
        }
        // The server's session points to one viewing profile. Don't allow
        // this client to move that pointer while the write is in flight.
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }
        let transport = try await historyResumeTransport(snapshot.authority)
        let current = try await readServerWatchlist(transport)
        guard current.canEdit, current.identity == snapshot.identity else { throw YAWFWatchlistError.changed }

        var verifiedTitle: YAWFWatchlist.Preview?
        if let titleScope {
            let verified = try await verifyWatchlistTitle(titleScope.selected, transport: transport)
            let candidate = YAWFWatchlistTitle(selected: titleScope.selected, title: verified, list: current)
            guard titleScope.identifies(verified), candidate.membership == titleScope.membership else {
                throw YAWFWatchlistError.changed
            }
            verifiedTitle = verified
        }

        struct Upsert: Encodable { let preview: YAWFWatchlist.Preview }
        let id: String
        let body: Data?
        let expectation: YAWFWatchlist.Preview?
        switch edit {
        case .add(let selected):
            let known: YAWFWatchlist.Preview
            if let verifiedTitle { known = verifiedTitle }
            else { known = try await verifyWatchlistTitle(selected, transport: transport) }
            if let existing = current.entries.first(where: { $0.id == known.id }) {
                guard existing.preview?.type == known.type else { throw YAWFWatchlistError.unsupportedTitle }
                return current
            }
            id = known.id
            expectation = known
            body = try JSONEncoder().encode(Upsert(preview: known))
        case .remove(let entry):
            guard entry.canRemove, snapshot.entries.contains(entry), current.entries.contains(entry) else {
                throw YAWFWatchlistError.changed
            }
            id = entry.id
            expectation = nil
            body = nil
        }
        let finalScope = try await watchlistIdentity(transport)
        guard finalScope.identity.session == snapshot.identity, finalScope.rules.isKid == false,
              finalScope.rules.maturityMax == nil else { throw YAWFWatchlistError.changed }
        var request = URLRequest(url: apiURL(["api", "library", "watchlist", id], configuration: transport.configuration))
        request.httpMethod = body == nil ? "DELETE" : "PUT"
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        struct Acknowledgement: Decodable { let ok: Bool }
        do {
            let bytes = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16_384)
            guard try decode(Acknowledgement.self, from: bytes).ok else { throw YAWFWatchlistError.unconfirmed }
            let verified = try await readServerWatchlist(transport)
            let row = verified.entries.first { $0.id == id }
            guard verified.identity == snapshot.identity, verified.canEdit,
                  (expectation.map { row?.preview == $0.media } ?? (row == nil)) else {
                throw YAWFWatchlistError.unconfirmed
            }
            return verified
        } catch {
            // Never replay an acknowledged or timed-out server write.
            throw YAWFWatchlistError.unconfirmed
        }
    }

    private func verifyWatchlistTitle(_ preview: MediaPreview, transport: HistoryResumeTransport) async throws -> YAWFWatchlist.Preview {
        guard let id = YAWFWatchlist.catalogID(preview) else { throw YAWFWatchlistError.unsupportedTitle }
        let endpoint = YAWFCatalogEndpoint.detail(id, type: preview.type)
        struct Detail: Decodable { let item: YAWFCatalogProvider.Title }
        let data = try await historyResumeRead(endpoint.path, query: endpoint.query, transport: transport)
        let item = try decode(Detail.self, from: data).item
        try item.validate()
        guard item.type == preview.type, YAWFWatchlist.isRouteID(item.id),
              (id.hasPrefix("tt") ? item.id == id : id == "tmdb-\(item.tmdbId)"),
              (item.id == "tmdb-\(item.tmdbId)" || IMDbIdentifierPolicy.appScopedID(in: item.id) == item.id),
              preview.tmdbId.map({ $0 == item.tmdbId }) ?? true else { throw YAWFWatchlistError.unsupportedTitle }
        let value = YAWFWatchlist.Preview(id: item.id, type: item.type, title: item.title, year: item.year,
            posterPath: item.posterPath, backdropPath: item.backdropPath, tmdbId: item.tmdbId)
        guard value.media != nil else { throw YAWFWatchlistError.unsupportedTitle }
        return value
    }

    func viewingProfiles() async throws -> YAWFViewingProfiles {
        let access = try await catalogAccess()
        let reply: ProfileSessionResponse = try await access.read(.catalogIdentity)
        return try profileSnapshot(reply, generation: access.generation)
    }

    private func profileSnapshot(_ reply: ProfileSessionResponse, generation: UUID) throws -> YAWFViewingProfiles {
        try reply.identity.session.validate()
        guard let profiles = reply.profiles, let isKid = reply.rules.isKid,
              let authority = reply.identity.authority, authority.isComplete else {
            throw YAWFViewingProfilesError.unavailable
        }
        let identity = reply.identity.session
        return try .init(payload: profiles, identity: identity, isKid: isKid,
            maturityMax: reply.rules.maturityMax, authority: .init(connection: generation, session: authority,
                profileID: identity.profileId, role: identity.role))
    }

    private func profileExperience(_ bytes: Data, generation: UUID) throws -> YAWFProfileExperience {
        let snapshot = try profileSnapshot(decode(ProfileSessionResponse.self, from: bytes), generation: generation)
        return try YAWFProfileExperience(decode(YAWFProfileExperience.Envelope.self, from: bytes), snapshot: snapshot)
    }

    /// Only Settings requests the profile settings document. Normal browser
    /// traffic already has the server's localized metadata.
    func loadCatalogLocale() async throws -> YAWFCatalogLocale {
        guard try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled) else {
            throw CatalogLocaleError.changed
        }
        let snapshot = try await viewingProfiles()
        let transport = try await historyResumeTransport(snapshot.authority)
        return try await confirmedCatalogLocale(snapshot, transport: transport)
    }

    private func confirmedCatalogLocale(_ snapshot: YAWFViewingProfiles,
                                        transport: HistoryResumeTransport) async throws -> YAWFCatalogLocale {
        let data = try await historyResumeRead(["api", "settings", "profile"], transport: transport)
        let response = try decode(YAWFCatalogLocale.Response.self, from: data)
        let confirmed = try await readProfileSnapshot(transport)
        guard confirmed.authority == snapshot.authority, confirmed.current == snapshot.current,
              profileTransition == nil, try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled),
              translationConsentID == snapshot.authority.connection else { throw CatalogLocaleError.changed }
        return .init(authority: confirmed.authority, viewer: confirmed.current,
                     canEdit: confirmed.canManageNames, locale: response.locale)
    }

    func changeCatalogLocale(_ change: CatalogLocale.Change, from original: YAWFCatalogLocale) async throws -> YAWFCatalogLocale {
        guard original.canEdit, !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil,
              !isUpdatingSavedConnection else { throw CatalogLocaleError.changed }
        let updated = original.locale.applying(change)
        guard updated != original.locale else { return original }
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }
        // Reuse the existing session. Never sign in again, retry a PUT or
        // apply a late pick to a different viewer after switching profiles.
        guard try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled) else {
            throw CatalogLocaleError.changed
        }
        let transport = try await historyResumeTransport(original.authority)
        let snapshot = try await readProfileSnapshot(transport)
        guard snapshot.authority == original.authority, snapshot.current == original.viewer, snapshot.canManageNames,
              try await confirmedCatalogLocale(snapshot, transport: transport) == original else {
            throw CatalogLocaleError.changed
        }

        try await putProfilePreference(key: change.field, value: change.value, transport: transport)
        let confirmed = try await confirmedCatalogLocale(snapshot, transport: transport)
        guard confirmed.locale == updated else { throw CatalogLocaleError.unconfirmed }
        return confirmed
    }

    private func putProfilePreference(key: String, value: String, transport: HistoryResumeTransport) async throws {
        var request = URLRequest(url: apiURL(["api", "settings", "profile"], configuration: transport.configuration))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(["key": key, "value": value])
        struct Receipt: Decodable { let ok: Bool }
        let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 8 * 1_024)
        guard try decode(Receipt.self, from: reply).ok else { throw CatalogLocaleError.unconfirmed }
    }

    /// Read only the interface preference, never the entire settings dictionary.
    /// No reauthentication; the browser must have verified the viewer first.
    func profileLanguage(for profile: YAWFProfileExperience) async throws -> NavigationLanguage {
        guard !isMutatingViewingProfiles else { throw CatalogLocaleError.changed }
        let transport = try await historyResumeTransport(profile.authority)
        return try await readNavigationLanguage(profile, transport: transport)
    }

    private func readNavigationLanguage(_ profile: YAWFProfileExperience,
                                        transport: HistoryResumeTransport) async throws -> NavigationLanguage {
        struct Response: Decodable {
            struct Fields: Decodable {
                enum CodingKeys: String, CodingKey { case language = "interface_language" }
                let language: String?
            }
            let settings: Fields
        }
        func verify() async throws {
            guard experienceFeed.current == profile, profileTransition == nil, !isUpdatingSavedConnection,
                  explicitConnectionTest == nil, try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled)
            else { throw CatalogLocaleError.changed }
            let fresh = try await readProfileSnapshot(transport)
            guard fresh.authority == profile.authority, fresh.current == profile.viewer,
                  fresh.canManageNames == profile.canChange, experienceFeed.current == profile,
                  profileTransition == nil else { throw CatalogLocaleError.changed }
        }
        try await verify()
        let data = try await historyResumeRead(["api", "settings", "profile"], transport: transport)
        let response = try decode(Response.self, from: data)
        guard let language = NavigationLanguage(rawValue: response.settings.language ?? "system") else {
            throw CatalogLocaleError.changed
        }
        try await verify()
        return language
    }

    func changeProfileLanguage(_ language: NavigationLanguage, replacing previous: NavigationLanguage,
                               for profile: YAWFProfileExperience) async throws {
        guard profile.canChange, experienceFeed.current == profile, !isMutatingViewingProfiles,
              profileTransition == nil, !isUpdatingSavedConnection, explicitConnectionTest == nil else {
            throw CatalogLocaleError.changed
        }
        guard language != previous else { return }
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }
        let transport = try await historyResumeTransport(profile.authority)
        guard try await readNavigationLanguage(profile, transport: transport) == previous else {
            throw CatalogLocaleError.changed
        }
        try await putProfilePreference(key: "interface_language", value: language.rawValue, transport: transport)
        guard try await readNavigationLanguage(profile, transport: transport) == language else {
            throw CatalogLocaleError.unconfirmed
        }
    }

    /// Explicit retry only. The ordinary browser reuses its existing session
    /// responses instead of authenticating to obtain a presentation preference.
    func reloadProfileExperience() async throws {
        let access = try await catalogAccess()
        _ = try await catalogResponse(.catalogIdentity, generation: access.generation)
        guard experienceFeed.current != nil else { throw YAWFViewingProfilesError.unavailable }
    }

    func saveProfileExperience(simpleMode: Bool, from original: YAWFProfileExperience) async throws {
        guard original.canChange, experienceFeed.current == original,
              !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil,
              !isUpdatingSavedConnection else { throw YAWFViewingProfilesError.changed }
        guard simpleMode != original.simpleMode else { return }
        isMutatingViewingProfiles = true
        experienceRevision &+= 1
        let generation = original.authority.connection
        defer {
            isMutatingViewingProfiles = false
            experienceRevision &+= 1
        }

        // Never obtain replacement credentials, replay a write, or apply the
        // change locally before the same session confirms it.
        do {
            let transport = try await historyResumeTransport(original.authority)
            let session = ["api", "auth", "session"]
            let before = try await historyResumeRead(session, transport: transport)
            guard try profileExperience(before, generation: generation) == original,
                  try await !settingsManager.getBool(key: SettingsKeys.guestModeEnabled) else {
                throw YAWFViewingProfilesError.changed
            }
            var request = URLRequest(url: apiURL(["api", "account", "profiles", original.viewer.id],
                                                  configuration: transport.configuration))
            request.httpMethod = "PATCH"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
            request.httpBody = try JSONEncoder().encode(["simpleMode": simpleMode])
            struct Receipt: Decodable { let ok: Bool }
            let receipt = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
            guard try decode(Receipt.self, from: receipt).ok else { throw YAWFViewingProfilesError.unconfirmed }
            let after = try await historyResumeRead(session, transport: transport)
            let confirmed = try profileExperience(after, generation: generation)
            guard confirmed.viewer == original.viewer, confirmed.authority == original.authority,
                  confirmed.canChange, confirmed.simpleMode == simpleMode,
                  translationConsentID == generation else { throw YAWFViewingProfilesError.unconfirmed }
            experienceFeed.publish(confirmed)
        } catch {
            if translationConsentID == generation { experienceFeed.publish(nil) }
            throw error
        }
    }

    /// Writes a cosmetic change within the already authenticated account. The
    /// current viewer and catalog generation must not change as a side effect.
    func editViewingProfileName(_ edit: YAWFProfileNameEdit, name input: String,
                                from snapshot: YAWFViewingProfiles) async throws -> YAWFViewingProfiles {
        guard let name = YAWFProfileNameEdit.normalizedName(input) else { throw YAWFProfileNameError.invalidName }
        guard snapshot.canManageNames else { throw YAWFProfileNameError.denied }
        guard !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil else {
            throw YAWFViewingProfilesError.switching
        }
        if case .rename(let target) = edit, !snapshot.profiles.contains(target) {
            throw YAWFViewingProfilesError.changed
        }
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }

        let transport = try await historyResumeTransport(snapshot.authority)
        let fresh = try await readProfileSnapshot(transport)
        guard fresh.authority == snapshot.authority, fresh.current == snapshot.current,
              fresh.canManageNames else { throw YAWFViewingProfilesError.changed }

        var path = ["api", "account", "profiles"]
        let method: String
        switch edit {
        case .create:
            guard fresh.canAddProfile else { throw YAWFProfileNameError.limitReached }
            method = "POST"
        case .rename(let target):
            guard fresh.profiles.contains(target) else { throw YAWFViewingProfilesError.changed }
            if target.displayName == name { return fresh }
            path.append(target.id)
            method = "PATCH"
        }
        var request = URLRequest(url: apiURL(path, configuration: transport.configuration))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(["displayName": name])

        let reply: Data
        do {
            reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
        } catch YAWFStreamError.server(404, _) {
            throw YAWFProfileNameError.unavailable
        } catch YAWFStreamError.server(409, _) {
            if case .create = edit { throw YAWFProfileNameError.limitReached }
            throw YAWFViewingProfilesError.changed
        } catch YAWFViewingProfilesError.switching {
            throw YAWFViewingProfilesError.switching
        } catch YAWFCatalogError.sessionExpired {
            throw YAWFCatalogError.sessionExpired
        } catch YAWFCatalogError.accessDenied {
            throw YAWFProfileNameError.denied
        } catch {
            throw YAWFProfileNameError.unconfirmed
        }

        struct Created: Decodable {
            struct Row: Decodable { let id: String; let displayName: String; let isDefault: Bool? }
            let profile: Row
        }
        struct Renamed: Decodable { let ok: Bool }
        do {
            let updated: YAWFViewingProfiles.Profile
            switch edit {
            case .create:
                let row = try decode(Created.self, from: reply).profile
                guard row.displayName == name, YAWFViewingProfiles.Profile.isProfileID(row.id),
                      row.isDefault != true, !fresh.profiles.contains(where: { $0.id == row.id })
                else { throw YAWFProfileNameError.unconfirmed }
                updated = .init(id: row.id, displayName: name, isKid: false, maturityMax: nil, hasPin: false,
                                isDefault: row.isDefault)
            case .rename(let target):
                guard try decode(Renamed.self, from: reply).ok else { throw YAWFProfileNameError.unconfirmed }
                updated = target.named(name)
            }
            let confirmed = try await readProfileSnapshot(transport)
            let current = updated.id == fresh.current.id ? updated : fresh.current
            guard confirmed.authority == fresh.authority, confirmed.current == current,
                  confirmed.profiles.contains(updated) else { throw YAWFProfileNameError.unconfirmed }
            return confirmed
        } catch {
            throw YAWFProfileNameError.unconfirmed
        }
    }

    private func readProfileSnapshot(_ transport: HistoryResumeTransport) async throws -> YAWFViewingProfiles {
        let data = try await historyResumeRead(["api", "auth", "session"], transport: transport)
        return try profileSnapshot(decode(ProfileSessionResponse.self, from: data),
                                   generation: transport.authority.connection)
    }

    /// Deletes one inactive household profile. Never authenticate again,
    /// switch viewers, or replay a destructive request after failure.
    func deleteViewingProfile(_ target: YAWFViewingProfiles.Profile,
                              from snapshot: YAWFViewingProfiles) async throws -> YAWFViewingProfiles {
        guard snapshot.canDelete(target) else { throw YAWFProfileDeletionError.protectedProfile }
        guard !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil else {
            throw YAWFViewingProfilesError.switching
        }
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }

        let transport = try await historyResumeTransport(snapshot.authority)
        let fresh = try await readProfileSnapshot(transport)
        guard fresh.authority == snapshot.authority, fresh.current == snapshot.current,
              fresh.canDelete(target) else { throw YAWFViewingProfilesError.changed }

        var request = URLRequest(url: apiURL(["api", "account", "profiles", target.id],
                                              configuration: transport.configuration))
        request.httpMethod = "DELETE"
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        struct Acknowledgement: Decodable { let ok: Bool }
        do {
            let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
            guard try decode(Acknowledgement.self, from: reply).ok else { throw YAWFProfileDeletionError.unconfirmed }
            let confirmed = try await readProfileSnapshot(transport)
            let remaining = Set(fresh.profiles.filter { $0.id != target.id }.map(\.id))
            guard confirmed.authority == fresh.authority, confirmed.current == fresh.current,
                  Set(confirmed.profiles.map(\.id)) == remaining else { throw YAWFProfileDeletionError.unconfirmed }
            return confirmed
        } catch YAWFStreamError.server(400, _), YAWFStreamError.server(404, _), YAWFCatalogError.accessDenied {
            throw YAWFProfileDeletionError.denied
        } catch YAWFCatalogError.sessionExpired {
            throw YAWFCatalogError.sessionExpired
        } catch {
            throw YAWFProfileDeletionError.unconfirmed
        }
    }

    func switchViewingProfile(_ target: YAWFViewingProfiles.Profile, from snapshot: YAWFViewingProfiles,
                              unlock: String?) async throws -> YAWFViewingProfiles {
        guard explicitConnectionTest == nil, profileTransition == nil, !isMutatingViewingProfiles else {
            throw YAWFViewingProfilesError.switching
        }
        guard snapshot.profiles.contains(target) else { throw YAWFViewingProfilesError.changed }
        let selection = snapshot.selection(for: target)
        switch selection {
        case .active: return snapshot
        case .restrictedProfile: throw YAWFViewingProfilesError.unsupportedRestriction
        case .incompatibleLocks: throw YAWFViewingProfilesError.incompatibleLocks
        case .pin, .accountPassword:
            guard let unlock, !unlock.isEmpty, unlock.utf8.count <= 512 else { throw YAWFViewingProfilesError.unlockRequired }
        case .available: break
        }
        let transport = try await historyResumeTransport(snapshot.authority)
        let identityBytes = try await historyResumeRead(["api", "auth", "session"], transport: transport)
        let fresh = try profileSnapshot(decode(ProfileSessionResponse.self, from: identityBytes),
                                        generation: transport.authority.connection)
        guard fresh.authority == snapshot.authority, fresh.current == snapshot.current,
              fresh.profiles.contains(target), fresh.selection(for: target) == selection else {
            throw YAWFViewingProfilesError.changed
        }
        guard explicitConnectionTest == nil, profileTransition == nil, !isMutatingViewingProfiles else {
            throw YAWFViewingProfilesError.switching
        }
        guard translationConsentID == transport.authority.connection, activeConfiguration == transport.configuration,
              csrfToken == transport.csrf,
              cookieHeader(for: transport.configuration.serverURL, configuration: transport.configuration) == transport.cookie
        else { throw YAWFViewingProfilesError.changed }
        struct SwitchBody: Encodable { let profileId: String; let password: String? }
        var request = URLRequest(url: apiURL(["api", "profiles", "switch"], configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(SwitchBody(profileId: target.id,
            password: selection == .available ? nil : unlock))

        // Discard in-flight old-profile results before sending the write. The
        // server updates this same cookie's active profile rather than signing
        // in again; keep its cookie but allow only this exchange until verified.
        let transition = UUID()
        translationConsentID = transition
        profileTransition = transition
        catalogAuthentication?.work.cancel()
        catalogAuthentication = nil
        defer { profileTransition = nil }
        let response: Data
        do {
            response = try await perform(request, configuration: transport.configuration,
                maximumBytes: 64 * 1_024, redirectPolicy: .never, permittedProfileTransition: transition)
        } catch YAWFStreamError.server(401, _) {
            throw YAWFCatalogError.sessionExpired
        } catch YAWFStreamError.server(403, _) {
            throw selection == .available ? YAWFViewingProfilesError.denied : YAWFViewingProfilesError.unlockRejected
        } catch YAWFStreamError.server(404, _) {
            throw YAWFViewingProfilesError.changed
        } catch YAWFStreamError.server(429, _) {
            throw YAWFViewingProfilesError.rateLimited
        } catch {
            throw YAWFViewingProfilesError.unconfirmed
        }

        func requireTarget(_ bytes: Data) throws -> YAWFViewingProfiles {
            let returned = try profileSnapshot(decode(ProfileSessionResponse.self, from: bytes), generation: transition)
            guard returned.current == target, returned.authority.session == snapshot.authority.session,
                  returned.authority.role == snapshot.authority.role else { throw YAWFViewingProfilesError.unconfirmed }
            return returned
        }
        func verifyTransport() async throws {
            let saved = try await YAWFStreamConfiguration.load(from: settingsManager)
            try Task.checkCancellation()
            guard saved == transport.configuration, activeConfiguration == saved,
                  translationConsentID == transition, csrfToken == transport.csrf,
                  cookieHeader(for: saved.serverURL, configuration: saved) == transport.cookie else {
                throw YAWFViewingProfilesError.unconfirmed
            }
        }
        do {
            _ = try requireTarget(response)
            try await verifyTransport()
            let verify = URLRequest(url: apiURL(["api", "auth", "session"], configuration: transport.configuration))
            let confirmation = try await perform(verify, configuration: transport.configuration,
                maximumBytes: 64 * 1_024, redirectPolicy: .never, permittedProfileTransition: transition)
            try await verifyTransport()
            let confirmed = try requireTarget(confirmation)
            experienceFeed.publish(try? profileExperience(confirmation, generation: transition))
            return confirmed
        } catch YAWFStreamError.server(401, _) {
            throw YAWFCatalogError.sessionExpired
        } catch {
            throw YAWFViewingProfilesError.unconfirmed
        }
    }

    func historyResumeSources(entry: YAWFViewingHistory.Entry,
                              authority: YAWFHistoryAuthority) async throws -> YAWFHistoryResumeSources {
        try await historyResumeSources(entry: entry, authority: authority, scopedPrivacy: nil)
    }

    func historyResumeSources(scoped selection: YAWFExactSearchResume) async throws -> YAWFHistoryResumeSources {
        try await historyResumeSources(entry: selection.entry, authority: selection.authority,
                                       scopedPrivacy: selection.privacyAuthority, detailCatalog: selection.detailCatalog)
    }

    private func historyResumeSources(entry: YAWFViewingHistory.Entry, authority: YAWFHistoryAuthority,
                                      scopedPrivacy: PlaybackTrackingAuthority?, detailCatalog: YAWFDetailResumeCatalog? = nil)
        async throws -> YAWFHistoryResumeSources {
        guard entry.canChooseResumeSource, let type = entry.type else {
            throw YAWFHistoryResumeError.missingEpisodeIdentity
        }
        if let detailCatalog {
            guard detailCatalog.type == type, detailCatalog.mediaIDs.contains(entry.id.media),
                  try await settingsManager.playbackTrackingAuthority() == scopedPrivacy else { throw CancellationError() }
        }
        let transport = try await historyResumeTransport(authority)
        let identity = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: detailCatalog != nil)
        let checkpoint = try await checkResumeHistory(entry, identity: identity, transport: transport,
                                                       scopedPrivacy: scopedPrivacy, detailCatalog: detailCatalog)
        struct Detail: Decodable { let item: YAWFCatalogProvider.Title }
        let savedIMDb = IMDbIdentifierPolicy.appScopedID(in: entry.id.media)
        let savedTMDB = MetadataProviderIdentifierPolicy.tmdbID(from: entry.id.media)
        guard let titleID = savedIMDb ?? savedTMDB.map({ "tmdb-\($0)" }) else {
            throw YAWFHistoryResumeError.missingEpisodeIdentity
        }
        let detailEndpoint = YAWFCatalogEndpoint.detail(titleID, type: type)
        let detailBytes = try await historyResumeRead(detailEndpoint.path, query: detailEndpoint.query, transport: transport)
        let title = try decode(Detail.self, from: detailBytes).item
        try title.validate()
        guard detailCatalog?.stillIdentifies(title) ?? true else { throw YAWFHistoryResumeError.checkpointChanged }
        guard title.type == type, savedTMDB == nil || savedTMDB == title.tmdbId,
              let imdb = IMDbIdentifierPolicy.appScopedID(in: title.id), imdb == title.id,
              savedIMDb == nil || savedIMDb == imdb else { throw YAWFHistoryResumeError.missingEpisodeIdentity }
        let media = title.mediaItem
        let episode: Episode?
        if type == .series {
            guard let coordinate = entry.coordinate, (0...200).contains(coordinate.season),
                  let displayID = entry.guideEpisodeID(tmdbID: title.tmdbId) else {
                throw YAWFHistoryResumeError.missingEpisodeIdentity
            }
            let catalog: [Episode]
            do {
                catalog = try await historyGuideEpisodes(tmdb: title.tmdbId, imdb: imdb, season: coordinate.season,
                                                         transport: transport, privacy: scopedPrivacy)
            } catch YAWFStreamError.invalidResponse {
                throw YAWFHistoryResumeError.missingEpisodeIdentity
            }
            let matches = catalog.filter { $0.id == displayID }
            guard catalog.count <= 1_000, matches.count == 1, let exact = matches.first,
                  exact.mediaId == "tmdb-\(title.tmdbId)", exact.seasonNumber == coordinate.season,
                  exact.episodeNumber == coordinate.episode else { throw YAWFHistoryResumeError.missingEpisodeIdentity }
            episode = exact
        } else {
            episode = nil
        }
        // The ordinary source client can reauthenticate on expiry. Do not
        // replay history-derived actions under a different viewer's session.
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: detailCatalog != nil)
        if detailCatalog != nil, try await settingsManager.playbackTrackingAuthority() != scopedPrivacy {
            throw CancellationError()
        }
        let versions = try await historyVersions(imdb: imdb, type: type, episode: episode, transport: transport)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: detailCatalog != nil)
        if detailCatalog != nil, try await settingsManager.playbackTrackingAuthority() != scopedPrivacy {
            throw CancellationError()
        }
        return .init(entry: entry, versions: versions, authority: authority,
                     media: media, episode: episode, progressCheckpoint: checkpoint, scopedPrivacy: scopedPrivacy,
                     detailCatalog: detailCatalog)
    }

    func resolveHistoryResume(_ source: TorrentResult, selection: YAWFHistoryResumeSources,
                              start: PlayerResumeChoice = .resume) async throws -> PlayerSessionRequest {
        guard selection.choices.contains(source), let service = readyHistoryProvider(source) else {
            throw YAWFHistoryResumeError.sourceUnavailable
        }
        let transport = try await historyResumeTransport(selection.authority)
        let requiresUnrestricted = selection.detailCatalog != nil
        let identity = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: requiresUnrestricted)
        let route: HistoryCheckpointRoute = selection.progressCheckpoint == nil ? .legacy : .conditional
        let checkpoint = try await checkResumeHistory(selection.entry, identity: identity, transport: transport,
                                                       scopedPrivacy: selection.scopedPrivacy,
                                                       detailCatalog: selection.detailCatalog, route: route)
        guard checkpoint == selection.progressCheckpoint else { throw YAWFHistoryResumeError.checkpointChanged }
        if let catalog = selection.detailCatalog {
            _ = try await verifyPlaybackCatalog(catalog, title: selection.media.title, transport: transport)
            guard try await settingsManager.playbackTrackingAuthority() == selection.scopedPrivacy else {
                throw CancellationError()
            }
        }
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: requiresUnrestricted)
        let episode = selection.episode
        let type = selection.media.type
        let body = ResolveRequest(infoHash: source.infoHash, preferredService: service.rawValue,
            mediaId: selection.entry.id.media, mediaType: type.rawValue,
            season: episode?.seasonNumber, episode: episode?.episodeNumber)
        try await requireHistoryPlaybackFilters(source)
        if let privacy = selection.scopedPrivacy, try await settingsManager.playbackTrackingAuthority() != privacy {
            throw CancellationError()
        }
        let result = try await requestHistoryReadyStream(body, transport: transport)
        // A ready link says nothing about the saved position. Another viewer
        // device can update it while the resolver is running. Reuse the
        // discovered endpoint so legacy servers do not need a second probe.
        let confirmed = try await checkResumeHistory(selection.entry, identity: identity, transport: transport,
                                                      scopedPrivacy: selection.scopedPrivacy,
                                                      detailCatalog: selection.detailCatalog, route: route)
        guard confirmed == checkpoint else { throw YAWFHistoryResumeError.checkpointChanged }
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: requiresUnrestricted)
        try Task.checkCancellation()
        // History renewals use the viewer-scoped link below, never the
        // ordinary source list's generation-only link registry.
        // The release chosen to resume may say "3D" where its file doesn't.
        let stream = try makeStreamInfo(from: result, configuration: transport.configuration,
            infoHash: body.infoHash, preferredService: service, mediaID: body.mediaId, mediaType: type,
            seasonNumber: episode?.seasonNumber, episodeNumber: episode?.episodeNumber, readyOnly: true,
            connectionGeneration: transport.authority.connection, registeringLink: false)
            .claiming3D(from: source.title, catalogueTitle: selection.media.title)
        try await requireHistoryPlaybackFilters(source, resolved: stream)
        if let privacy = selection.scopedPrivacy, try await settingsManager.playbackTrackingAuthority() != privacy {
            throw CancellationError()
        }
        var player = PlayerSessionRequest(stream: stream, mediaTitle: selection.media.title,
            mediaId: selection.media.id, tmdbId: selection.media.tmdbId,
            episodeId: episode?.id, episodeDisplayTitle: episode?.displayTitle,
            episodeDetails: episode.map(PlayerEpisodeDetails.init))
        player.playbackScope = .serverHistory
        // Change only the local start. Either choice still verifies the real
        // bookmark and retains its compare-and-save receipt.
        player.initialServerResume = start == .startOver ? 0 : selection.entry.position
        player.serverProgressCheckpoint = confirmed
        player.historyPlaybackLink = .init(authority: selection.authority, scopedPrivacy: selection.scopedPrivacy,
                                           original: stream)
        let playbackCatalog: YAWFDetailResumeCatalog?
        if let catalog = selection.detailCatalog {
            playbackCatalog = catalog
        } else if let tmdb = selection.media.tmdbId,
           let imdb = IMDbIdentifierPolicy.appScopedID(in: selection.media.id),
                  type == .series {
            playbackCatalog = .init(verified: .init(id: imdb, type: type, title: selection.media.title,
                year: nil, posterPath: nil, backdropPath: nil, tmdbId: tmdb))
        } else {
            playbackCatalog = nil
        }
        if let episode, episode.seasonNumber > 0, let catalog = playbackCatalog, catalog.imdbID != nil,
           let privacy = try? await settingsManager.playbackTrackingAuthority(),
           selection.scopedPrivacy == nil || selection.scopedPrivacy == privacy {
            player.playingHistoryEpisode = .init(episode: episode, authority: selection.authority, privacy: privacy,
                catalog: catalog, title: selection.media.title)
        }
        try Task.checkCancellation()
        return player
    }

    func renewHistoryPlaybackLink(_ link: YAWFHistoryPlaybackLink, from stale: StreamInfo,
                                  context: StreamRecoveryContext) async throws -> StreamInfo {
        guard link.permits(stale),
              PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0) == .renewReadyLink(context),
              context.effectiveResolutionAuthority == .yawfStream,
              let provider = context.resolvedDebridServiceType, provider == context.preferredService else {
            throw YAWFHistoryResumeError.sourceUnavailable
        }
        let transport = try await historyResumeTransport(link.authority)
        func checkPrivacy() async throws {
            if let privacy = link.scopedPrivacy, try await settingsManager.playbackTrackingAuthority() != privacy {
                throw CancellationError()
            }
        }
        try await checkPrivacy()
        _ = try await checkHistoryResumeIdentity(transport)
        try await checkPrivacy()
        let body = ResolveRequest(infoHash: context.infoHash, preferredService: provider.rawValue,
            mediaId: context.mediaID, mediaType: context.mediaType?.rawValue,
            season: context.seasonNumber, episode: context.episodeNumber)
        let resolved = try await requestHistoryReadyStream(body, transport: transport)
        _ = try await checkHistoryResumeIdentity(transport)
        try await checkPrivacy()
        try Task.checkCancellation()
        guard transport.authority.connection == translationConsentID, activeConfiguration == transport.configuration,
              csrfToken == transport.csrf,
              cookieHeader(for: transport.configuration.serverURL, configuration: transport.configuration) == transport.cookie else {
            throw YAWFCatalogError.connectionChanged
        }
        // A replacement link is not permission to choose a new cut or
        // adopt another viewer's newer position. Keep the accepted clock.
        let renewed = try makeStreamInfo(from: resolved, configuration: transport.configuration,
            infoHash: context.infoHash, preferredService: provider, mediaID: context.mediaID, mediaType: context.mediaType,
            seasonNumber: context.seasonNumber, episodeNumber: context.episodeNumber, readyOnly: true,
            connectionGeneration: transport.authority.connection, registeringLink: false)
        guard PlayerStreamLinkRecovery.isSameReadyFile(at: renewed, replacing: stale, context: context) else {
            throw YAWFHistoryResumeError.sourceUnavailable
        }
        return renewed
    }

    private func requestHistoryReadyStream(_ body: ResolveRequest, transport: HistoryResumeTransport) async throws -> ResolvedStream {
        var request = URLRequest(url: apiURL(["api", "streams", "resolve-ready"], configuration: transport.configuration))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body.providerRequest)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        do {
            let bytes = try await performHistoryResumeRequest(request, transport: transport)
            return try decode(ResolveResponse.self, from: bytes).stream
        } catch YAWFStreamError.server(409, _) {
            throw YAWFHistoryResumeError.sourceUnavailable
        } catch YAWFStreamError.server(404, _) {
            throw YAWFHistoryResumeError.readyRouteUnavailable
        }
    }

    func saveHistoryProgress(_ sample: YAWFHistoryProgressSample, checkpoint: YAWFHistoryProgressCheckpoint)
        async throws -> YAWFHistoryProgressFeedback {
        struct Save: Encodable {
            let revision: String
            let progressSeconds: Double
            let durationSeconds: Double
        }
        struct Receipt: Decodable {
            let saved: Bool
            let progressSeconds: Double
            let durationSeconds: Double
        }
        let transport = try await historyResumeTransport(checkpoint.authority)
        if try await settingsManager.getBool(key: SettingsKeys.guestModeEnabled) { return .trackingDisabled }
        _ = try await checkHistoryResumeIdentity(transport)
        var components = URLComponents(url: apiURL(historyProgressPath(for: checkpoint.key),
            configuration: transport.configuration), resolvingAgainstBaseURL: false)
        components?.queryItems = historyEpisodeQuery(for: checkpoint.key)
        guard let url = components?.url else { throw YAWFStreamError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(Save(revision: checkpoint.revision,
            progressSeconds: sample.position, durationSeconds: sample.duration))
        let bytes: Data
        do {
            // The server checks the viewer and row revision inside its write
            // transaction. Never replay this write on a new session or route.
            bytes = try await performHistoryResumeRequest(request, transport: transport, requiresTracking: true)
        } catch ProgressTrackingDisabled.cancelledWrite {
            return .trackingDisabled
        } catch YAWFStreamError.server(409, _) {
            return .conflict
        } catch YAWFStreamError.server(422, _) {
            return .runtimeMismatch
        }
        let receipt = try decode(Receipt.self, from: bytes)
        guard receipt.saved, receipt.progressSeconds == sample.position,
              receipt.durationSeconds == sample.duration else { throw YAWFStreamError.invalidResponse }
        return .saved
    }

    /// Only a previously admitted, unstarted successor may create history.
    /// Find the server's compare-and-create capability after playback so an
    /// older or slow server cannot delay startup. Never use the legacy upsert.
    func saveFirstHistoryProgress(_ sample: YAWFHistoryProgressSample, episode: YAWFPlayingHistoryEpisode)
        async throws -> YAWFHistoryProgressFeedback {
        struct Offer: Decodable {
            let revision: String?
            private enum CodingKeys: CodingKey { case revision }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                revision = try fields.decode(String?.self, forKey: .revision)
            }
        }
        struct Save: Encodable {
            let revision: String
            let progressSeconds: Double
            let durationSeconds: Double
            let title: String
            let year: Int?
            let posterPath: String?
            let backdropPath: String?
        }
        struct Receipt: Decodable {
            let saved: Bool
            let progressSeconds: Double
            let durationSeconds: Double
        }
        guard let preview = episode.firstPlayPreview, let imdb = episode.catalog.imdbID,
              sample.position >= 0.75 else { throw YAWFHistoryResumeError.sourceUnavailable }
        guard try await settingsManager.playbackTrackingAuthority() == episode.privacy else { return .trackingDisabled }
        let transport = try await historyResumeTransport(episode.authority)
        _ = try await checkHistoryResumeIdentity(transport, needsUnrestrictedProfile: true)
        let path = ["api", "history", imdb, "conditional-start"]
        let query = [URLQueryItem(name: "tmdbId", value: String(episode.catalog.tmdbID)),
                     URLQueryItem(name: "episodeId", value: episode.episode.id)]
        do {
            let bytes = try await historyResumeRead(path, query: query, transport: transport)
            let offer = try decode(Offer.self, from: bytes)
            guard let revision = offer.revision else { return .conflict }
            guard revision.utf8.count == 64, revision.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { throw YAWFStreamError.invalidResponse }
            let verified = try await verifyPlaybackCatalog(episode.catalog, title: preview.title, transport: transport)
            guard let media = verified.media else { throw YAWFStreamError.invalidResponse }
            var components = URLComponents(url: apiURL(path, configuration: transport.configuration),
                                            resolvingAgainstBaseURL: false)
            components?.queryItems = query
            guard let url = components?.url else { throw YAWFStreamError.invalidResponse }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
            request.httpBody = try JSONEncoder().encode(Save(revision: revision, progressSeconds: sample.position,
                durationSeconds: sample.duration, title: String(media.title.prefix(300)), year: media.year,
                posterPath: media.posterPath, backdropPath: media.backdropPath))
            let accepted = try await performHistoryResumeRequest(request, transport: transport,
                trackingEpoch: episode.privacy)
            let receipt = try decode(Receipt.self, from: accepted)
            guard receipt.saved, receipt.progressSeconds == sample.position,
                  receipt.durationSeconds == sample.duration else { throw YAWFStreamError.invalidResponse }
            return .saved
        } catch ProgressTrackingDisabled.cancelledWrite {
            return .trackingDisabled
        } catch YAWFStreamError.server(404, _) {
            return .firstPlayUnavailable
        } catch YAWFStreamError.server(409, _) {
            return .conflict
        }
    }

    private struct HistoryResumeTransport: Sendable {
        let authority: YAWFHistoryAuthority
        let configuration: YAWFStreamConfiguration
        let cookie: String
        let csrf: String
    }

    private func historyResumeTransport(_ authority: YAWFHistoryAuthority) async throws -> HistoryResumeTransport {
        let saved = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        guard authority.connection == translationConsentID, saved == activeConfiguration,
              let cookie = cookieHeader(for: saved.serverURL, configuration: saved), let csrfToken else {
            throw YAWFCatalogError.connectionChanged
        }
        return .init(authority: authority, configuration: saved, cookie: cookie, csrf: csrfToken)
    }

    private func checkedHistoryProfile(_ transport: HistoryResumeTransport) async throws -> ProfileSessionResponse {
        do {
            return try await watchlistIdentity(transport)
        } catch YAWFWatchlistError.changed {
            throw YAWFCatalogError.connectionChanged
        }
    }

    private func checkHistoryResumeIdentity(_ transport: HistoryResumeTransport, needsUnrestrictedProfile: Bool = false)
        async throws -> YAWFServerIdentity {
        if needsUnrestrictedProfile {
            let checked = try await checkedHistoryProfile(transport)
            guard checked.canEditWatchlist else { throw YAWFCatalogError.accessDenied }
            return checked.identity.session
        }
        let bytes = try await historyResumeRead(["api", "auth", "session"], transport: transport)
        let identity = try decode(IdentityResponse.self, from: bytes)
        try identity.session.validate()
        let expected = transport.authority
        guard identity.authority == expected.session, identity.session.profileId == expected.profileID,
              identity.session.role == expected.role else { throw YAWFCatalogError.connectionChanged }
        return identity.session
    }

    private struct ExactHistoryResponse: Decodable {
        let item: YAWFViewingHistory.Payload.Item?
        let revision: String?
    }

    private enum HistoryCheckpointRoute: Equatable { case detect, conditional, legacy }

    private func checkResumeHistory(_ entry: YAWFViewingHistory.Entry, identity: YAWFServerIdentity,
                                    transport: HistoryResumeTransport, scopedPrivacy: PlaybackTrackingAuthority?,
                                    detailCatalog: YAWFDetailResumeCatalog? = nil,
                                    route: HistoryCheckpointRoute = .detect) async throws -> YAWFHistoryProgressCheckpoint? {
        guard let scopedPrivacy else {
            return try await checkHistoryCheckpoint(entry, identity: identity, transport: transport, route: route)
        }
        guard try await settingsManager.playbackTrackingAuthority() == scopedPrivacy else { throw CancellationError() }
        // Home and Search offer the current catalog position, not an
        // explicitly selected raw History row. Mac and VPStudio can update
        // separate rows. Read the other exact key in parallel with the
        // original check, without pulling or scanning the history list.
        async let alias: Void = checkAlternateCatalogCheckpoints(entry, transport: transport,
            privacy: scopedPrivacy, detailCatalog: detailCatalog)
        let checkpoint = try await checkHistoryCheckpoint(entry, identity: identity, transport: transport, route: route)
        try await alias
        try Task.checkCancellation()
        guard try await settingsManager.playbackTrackingAuthority() == scopedPrivacy else { throw CancellationError() }
        return checkpoint
    }

    private func checkAlternateCatalogCheckpoints(_ entry: YAWFViewingHistory.Entry,
                                                  transport: HistoryResumeTransport,
                                                  privacy: PlaybackTrackingAuthority,
                                                  detailCatalog: YAWFDetailResumeCatalog?) async throws {
        let tmdb = detailCatalog?.tmdbID ?? MetadataProviderIdentifierPolicy.tmdbID(from: entry.id.media)
        let keys: [YAWFViewingHistory.Entry.Key]
        if let tmdb, let display = entry.guideEpisodeID(tmdbID: tmdb) {
            // Include the current media ID: a newer sibling may be stored
            // under the same title. Only the precise active key is excluded.
            let mediaIDs = detailCatalog?.mediaIDs ?? [entry.id.media, entry.alternateCatalogCheckpointKey?.media].compactMap { $0 }
            keys = mediaIDs.map { .init(media: $0, episode: display) }
        } else {
            keys = detailCatalog?.mediaIDs.map { .init(media: $0, episode: entry.id.episode) }
                ?? entry.alternateCatalogCheckpointKey.map { [$0] } ?? []
        }
        for key in keys {
            guard try await settingsManager.playbackTrackingAuthority() == privacy else { throw CancellationError() }
            let replies = try await historyEpisodeReplies(for: key, tmdbID: tmdb ?? 0, excluding: entry.id, transport: transport)
            for (requested, bytes) in replies {
                try checkAlternateCatalogCheckpoint(entry, key: requested, bytes: bytes)
            }
        }
    }

    private func checkAlternateCatalogCheckpoint(_ entry: YAWFViewingHistory.Entry, key: YAWFViewingHistory.Entry.Key,
                                                 bytes: Data) throws {
        let exact = try decode(ExactHistoryResponse.self, from: bytes)
        guard let item = exact.item else { return }
        guard let alias = try YAWFViewingHistory.validatedEntries([item], limit: 1).first,
              alias.id == key else { throw YAWFStreamError.invalidResponse }
        // The legacy movie key can share its numeric ID with a series.
        // A row without matching type cannot displace a verified movie.
        if entry.type == .movie, key.media.hasPrefix("tmdb-"), alias.type != .movie { return }
        guard alias.type == entry.type else { throw YAWFStreamError.invalidResponse }
        // Only a validated zero-progress queue for this exact episode can
        // coexist with the live position. A reset or newer seek still wins.
        if alias.queuedNext, entry.canChooseResumeSource,
           let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: alias.id.media),
           let episode = alias.guideEpisodeID(tmdbID: tmdb),
           entry.guideEpisodeID(tmdbID: tmdb) == episode { return }
        if alias.watchedAt > entry.watchedAt
            || (alias.watchedAt == entry.watchedAt
                && (alias.position != entry.position || alias.duration != entry.duration || alias.completed != entry.completed)) {
            throw YAWFHistoryResumeError.checkpointChanged
        }
    }

    private func checkHistoryCheckpoint(_ entry: YAWFViewingHistory.Entry, identity: YAWFServerIdentity,
                                        transport: HistoryResumeTransport, route: HistoryCheckpointRoute = .detect)
        async throws -> YAWFHistoryProgressCheckpoint? {
        let query = historyEpisodeQuery(for: entry.id) ?? []
        func readLegacy() async throws -> Data {
            try await historyResumeRead(["api", "history", entry.id.media], query: query, transport: transport)
        }
        let bytes: Data
        let conditional: Bool
        if route == .legacy {
            bytes = try await readLegacy()
            conditional = false
        } else {
            do {
                bytes = try await historyResumeRead(historyProgressPath(for: entry.id), query: query, transport: transport)
                conditional = true
            } catch YAWFStreamError.server(404, _) {
                // Detect once per sheet. A previously proven conditional row
                // must not lose its revision check during the same handoff.
                guard route == .detect else { throw YAWFHistoryResumeError.checkpointChanged }
                bytes = try await readLegacy()
                conditional = false
            }
        }
        let exact = try decode(ExactHistoryResponse.self, from: bytes)
        guard let item = exact.item,
              let current = try YAWFViewingHistory(identity: identity, authority: transport.authority,
                                                    payload: .init(items: [item])).entries.first,
              current.id == entry.id, current.watchedAt == entry.watchedAt, current.position == entry.position,
              current.duration == entry.duration, current.type == entry.type,
              current.canChooseResumeSource else { throw YAWFHistoryResumeError.checkpointChanged }
        guard conditional else { return nil }
        guard let revision = exact.revision, revision.utf8.count == 64, revision.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }) else { throw YAWFStreamError.invalidResponse }
        return .init(authority: transport.authority, key: entry.id, revision: revision)
    }

    private func historyProgressPath(for key: YAWFViewingHistory.Entry.Key) -> [String] {
        ["api", "history", key.media, "conditional-progress"]
    }

    private func historyEpisodeQuery(for key: YAWFViewingHistory.Entry.Key) -> [URLQueryItem]? {
        key.episode.map { [URLQueryItem(name: "episodeId", value: $0)] }
    }

    private func historyResumeRead(_ path: [String], query: [URLQueryItem] = [],
                                   transport: HistoryResumeTransport) async throws -> Data {
        var components = URLComponents(url: apiURL(path, configuration: transport.configuration), resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw YAWFStreamError.invalidResponse }
        return try await performHistoryResumeRequest(URLRequest(url: url), transport: transport)
    }

    private enum ProgressTrackingDisabled: Error { case cancelledWrite }

    private func performHistoryResumeRequest(_ request: URLRequest, transport: HistoryResumeTransport,
                                             requiresTracking: Bool = false, trackingEpoch: PlaybackTrackingAuthority? = nil,
                                             maximumBytes: Int = 2 * 1_024 * 1_024) async throws -> Data {
        func verify() async throws {
            let current = try await historyResumeTransport(transport.authority)
            guard current.configuration == transport.configuration,
                  current.cookie == transport.cookie, current.csrf == transport.csrf else {
                throw YAWFCatalogError.connectionChanged
            }
        }
        if requiresTracking, try await settingsManager.getBool(key: SettingsKeys.guestModeEnabled) {
            throw ProgressTrackingDisabled.cancelledWrite
        }
        try await verify()
        if let trackingEpoch, try await settingsManager.playbackTrackingAuthority() != trackingEpoch {
            throw ProgressTrackingDisabled.cancelledWrite
        }
        await beforeSendingChange?(request)
        try Task.checkCancellation()
        let bytes: Data
        do {
            bytes = try await perform(request, configuration: transport.configuration,
                maximumBytes: maximumBytes, redirectPolicy: .never)
        } catch YAWFStreamError.server(401, _) {
            throw YAWFCatalogError.sessionExpired
        } catch YAWFStreamError.server(403, _) {
            throw YAWFCatalogError.accessDenied
        }
        try await verify()
        return bytes
    }

    private func readyHistoryProvider(_ row: TorrentResult) -> DebridServiceType? {
        guard row.resolutionAuthority == .yawfStream, row.cacheAvailability == .cached,
              let provider = row.readyPlaybackServiceName else { return nil }
        return DebridServiceType(rawValue: provider)
    }

    private func readyHistoryChoices(_ data: Data, requestedEpisode: EpisodePlaybackCoordinate?) async throws -> YAWFReadyVersions {
        var hashes = Set<String>()
        let rows = try sourceRows(data, requestedEpisode: requestedEpisode)
        let ready = rows.filter { row in
            readyHistoryProvider(row) != nil && hashes.insert(row.infoHash).inserted
        }
        let preferences = try await PlayerSourcePreferences.load(settings: settingsManager)
        try Task.checkCancellation()
        let admitted = preferences.rankedForAutomaticPlayback(ready)
        // Apply the user's limits before the display cap. A long list of 4K
        // files must not displace the first matching Data Saver version.
        // The packaged Mac server reports cachedOn without guaranteeing a
        // transfer-free resolve. A cache hint is not permission to start one.
        let unverified = ready.isEmpty && rows.contains {
            $0.cacheAvailability == .unknown && $0.cachedOnService.flatMap(DebridServiceType.init(rawValue:)) != nil
        }
        return .init(choices: Array(admitted.prefix(40)), hiddenByFilters: ready.count - admitted.count,
                     hasUnverifiedCacheHint: unverified)
    }

    private func requireHistoryPlaybackFilters(_ source: TorrentResult, resolved: StreamInfo? = nil) async throws {
        let filters = try await SourceFilterOptions.load(settings: settingsManager)
        guard SourceFilterPolicy.shouldKeep(source, options: filters),
              resolved.map({ SourceFilterPolicy.shouldKeepResolved($0, options: filters) }) ?? true
        else { throw SourceFilterError.excluded }
    }

    private func verifyPlaybackCatalog(_ catalog: YAWFDetailResumeCatalog, title: String,
                                       transport: HistoryResumeTransport) async throws -> YAWFWatchlist.Preview {
        let preview = MediaPreview(id: catalog.imdbID ?? "tmdb-\(catalog.tmdbID)", type: catalog.type,
                                   title: title, tmdbId: catalog.tmdbID)
        let verified: YAWFWatchlist.Preview
        do { verified = try await verifyWatchlistTitle(preview, transport: transport) }
        catch YAWFWatchlistError.unsupportedTitle { throw YAWFHistoryResumeError.checkpointChanged }
        guard YAWFDetailResumeCatalog(verified: verified) == catalog else { throw YAWFHistoryResumeError.checkpointChanged }
        return verified
    }

    func catalogResponse(_ endpoint: YAWFCatalogEndpoint, generation: UUID) async throws -> Data {
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        guard generation == translationConsentID, activeConfiguration == configuration else {
            throw YAWFCatalogError.connectionChanged
        }
        do {
            try await authenticateIfNeeded(configuration: configuration, generation: generation)
        } catch YAWFStreamError.signInRequired {
            throw YAWFCatalogError.sessionExpired
        }
        try Task.checkCancellation()
        guard generation == translationConsentID, activeConfiguration == configuration,
              let cookies = cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFCatalogError.connectionChanged
        }
        let base = apiURL(endpoint.path, configuration: configuration)
        guard var url = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw YAWFStreamError.invalidResponse
        }
        url.queryItems = endpoint.query
        guard let destination = url.url else { throw YAWFStreamError.invalidResponse }
        var request = URLRequest(url: destination)
        if case .calendarEpisodes(let series) = endpoint {
            guard !series.isEmpty, series.count <= YAWFReleaseCalendar.maximumSeriesPerRequest,
                  let csrfToken else { throw YAWFStreamError.invalidResponse }
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(csrfToken, forHTTPHeaderField: "x-csrf-token")
            request.httpBody = try JSONEncoder().encode(YAWFCalendarEpisodeRequest(series: series))
        }
        let experienceRead: UInt64?
        if case .catalogIdentity = endpoint, !isMutatingViewingProfiles {
            experienceRevision &+= 1
            experienceRead = experienceRevision
        } else {
            experienceRead = nil
        }
        let bytes: Data
        do {
            // Do not retry this query under a newly authenticated session.
            // The browser obtains a fresh capability before an explicit retry.
            bytes = try await perform(request, configuration: configuration,
                maximumBytes: 2 * 1_024 * 1_024, redirectPolicy: .never)
        } catch let error as YAWFStreamError {
            if case .server(let status, _) = error {
                if status == 401 { throw YAWFCatalogError.sessionExpired }
                if status == 403 { throw YAWFCatalogError.accessDenied }
            }
            throw error
        }
        let saved = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        guard saved == configuration, generation == translationConsentID, activeConfiguration == configuration,
              cookies == cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFCatalogError.connectionChanged
        }
        if experienceRead == experienceRevision {
            experienceFeed.publish(try? profileExperience(bytes, generation: generation))
        }
        return bytes
    }

    private func authenticateIfNeeded(configuration: YAWFStreamConfiguration, generation: UUID) async throws {
        guard explicitConnectionTest == nil, generation == translationConsentID,
              activeConfiguration == configuration else { throw YAWFCatalogError.connectionChanged }
        guard csrfToken == nil else { return }
        if let pending = catalogAuthentication, pending.generation == generation {
            return try await pending.work.value
        }
        let work = Task { try await openSavedSession(configuration) }
        catalogAuthentication = (generation, work)
        defer { if catalogAuthentication?.generation == generation { catalogAuthentication = nil } }
        try await work.value
    }

    /// Read the roster only under a confirmed administrative identity and
    /// verify that same identity again before handing the rows to Settings.
    func serverAccounts() async throws -> YAWFServerAccounts {
        do {
            let connection = try await activeSourceConnection()
            let configuration = connection.configuration
            func verifyConnection() async throws {
                let saved = try? await YAWFStreamConfiguration.load(from: settingsManager)
                try verifySourceConnection(connection)
                guard saved == configuration, profileTransition == nil,
                      let cookie = connection.cookie,
                      cookie == cookieHeader(for: configuration.serverURL, configuration: configuration) else {
                    throw YAWFServerAccountsError.connectionChanged
                }
            }
            func read<Value: Decodable>(_ path: [String], as type: Value.Type) async throws -> Value {
                try await verifyConnection()
                var request = URLRequest(url: apiURL(path, configuration: configuration))
                request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
                let data = try await perform(request, configuration: configuration,
                    maximumBytes: YAWFServerReportPolicy.maximumBytes, redirectPolicy: .never)
                try await verifyConnection()
                return try decode(type, from: data)
            }
            let identityPath = ["api", "auth", "session"]
            let initial = try await read(identityPath, as: ProfileSessionResponse.self)
            try initial.identity.session.validate()
            guard let authority = initial.identity.authority, authority.isComplete else {
                throw YAWFServerAccountsError.invalidData
            }
            var roster: YAWFServerAccounts.Payload?
            if initial.identity.session.role.canAdminister,
               initial.rules.isKid == false, initial.rules.maturityMax == nil {
                roster = try await read(["api", "profiles"], as: YAWFServerAccounts.Payload.self)
                let current = try await read(identityPath, as: ProfileSessionResponse.self)
                guard current.identity.authority == authority, current.rules == initial.rules,
                      current.identity.session == initial.identity.session else {
                    throw YAWFServerAccountsError.connectionChanged
                }
            }
            return try .init(serverName: configuration.serverURL.host ?? "Configured server",
                             identity: initial.identity.session, roster: roster,
                             creationAuthority: roster == nil ? nil
                                 : .init(connection: connection.generation, session: authority),
                             usesSecureTransport: configuration.serverURL.scheme == "https")
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as YAWFServerAccountsError {
            throw error
        } catch let error as YAWFStreamError {
            switch error {
            case .notEnabled, .invalidServerURL, .insecureHTTPRequiresOptIn, .insecureHTTPLocalOnly:
                throw YAWFServerAccountsError.notConfigured
            case .sourceReconnectRequired, .setupRequired, .credentialsRequired, .twoFactorCodeRequired,
                 .signInRequired, .invalidTwoFactorCode, .server(401, _):
                throw YAWFServerAccountsError.reconnectRequired
            case .server(403, _):
                throw YAWFServerAccountsError.accessDenied
            case .server(let status, _) where [404, 405, 501].contains(status):
                throw YAWFServerAccountsError.unsupported
            case .invalidResponse:
                throw YAWFServerAccountsError.invalidData
            default:
                throw YAWFServerAccountsError.unavailable
            }
        } catch YAWFViewingProfilesError.switching {
            throw YAWFServerAccountsError.connectionChanged
        } catch {
            throw YAWFServerAccountsError.unavailable
        }
    }

    /// Submit only on the exact authenticated server that supplied the visible
    /// roster. A canceled or interrupted POST is never retried automatically.
    func createServerAccount(_ draft: YAWFServerAccountDraft,
                             from snapshot: YAWFServerAccounts) async throws -> YAWFCreatedServerAccount {
        guard !isMutatingServerAccount else { throw YAWFServerAccountCreationError.inProgress }
        guard let authority = snapshot.creationAuthority, snapshot.showsRoster,
              authority.connection == translationConsentID, profileTransition == nil,
              let configuration = activeConfiguration, let token = csrfToken,
              let cookie = cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFServerAccountCreationError.connectionChanged
        }
        let submission = try draft.submission(under: snapshot.identity.role)
        guard !snapshot.entries.contains(where: { $0.username?.lowercased() == submission.username }) else {
            throw YAWFServerAccountCreationError.alreadyExists
        }
        isMutatingServerAccount = true
        defer { isMutatingServerAccount = false }
        let connection = SourceConnection(configuration: configuration, generation: authority.connection, cookie: cookie)
        var attempted = false
        var receivedReply = false

        func verifyConnection() async throws {
            let saved = try? await YAWFStreamConfiguration.load(from: settingsManager)
            try Task.checkCancellation()
            guard saved == configuration, profileTransition == nil, csrfToken == token,
                  cookieHeader(for: configuration.serverURL, configuration: configuration) == cookie else {
                throw YAWFServerAccountCreationError.connectionChanged
            }
            try verifySourceConnection(connection)
        }
        func read<Value: Decodable>(_ path: [String], as type: Value.Type) async throws -> Value {
            try await verifyConnection()
            var request = URLRequest(url: apiURL(path, configuration: configuration))
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            let data = try await perform(request, configuration: configuration,
                maximumBytes: YAWFServerReportPolicy.maximumBytes, redirectPolicy: .never)
            try await verifyConnection()
            return try decode(type, from: data)
        }
        func verifyIdentity() async throws {
            let fresh = try await read(["api", "auth", "session"], as: ProfileSessionResponse.self)
            try fresh.identity.session.validate()
            guard fresh.identity.authority == authority.session, fresh.identity.session == snapshot.identity,
                  fresh.identity.session.role.canAdminister, fresh.rules.isKid == false,
                  fresh.rules.maturityMax == nil else { throw YAWFServerAccountCreationError.connectionChanged }
        }

        do {
            try await verifyIdentity()
            var request = URLRequest(url: apiURL(["api", "profiles"], configuration: configuration))
            request.httpMethod = "POST"
            request.setValue(token, forHTTPHeaderField: "x-csrf-token")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            request.httpBody = try JSONEncoder().encode(submission)
            try await verifyConnection()
            attempted = true
            let data = try await perform(request, configuration: configuration,
                maximumBytes: 16_384, redirectPolicy: .never)
            receivedReply = true
            struct Reply: Decodable { let profile: YAWFServerAccounts.Entry }
            let reply = try decode(Reply.self, from: data)
            guard submission.matches(reply.profile),
                  !snapshot.entries.contains(where: { $0.id == reply.profile.id }) else {
                throw YAWFServerAccountCreationError.unconfirmed
            }
            try await verifyIdentity()
            let roster = try await read(["api", "profiles"], as: YAWFServerAccounts.Payload.self)
            try await verifyIdentity()
            let directory = try YAWFServerAccounts(serverName: snapshot.serverName, identity: snapshot.identity,
                roster: roster, creationAuthority: authority, usesSecureTransport: snapshot.usesSecureTransport)
            guard let added = directory.entries.first(where: { $0.id == reply.profile.id }),
                  submission.matches(added) else { throw YAWFServerAccountCreationError.unconfirmed }
            return .init(account: added, directory: directory)
        } catch YAWFStreamError.server(let status, _) where !receivedReply && [401, 403].contains(status) {
            throw YAWFServerAccountCreationError.accessDenied
        } catch YAWFStreamError.server(let status, _) where attempted && !receivedReply && [404, 405, 501].contains(status) {
            throw YAWFServerAccountCreationError.unsupported
        } catch YAWFStreamError.server(409, _) where attempted && !receivedReply {
            throw YAWFServerAccountCreationError.alreadyExists
        } catch {
            if attempted { throw YAWFServerAccountCreationError.unconfirmed }
            if error is CancellationError { throw CancellationError() }
            throw (error as? YAWFServerAccountCreationError) ?? .unavailable
        }
    }

    /// Change only the reviewed presentation fields, then re-read the same
    /// account. A lost reply is ambiguous and must never trigger a retry.
    func editServerAccount(_ edit: YAWFServerAccountEdit, from snapshot: YAWFServerAccounts) async throws -> YAWFServerAccounts {
        guard snapshot.canEdit(edit.original) else { throw YAWFServerAccountEditError.accessDenied }
        let identity = snapshot.identity
        let expected = YAWFServerIdentity(username: identity.username,
            displayName: edit.original.id == identity.profileId ? edit.displayName : identity.displayName,
            profileId: identity.profileId, role: identity.role)
        return try await mutateServerAccount(from: snapshot, path: [edit.original.id], method: "PATCH",
            body: JSONEncoder().encode(edit.patch), expectedIdentity: expected,
            stillMatches: { $0.canEdit(edit.original) }, verified: { directory in
                directory.entries.first { $0.id == edit.original.id }.map(edit.matches) == true
            })
    }

    /// Roles belong to a login, so verify every profile it owns, not just
    /// the profile used by the server's route.
    func changeServerAccountRole(_ change: YAWFServerAccountRoleChange, from snapshot: YAWFServerAccounts) async throws
        -> YAWFServerAccounts {
        guard change.stillMatches(snapshot) else { throw YAWFServerAccountEditError.accessDenied }
        struct Body: Encodable { let role: String }
        return try await mutateServerAccount(from: snapshot, path: [change.original.id, "role"], method: "POST",
            body: JSONEncoder().encode(Body(role: change.role.rawValue)), expectedIdentity: snapshot.identity,
            expectedRole: change.role, stillMatches: change.stillMatches, verified: change.verified)
    }

    private func mutateServerAccount(from snapshot: YAWFServerAccounts, path: [String], method: String,
                                     body: Data, expectedIdentity: YAWFServerIdentity, expectedRole: YAWFServerRole? = nil,
                                     stillMatches: (YAWFServerAccounts) -> Bool,
                                     verified: (YAWFServerAccounts) -> Bool) async throws -> YAWFServerAccounts {
        guard !isMutatingServerAccount else { throw YAWFServerAccountEditError.inProgress }
        guard let authority = snapshot.creationAuthority else { throw YAWFServerAccountEditError.accessDenied }
        guard authority.connection == translationConsentID, profileTransition == nil,
              let configuration = activeConfiguration, let token = csrfToken,
              let cookie = cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFServerAccountEditError.connectionChanged
        }
        isMutatingServerAccount = true
        defer { isMutatingServerAccount = false }
        let connection = SourceConnection(configuration: configuration, generation: authority.connection, cookie: cookie)
        let oldIdentity = snapshot.identity
        let rosterPath = ["api", "profiles"]
        var attempted = false
        var receivedReply = false

        func verifyConnection() async throws {
            let saved = try? await YAWFStreamConfiguration.load(from: settingsManager)
            try Task.checkCancellation()
            guard saved == configuration, profileTransition == nil, csrfToken == token,
                  cookieHeader(for: configuration.serverURL, configuration: configuration) == cookie else {
                throw YAWFServerAccountEditError.connectionChanged
            }
            try verifySourceConnection(connection)
        }
        func read<Value: Decodable>(_ path: [String], as type: Value.Type) async throws -> Value {
            try await verifyConnection()
            var request = URLRequest(url: apiURL(path, configuration: configuration))
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            let data = try await perform(request, configuration: configuration,
                maximumBytes: YAWFServerReportPolicy.maximumBytes, redirectPolicy: .never)
            try await verifyConnection()
            return try decode(type, from: data)
        }
        func verifyIdentity(_ expected: YAWFServerIdentity) async throws {
            let fresh = try await read(["api", "auth", "session"], as: ProfileSessionResponse.self)
            try fresh.identity.session.validate()
            guard fresh.identity.authority == authority.session, fresh.identity.session == expected,
                  fresh.identity.session.role.canAdminister, fresh.rules.isKid == false,
                  fresh.rules.maturityMax == nil else { throw YAWFServerAccountEditError.connectionChanged }
        }
        func directory(_ roster: YAWFServerAccounts.Payload, identity: YAWFServerIdentity) throws -> YAWFServerAccounts {
            try .init(serverName: snapshot.serverName, identity: identity, roster: roster, creationAuthority: authority,
                      usesSecureTransport: snapshot.usesSecureTransport)
        }

        do {
            try await verifyIdentity(oldIdentity)
            let roster = try await read(rosterPath, as: YAWFServerAccounts.Payload.self)
            let before = try directory(roster, identity: oldIdentity)
            guard stillMatches(before) else { throw YAWFServerAccountEditError.accountChanged }
            try await verifyIdentity(oldIdentity)
            var request = URLRequest(url: apiURL(rosterPath + path, configuration: configuration))
            request.httpMethod = method
            request.setValue(token, forHTTPHeaderField: "x-csrf-token")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            request.httpBody = body
            try await verifyConnection()
            attempted = true
            let data = try await perform(request, configuration: configuration, maximumBytes: 16_384, redirectPolicy: .never)
            receivedReply = true
            struct Reply: Decodable { let ok: Bool; let role: YAWFServerRole? }
            let reply = try decode(Reply.self, from: data)
            guard reply.ok, expectedRole == nil || reply.role == expectedRole else {
                throw YAWFServerAccountEditError.unconfirmed
            }
            try await verifyIdentity(expectedIdentity)
            let updated = try await read(rosterPath, as: YAWFServerAccounts.Payload.self)
            try await verifyIdentity(expectedIdentity)
            let after = try directory(updated, identity: expectedIdentity)
            guard verified(after) else { throw YAWFServerAccountEditError.unconfirmed }
            return after
        } catch YAWFStreamError.server(let status, _) where !receivedReply && [401, 403].contains(status) {
            throw YAWFServerAccountEditError.accessDenied
        } catch YAWFStreamError.server(let status, _) where attempted && !receivedReply && [404, 405, 501].contains(status) {
            throw YAWFServerAccountEditError.unsupported
        } catch {
            if attempted { throw YAWFServerAccountEditError.unconfirmed }
            if error is CancellationError { throw CancellationError() }
            if error as? YAWFCatalogError == .connectionChanged { throw YAWFServerAccountEditError.connectionChanged }
            throw (error as? YAWFServerAccountEditError) ?? .unavailable
        }
    }

    /// Only redacted effective credentials are returned by this endpoint.
    func serverProfileCredentials() async throws -> YAWFProfileCredentials {
        do {
            let connection = try await activeSourceConnection()
            return try await readProfileCredentials(connection: connection)
        } catch {
            throw Self.profileCredentialFailure(error)
        }
    }

    func changeYAWFCredential(_ change: YAWFProfileCredentialChange, value: String?,
                              from snapshot: YAWFProfileCredentials) async throws -> YAWFProfileCredentials {
        guard !isMutatingYAWFCredential else { throw YAWFProfileCredentialError.inProgress }
        guard snapshot.authority.connection == translationConsentID, let configuration = activeConfiguration,
              profileTransition == nil, let token = csrfToken,
              let cookie = cookieHeader(for: configuration.serverURL, configuration: configuration)
        else { throw YAWFProfileCredentialError.connectionChanged }
        guard snapshot.usesHTTPS, configuration.serverURL.scheme == "https" else { throw YAWFProfileCredentialError.requiresHTTPS }
        guard snapshot.row(for: change.row.provider) == change.row else { throw YAWFProfileCredentialError.staleReview }
        if change.target == .server {
            guard snapshot.canManageShared else { throw YAWFProfileCredentialError.accessDenied }
            // Effective status exposes just one winning row. An override
            // cannot tell us which shared credential would be replaced.
            guard change.row.scope != .profile else { throw YAWFProfileCredentialError.sharedSettingHidden }
        }

        let path: [String]
        let method: String
        let body: Data?
        let proposedLabel: String?
        let proposedPriority: Int?
        let previousID = change.row.scope == change.target ? change.row.id : nil
        switch change {
        case .save(_, let label, let target):
            let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, label.utf16.count <= 120, label.rangeOfCharacter(from: .controlCharacters) == nil,
                  let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.utf16.count <= 8192, value.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw YAWFProfileCredentialError.invalidDraft }
            struct Submission: Encodable {
                let id: String?
                let provider: String
                let label: String
                let value: String
                let priority: Int
            }
            path = ["api", target == .server ? "admin" : "profile", "credentials"]
            method = "PUT"
            let priority = previousID == nil ? 0 : change.row.priority ?? 0
            body = try JSONEncoder().encode(Submission(id: previousID, provider: change.row.provider.rawValue,
                label: label, value: value, priority: priority))
            proposedLabel = label
            proposedPriority = priority
        case .remove:
            guard value == nil, let previousID, YAWFInvitePolicy.isRouteID(previousID)
            else { throw YAWFProfileCredentialError.invalidDraft }
            path = ["api", "profile", "credentials", previousID]
            method = "DELETE"
            body = nil
            proposedLabel = nil
            proposedPriority = nil
        }

        isMutatingYAWFCredential = true
        defer { isMutatingYAWFCredential = false }
        let connection = SourceConnection(configuration: configuration, generation: snapshot.authority.connection, cookie: cookie)
        var attempted = false
        var replied = false
        do {
            let before = try await readProfileCredentials(connection: connection, expected: snapshot)
            guard before.row(for: change.row.provider) == change.row else { throw YAWFProfileCredentialError.staleReview }
            try await verifyProfileCredentialConnection(connection, csrf: token)
            attempted = true
            let data = try await profileCredentialRequest(path, connection: connection, method: method, body: body, csrf: token)
            replied = true
            let returned: YAWFCredentialSummary?
            if let proposedLabel {
                struct Reply: Decodable { let credential: YAWFCredentialSummary }
                let credential = try decode(Reply.self, from: data).credential
                try credential.validate(profileID: snapshot.identity.profileId)
                guard credential.provider == change.row.provider, credential.scope == change.target,
                      credential.label == proposedLabel, credential.priority == proposedPriority,
                      previousID == nil || credential.id == previousID
                else { throw YAWFProfileCredentialError.unconfirmed }
                returned = credential
            } else {
                struct Reply: Decodable { let ok: Bool }
                guard try decode(Reply.self, from: data).ok else { throw YAWFProfileCredentialError.unconfirmed }
                returned = nil
            }
            let updated = try await readProfileCredentials(connection: connection, expected: snapshot)
            guard let row = updated.row(for: change.row.provider),
                  returned.map({ $0 == row }) ?? (row.id != previousID)
            else { throw YAWFProfileCredentialError.unconfirmed }
            return updated
        } catch YAWFStreamError.server(let status, _) where attempted && !replied && [401, 403, 404, 405, 501].contains(status) {
            throw status == 401 ? YAWFProfileCredentialError.reconnectRequired
                : status == 403 ? YAWFProfileCredentialError.accessDenied : YAWFProfileCredentialError.unsupported
        } catch {
            // Do not expose a server error body. It might echo submitted text.
            if attempted { throw YAWFProfileCredentialError.unconfirmed }
            throw Self.profileCredentialFailure(error)
        }
    }

    private func verifyProfileCredentialConnection(_ connection: SourceConnection, csrf: String? = nil) async throws {
        let saved = try? await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        guard saved == connection.configuration, translationConsentID == connection.generation,
              activeConfiguration == connection.configuration, profileTransition == nil,
              let cookie = connection.cookie,
              cookie == cookieHeader(for: connection.configuration.serverURL, configuration: connection.configuration),
              csrf == nil || csrf == csrfToken else { throw YAWFProfileCredentialError.connectionChanged }
        try verifySourceConnection(connection)
    }

    private func profileCredentialRequest(_ path: [String], connection: SourceConnection, method: String = "GET",
                                          body: Data? = nil, csrf: String? = nil) async throws -> Data {
        try await verifyProfileCredentialConnection(connection, csrf: csrf)
        var request = URLRequest(url: apiURL(path, configuration: connection.configuration))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let csrf { request.setValue(csrf, forHTTPHeaderField: "x-csrf-token") }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data = try await perform(request, configuration: connection.configuration, maximumBytes: 64 * 1024, redirectPolicy: .never)
        try await verifyProfileCredentialConnection(connection, csrf: csrf)
        return data
    }

    private func readProfileCredentials(connection: SourceConnection, expected: YAWFProfileCredentials? = nil) async throws
        -> YAWFProfileCredentials {
        func readIdentity() async throws -> (YAWFServerIdentity, YAWFSignInAuthority) {
            let data = try await profileCredentialRequest(["api", "auth", "session"], connection: connection)
            let session = try decode(ProfileSessionResponse.self, from: data)
            let identity = session.identity.session
            try identity.validate()
            guard session.rules.isKid == false, session.rules.maturityMax == nil,
                  identity.role != .restricted, identity.role != .unknown
            else { throw YAWFProfileCredentialError.accessDenied }
            guard let authority = session.identity.authority, authority.isComplete,
                  YAWFInvitePolicy.isRouteID(identity.profileId) else { throw YAWFProfileCredentialError.invalidResponse }
            if let expected, identity != expected.identity || authority != expected.authority.session {
                throw YAWFProfileCredentialError.connectionChanged
            }
            return (identity, authority)
        }
        let (identity, authority) = try await readIdentity()
        let data = try await profileCredentialRequest(["api", "credentials", "effective"], connection: connection)
        let payload = try decode(YAWFProfileCredentials.Payload.self, from: data)
        let current = try await readIdentity()
        guard current.0 == identity, current.1 == authority else { throw YAWFProfileCredentialError.connectionChanged }
        return try .init(serverName: connection.configuration.serverURL.host ?? "Configured server",
            identity: identity, authority: .init(connection: connection.generation, session: authority),
            usesHTTPS: connection.configuration.serverURL.scheme == "https", payload: payload)
    }

    private static func profileCredentialFailure(_ error: Error) -> Error {
        if error is CancellationError || error is YAWFProfileCredentialError { return error }
        if error is YAWFViewingProfilesError { return YAWFProfileCredentialError.connectionChanged }
        if let error = error as? YAWFStreamError {
            switch error {
            case .notEnabled, .invalidServerURL, .insecureHTTPRequiresOptIn, .insecureHTTPLocalOnly:
                return YAWFProfileCredentialError.notConfigured
            case .sourceReconnectRequired, .setupRequired, .credentialsRequired, .twoFactorCodeRequired, .invalidTwoFactorCode,
                 .signInRequired, .server(401, _): return YAWFProfileCredentialError.reconnectRequired
            case .server(403, _): return YAWFProfileCredentialError.accessDenied
            case .server(let status, _) where [404, 405, 501].contains(status): return YAWFProfileCredentialError.unsupported
            case .invalidResponse: return YAWFProfileCredentialError.invalidResponse
            default: break
            }
        }
        return YAWFProfileCredentialError.unavailable
    }

    /// Reports must stay in the session that supplied the viewer's identity.
    func serverOverview(days: Int = 30) async throws -> YAWFServerOverview {
        guard (1...365).contains(days) else { throw YAWFStreamError.invalidResponse }
        let configuration = try await activeEnabledConfiguration()
        let generation = translationConsentID
        let data = try await perform(URLRequest(url: apiURL(["api", "auth", "session"], configuration: configuration)),
            configuration: configuration, maximumBytes: YAWFServerReportPolicy.maximumBytes)
        let response = try decode(IdentityResponse.self, from: data)
        let identity = response.session
        try identity.validate()
        let admin = identity.role.canAdminister
        async let usage: YAWFServerPanel<YAWFServerUsage> = serverReport(
            path: admin ? ["api", "admin", "usage", "streams"] : ["api", "usage", "streams"],
            query: [URLQueryItem(name: "days", value: String(days))], configuration: configuration,
            validate: { value in
                guard value.days == days, admin || value.profiles == nil else { throw YAWFStreamError.invalidResponse }
            })
        async let health: YAWFServerPanel<YAWFServerHealth> = serverReport(
            path: ["api", "admin", "health"], permitted: admin, configuration: configuration)
        async let streams: YAWFServerPanel<YAWFServerOpenStreams> = serverReport(
            path: ["api", "admin", "streams", "active"], permitted: admin, configuration: configuration)
        async let sessions: YAWFServerPanel<YAWFServerSignIns> = serverReport(
            path: ["api", "auth", "sessions"], configuration: configuration)
        async let audit: YAWFServerPanel<YAWFServerAudit> = serverReport(
            path: ["api", "admin", "audit-log"], query: [URLQueryItem(name: "limit", value: "25")],
            permitted: admin, configuration: configuration)
        let reports = try await (usage, health, streams, sessions, audit)
        try Task.checkCancellation()
        guard activeConfiguration == configuration, translationConsentID == generation else { throw CancellationError() }
        let targets: [YAWFOtherSignIn]
        if case .available(let signIns) = reports.3,
           let authority = response.authority, authority.isComplete,
           signIns.sessions.contains(where: { $0.current && $0.active && $0.id == authority.sessionId }) {
            targets = signIns.sessions.filter {
                !$0.current && $0.active && $0.revokedAt == nil && YAWFSignInAuthority.isRouteID($0.id)
            }.map { .init(session: $0, authority: authority, connection: generation) }
        } else {
            targets = []
        }
        return YAWFServerOverview(serverName: configuration.serverURL.host ?? "Configured server", days: days,
            identity: identity, usage: reports.0, health: reports.1, openStreams: reports.2,
            signIns: reports.3, audit: reports.4, otherSignIns: targets)
    }

    /// Repeat authorization against the current account and list before issuing
    /// one origin/path-bound mutation. Never renew authentication or retry it.
    func signOutOtherDevice(_ target: YAWFOtherSignIn) async throws -> YAWFSignOutResult {
        guard !isSigningOutDevice else { throw YAWFSignOutError.inProgress }
        isSigningOutDevice = true
        defer { isSigningOutDevice = false }

        guard let configuration = activeConfiguration, target.connection == translationConsentID,
              let token = csrfToken,
              let cookies = cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFSignOutError.connectionChanged
        }
        func verifyConnection() async throws {
            let saved = try? await YAWFStreamConfiguration.load(from: settingsManager)
            try Task.checkCancellation()
            guard saved == configuration, activeConfiguration == configuration,
                  target.connection == translationConsentID, csrfToken == token,
                  cookieHeader(for: configuration.serverURL, configuration: configuration) == cookies else {
                throw YAWFSignOutError.connectionChanged
            }
        }
        func loadSignIns() async throws -> YAWFServerSignIns {
            let data = try await perform(URLRequest(url: apiURL(["api", "auth", "sessions"], configuration: configuration)),
                configuration: configuration, maximumBytes: YAWFServerReportPolicy.maximumBytes, redirectPolicy: .never)
            let signIns = try decode(YAWFServerSignIns.self, from: data)
            try signIns.validate()
            guard signIns.sessions.contains(where: { $0.current && $0.active && $0.id == target.authority.sessionId }) else {
                throw YAWFSignOutError.connectionChanged
            }
            return signIns
        }
        func matchingSession(in signIns: YAWFServerSignIns) -> YAWFServerSignIns.Session? {
            signIns.sessions.first { $0.id == target.id && !$0.current && $0.createdAt == target.session.createdAt }
        }

        try await verifyConnection()
        var verifyingReceipt = false
        do {
            let data = try await perform(URLRequest(url: apiURL(["api", "auth", "session"], configuration: configuration)),
                configuration: configuration, maximumBytes: YAWFServerReportPolicy.maximumBytes, redirectPolicy: .never)
            guard try decode(IdentityResponse.self, from: data).authority == target.authority else {
                throw YAWFSignOutError.connectionChanged
            }
            let signIns = try await loadSignIns()
            guard let current = matchingSession(in: signIns) else { throw YAWFSignOutError.reportChanged }
            guard current.active, current.revokedAt == nil else { return .alreadyInactive }
            try await verifyConnection()
            var request = URLRequest(url: apiURL(["api", "auth", "sessions", target.id], configuration: configuration))
            request.httpMethod = "DELETE"
            request.setValue(token, forHTTPHeaderField: "x-csrf-token")
            struct Reply: Decodable { let ok: Bool }
            let reply = try await perform(request, configuration: configuration, maximumBytes: 4 * 1024, redirectPolicy: .never)
            guard try decode(Reply.self, from: reply).ok else { throw YAWFSignOutError.unconfirmed }
            // The server returns ok for an idempotent no-op too. It isn't
            // proof a specific device was signed out; verify that row directly.
            verifyingReceipt = true
            try await verifyConnection()
            let updated = try await loadSignIns()
            guard let revoked = matchingSession(in: updated), !revoked.active, revoked.revokedAt != nil else {
                throw YAWFSignOutError.unconfirmed
            }
            try await verifyConnection()
            return .signedOut
        } catch YAWFStreamError.server(let status, _) where !verifyingReceipt && (status == 401 || status == 403) {
            throw YAWFSignOutError.denied
        } catch YAWFStreamError.server(let status, _) where !verifyingReceipt && [404, 405, 501].contains(status) {
            throw YAWFSignOutError.unsupported
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as YAWFSignOutError {
            throw error
        } catch {
            throw YAWFSignOutError.unconfirmed
        }
    }

    // MARK: - Invitation administration

    private struct InviteRequestContext {
        let configuration: YAWFStreamConfiguration
        let connection: UUID
        let csrf: String
        let cookies: String
    }

    func serverInvites() async throws -> YAWFInviteAdministration {
        do {
            let configuration = try await activeEnabledConfiguration()
            let context = try inviteContext(for: configuration)
            try await verifyInviteConnection(context)
            let identity = try await readInviteIdentity(in: context)
            try await verifyInviteConnection(context)
            let invites = try await readInviteList(in: context)
            try await verifyInviteConnection(context)
            return .init(identity: identity.session, serverName: configuration.serverURL.host ?? "Configured server",
                invites: invites, authority: try inviteAuthority(from: identity), connection: context.connection)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as YAWFInviteError {
            throw error
        } catch {
            throw inviteError(error, sendingMutation: false)
        }
    }

    func createServerInvite(_ draft: YAWFInviteDraft, from snapshot: YAWFInviteAdministration) async throws -> YAWFCreatedInvite {
        guard !isMutatingInvites else { throw YAWFInviteError.inProgress }
        isMutatingInvites = true
        defer { isMutatingInvites = false }
        let submission = try draft.submission()
        var sendingMutation = false
        var confirmingReceipt = false
        do {
            let context = try await inviteMutationContext(snapshot)
            guard YAWFInviteRole.available(to: snapshot.identity.role).contains(submission.role) else {
                throw YAWFInviteError.ownerRequired
            }
            var request = inviteRequest(in: context, method: "POST")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(submission)
            try await verifyInviteConnection(context)
            sendingMutation = true
            let data = try await perform(request, configuration: context.configuration, maximumBytes: 16_384, redirectPolicy: .never)
            confirmingReceipt = true
            struct Reply: Decodable { let invite: YAWFServerInvite; let token: String }
            let reply = try decode(Reply.self, from: data)
            try reply.invite.validate()
            guard reply.invite.confirms(submission) else { throw YAWFInviteError.unconfirmed }
            let link = try YAWFInvitePolicy.shareURL(token: reply.token, base: context.configuration.serverURL)
            let updated = try await confirmedInviteList(snapshot, context: context)
            guard let listed = updated.invites.first(where: { $0.representsSameInvite(as: reply.invite) }),
                  listed.active, listed.usedCount == 0 else { throw YAWFInviteError.unconfirmed }
            return .init(invite: listed, administration: updated, shareURL: link)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw confirmingReceipt ? YAWFInviteError.unconfirmed : inviteError(error, sendingMutation: sendingMutation)
        }
    }

    func revokeServerInvite(_ invite: YAWFServerInvite,
                            from snapshot: YAWFInviteAdministration) async throws -> YAWFInviteAdministration {
        guard !isMutatingInvites else { throw YAWFInviteError.inProgress }
        guard invite.active, snapshot.invites.contains(invite) else { throw YAWFInviteError.inviteChanged }
        isMutatingInvites = true
        defer { isMutatingInvites = false }
        var sendingMutation = false
        var confirmingReceipt = false
        do {
            let context = try await inviteMutationContext(snapshot)
            let current = try await confirmedInviteList(snapshot, context: context)
            guard let currentInvite = current.invites.first(where: { $0.representsSameInvite(as: invite) }) else {
                throw YAWFInviteError.inviteChanged
            }
            guard currentInvite.active else { return current }
            try await verifyInviteConnection(context)
            sendingMutation = true
            let reply = try await perform(inviteRequest(in: context, method: "DELETE", id: currentInvite.id),
                configuration: context.configuration, maximumBytes: 4096, redirectPolicy: .never)
            confirmingReceipt = true
            struct Receipt: Decodable { let ok: Bool }
            guard try decode(Receipt.self, from: reply).ok else { throw YAWFInviteError.unconfirmed }
            let updated = try await confirmedInviteList(snapshot, context: context)
            // DELETE acknowledges an idempotent no-op too. Prove revocation
            // of the exact row, not just a successful HTTP status.
            guard updated.invites.contains(where: {
                $0.representsSameInvite(as: invite) && !$0.active && $0.revokedAt != nil
            }) else { throw YAWFInviteError.unconfirmed }
            return updated
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw confirmingReceipt ? YAWFInviteError.unconfirmed : inviteError(error, sendingMutation: sendingMutation)
        }
    }

    private func inviteContext(for configuration: YAWFStreamConfiguration) throws -> InviteRequestContext {
        guard activeConfiguration == configuration, let csrfToken,
              let cookies = cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFInviteError.connectionChanged
        }
        return .init(configuration: configuration, connection: translationConsentID, csrf: csrfToken, cookies: cookies)
    }

    private func verifyInviteConnection(_ context: InviteRequestContext) async throws {
        let saved = try? await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        let configuration = context.configuration
        guard saved == configuration, activeConfiguration == configuration, translationConsentID == context.connection,
              csrfToken == context.csrf, cookieHeader(for: configuration.serverURL, configuration: configuration) == context.cookies
        else { throw YAWFInviteError.connectionChanged }
    }

    private func inviteMutationContext(_ snapshot: YAWFInviteAdministration) async throws -> InviteRequestContext {
        guard let configuration = activeConfiguration, snapshot.connection == translationConsentID,
              snapshot.identity.role.canAdminister else { throw YAWFInviteError.connectionChanged }
        let context = try inviteContext(for: configuration)
        try await verifyInviteConnection(context)
        let fresh = try await readInviteIdentity(in: context)
        guard try inviteAuthority(from: fresh) == snapshot.authority, fresh.session.role == snapshot.identity.role,
              fresh.session.profileId == snapshot.identity.profileId else { throw YAWFInviteError.connectionChanged }
        try await verifyInviteConnection(context)
        return context
    }

    private func inviteAuthority(from identity: IdentityResponse) throws -> YAWFSignInAuthority {
        guard let authority = identity.authority, authority.isComplete else { throw YAWFInviteError.unsupported }
        return authority
    }

    private func readInviteIdentity(in context: InviteRequestContext) async throws -> IdentityResponse {
        let data = try await perform(URLRequest(url: apiURL(["api", "auth", "session"], configuration: context.configuration)),
            configuration: context.configuration, maximumBytes: YAWFInvitePolicy.maximumListBytes, redirectPolicy: .never)
        let value = try decode(IdentityResponse.self, from: data)
        try value.session.validate()
        guard value.session.role.canAdminister else { throw YAWFInviteError.administratorRequired }
        _ = try inviteAuthority(from: value)
        return value
    }

    private func inviteRequest(in context: InviteRequestContext, method: String = "GET", id: String? = nil) -> URLRequest {
        let path = ["api", "admin", "invites"] + (id.map { [$0] } ?? [])
        var request = URLRequest(url: apiURL(path, configuration: context.configuration))
        request.httpMethod = method
        if method != "GET" { request.setValue(context.csrf, forHTTPHeaderField: "x-csrf-token") }
        return request
    }

    private func readInviteList(in context: InviteRequestContext) async throws -> [YAWFServerInvite] {
        let data = try await perform(inviteRequest(in: context), configuration: context.configuration,
            maximumBytes: YAWFInvitePolicy.maximumListBytes, redirectPolicy: .never)
        struct List: Decodable { let invites: [YAWFServerInvite] }
        let invites = try decode(List.self, from: data).invites
        try YAWFServerReportPolicy.unique(invites.map(\.id), maximum: 100)
        for invite in invites { try invite.validate() }
        return invites
    }

    private func confirmedInviteList(_ snapshot: YAWFInviteAdministration,
                                     context: InviteRequestContext) async throws -> YAWFInviteAdministration {
        try await verifyInviteConnection(context)
        let invites = try await readInviteList(in: context)
        try await verifyInviteConnection(context)
        return .init(identity: snapshot.identity, serverName: snapshot.serverName, invites: invites,
            authority: snapshot.authority, connection: snapshot.connection)
    }

    private func inviteError(_ error: Error, sendingMutation: Bool) -> YAWFInviteError {
        if let error = error as? YAWFInviteError { return error }
        if let error = error as? YAWFStreamError {
            switch error {
            case .server(let status, _) where [401, 403].contains(status): return .denied
            case .server(let status, _) where [404, 405, 501].contains(status): return .unsupported
            case .invalidResponse where !sendingMutation: return .invalidResponse
            default: break
            }
        }
        return sendingMutation ? .unconfirmed : .unavailable
    }

    private func serverReport<Value: YAWFServerReport>(path: [String], query: [URLQueryItem] = [],
        permitted: Bool = true, configuration: YAWFStreamConfiguration,
        validate: (Value) throws -> Void = { _ in }) async throws -> YAWFServerPanel<Value> {
        guard permitted else { return .unavailable(.administratorRequired) }
        var components = URLComponents(url: apiURL(path, configuration: configuration), resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw YAWFStreamError.invalidServerURL }
        do {
            let data = try await perform(URLRequest(url: url), configuration: configuration,
                maximumBytes: YAWFServerReportPolicy.maximumBytes)
            let report = try decode(Value.self, from: data)
            try report.validate()
            try validate(report)
            return .available(report)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as YAWFStreamError {
            switch error {
            case .server(401, _): throw error
            case .server(403, _): return .unavailable(.accessDenied)
            case .server(let status, _) where [404, 405, 501].contains(status): return .unavailable(.unsupported)
            case .server(let status, _): return .unavailable(.server(status))
            case .invalidResponse: return .unavailable(.invalidData)
            default: return .unavailable(.unreachable)
            }
        } catch {
            return .unavailable(.invalidData)
        }
    }

    /// Reading destinations must not authenticate or send any subtitle text.
    func subtitleTranslationDestination() async throws -> SubtitleTranslationServerChoice? {
        let configuration: YAWFStreamConfiguration
        do { configuration = try await YAWFStreamConfiguration.load(from: settingsManager) }
        catch YAWFStreamError.notEnabled { return nil }
        try Task.checkCancellation()
        synchronize(with: configuration)
        return .init(id: translationConsentID, serverName: configuration.serverURL.host ?? "Configured server")
    }

    func translateSubtitleCues(_ cues: [SubtitleParser.SubtitleCue], language: SubtitleTranslationLanguage,
                               using choice: SubtitleTranslationServerChoice) async throws -> [SubtitleParser.SubtitleCue] {
        let body = try SubtitleTranslationPolicy.serverBody(cues, language: language)
        let configuration = try await checkedTranslationConfiguration(choice)
        try await authenticateIfNeeded(configuration: configuration, generation: choice.id)
        _ = try await checkedTranslationConfiguration(choice)
        guard let csrfToken else { throw YAWFStreamError.invalidResponse }
        var request = URLRequest(url: apiURL(["api", "subtitles", "translate"], configuration: configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(csrfToken, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = body
        // One request per subtitle. The server owns batching and its rate limit.
        // Do not automatically retry a potentially billable operation.
        let data = try await perform(request, configuration: configuration, isTranslation: true,
                                     unauthorized: .sessionEndedKeepingDestination)
        _ = try await checkedTranslationConfiguration(choice)
        return try SubtitleTranslationPolicy.serverResult(data, source: cues)
    }

    private func checkedTranslationConfiguration(_ choice: SubtitleTranslationServerChoice) async throws -> YAWFStreamConfiguration {
        try Task.checkCancellation()
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        synchronize(with: configuration)
        guard choice.id == translationConsentID else { throw SubtitleTranslationError.destinationChanged }
        return configuration
    }

    func searchSubtitleCatalog(_ scope: YAWFSubtitleSearchRequest, forPlaybackURL playbackURL: URL) async throws -> [YAWFSubtitleCatalogEntry] {
        struct Response: Decodable {
            struct Entry: Decodable {
                let fileId: String
                let language: String
                let release: String
                let downloadCount: Int?
                let hearingImpaired: Bool?
            }
            let results: [Entry]
        }

        guard scope.imdbId != nil || scope.query?.isEmpty == false else { throw YAWFStreamError.invalidResponse }
        let (data, destination) = try await subtitleCatalogPost("search", body: scope,
            maximumBytes: YAWFSubtitleCatalogPolicy.maximumSearchReplyBytes, playbackURL: playbackURL)
        guard translationConsentID == destination, let configuration = activeConfiguration else {
            throw YAWFStreamError.subtitleCatalogChanged
        }
        let catalogScope = ExternalSubtitleCatalogKey.digest([configuration.serverURL.absoluteString, configuration.username ?? ""])
        let response = try decode(Response.self, from: data)
        var seen = Set<String>()
        var entries: [YAWFSubtitleCatalogEntry] = []
        for result in response.results {
            guard (1...64).contains(result.fileId.utf8.count),
                  result.fileId.utf8.allSatisfy({ byte in
                      (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                          || byte == 45 || byte == 95
                  }),
                  (1...12).contains(result.language.utf8.count),
                  result.language.utf8.allSatisfy({ byte in
                      (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
                  }),
                  seen.insert(result.fileId).inserted else { continue }
            let name = PlayerMetadataTextPolicy.text(result.release, limit: 200) ?? "Subtitle \(result.fileId)"
            let subtitle = Subtitle(id: "yawf.\(result.fileId)", language: result.language, fileName: name,
                url: "", format: .vtt, fileId: nil, rating: nil,
                downloadCount: result.downloadCount.flatMap { $0 >= 0 ? $0 : nil },
                isHearingImpaired: result.hearingImpaired, source: "YAWF Stream")
            entries.append(YAWFSubtitleCatalogEntry(subtitle: subtitle, fileID: result.fileId,
                searchIMDbID: scope.imdbId, destination: destination, catalogScope: catalogScope))
            if entries.count == YAWFSubtitleCatalogPolicy.maximumResults { break }
        }
        return entries
    }

    func fetchSubtitleCatalogEntry(_ entry: YAWFSubtitleCatalogEntry) async throws -> String {
        struct Body: Encodable { let fileId: String; let imdbId: String? }
        struct Response: Decodable { let vtt: String }
        let (data, _) = try await subtitleCatalogPost("fetch",
            body: Body(fileId: entry.fileID, imdbId: entry.searchIMDbID),
            maximumBytes: YAWFSubtitleCatalogPolicy.maximumFetchReplyBytes, expectedDestination: entry.destination)
        let vtt = try decode(Response.self, from: data).vtt
        let header = vtt.prefix(64).prefix { !$0.isNewline }
        guard vtt.utf8.count <= SubtitleParser.maximumInputBytes,
              header == "WEBVTT" || header.hasPrefix("WEBVTT ") || header.hasPrefix("WEBVTT\t")
        else { throw YAWFStreamError.invalidResponse }
        return vtt
    }

    private func subtitleCatalogPost<Body: Encodable>(_ endpoint: String, body: Body, maximumBytes: Int,
                                                     expectedDestination: UUID? = nil, playbackURL: URL? = nil) async throws -> (Data, UUID) {
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        if let playbackURL {
            // Compare the capability's issuer locally. The media URL, path
            // token and stream session ID do not enter the subtitle request.
            let route = apiURL(["api", "external-stream"], configuration: configuration).pathComponents
            let components = playbackURL.pathComponents
            guard sameOrigin(playbackURL, configuration.serverURL),
                  components.starts(with: route), components.count == route.count + 2,
                  playbackURL.user == nil, playbackURL.password == nil,
                  playbackURL.query == nil, playbackURL.fragment == nil else {
                throw YAWFStreamError.subtitleCatalogChanged
            }
        }
        synchronize(with: configuration)
        let destination = translationConsentID
        guard expectedDestination == nil || expectedDestination == destination else { throw YAWFStreamError.subtitleCatalogChanged }
        func requireSameDestination() async throws {
            try Task.checkCancellation()
            let current = try await YAWFStreamConfiguration.load(from: settingsManager)
            try Task.checkCancellation()
            guard current == configuration, activeConfiguration == configuration, translationConsentID == destination
            else { throw YAWFStreamError.subtitleCatalogChanged }
        }
        try await authenticateIfNeeded(configuration: configuration, generation: destination)
        try await requireSameDestination()
        guard let csrfToken else { throw YAWFStreamError.invalidResponse }
        var request = URLRequest(url: apiURL(["api", "subtitles", endpoint], configuration: configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(csrfToken, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(body)
        let response = try await perform(request, configuration: configuration, maximumBytes: maximumBytes,
                                         unauthorized: .sessionEndedKeepingDestination)
        try await requireSameDestination()
        return (response, destination)
    }

    func search(
        imdbID: String,
        type: MediaType,
        season: Int?,
        episode: Int?,
        title: String?,
        year: Int?
    ) async throws -> [TorrentResult] {
        try await search(imdbID: imdbID, type: type, season: season, episode: episode, title: title, year: year, onBatch: nil)
    }

    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?,
        onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        try await searchServerSources(PlaybackSourceQuery(imdbID: imdbID, type: type, season: season, episode: episode,
            title: title ?? "", year: year), onBatch: onBatch)
    }

    func searchServerSources(_ display: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        let input = display.providerQuery
        let normalizedIMDbID = input.imdbID?.lowercased() ?? ""
        guard normalizedIMDbID.hasPrefix("tt"),
              !normalizedIMDbID.dropFirst(2).isEmpty,
              normalizedIMDbID.dropFirst(2).allSatisfy(\.isNumber),
              normalizedIMDbID.count <= 64 else {
            throw YAWFStreamError.invalidResponse
        }
        let title = normalizedBoundedString(input.title, maximumLength: 300)
        let query = PlaybackSourceQuery(imdbID: normalizedIMDbID, type: input.type, season: input.season, episode: input.episode,
            title: title ?? "", year: input.year, catalogOriginalTitle: input.catalogOriginalTitle, episodeAirYear: input.episodeAirYear)

        let connection = try await activeSourceConnection()
        let result = try await searchSourceRows(connection: connection, imdbID: normalizedIMDbID,
            type: query.type, season: query.season, episode: query.episode, title: title, year: query.year, onBatch: onBatch)
        // Neither an already delivered ready row nor an unconfirmed row is
        // a reason to spend another search. A final transfer-only result is.
        guard !result.emittedEarly else { return result.rows }
        let supplementsTransfers = !result.rows.isEmpty
        guard !supplementsTransfers || result.rows.allSatisfy({
            $0.cacheAvailability == .notCached && !$0.isInstantPlaybackCandidate
        }), let probe = query.verifiedServerReleaseProbe() else { return result.rows }
        if supplementsTransfers {
            let prefersInstant = (try? await settingsManager.getBool(key: SettingsKeys.preferCachedStreams, default: true)) == true
            try await validateSearchConnection(connection.configuration, generation: connection.generation,
                url: connection.configuration.serverURL, cookie: connection.cookie)
            guard prefersInstant else { return result.rows }
        }
        try verifySourceConnection(connection)
        let emit: PlaybackSourceBatchHandler?
        if supplementsTransfers, let onBatch {
            emit = { rows in
                let ready = rows.filter(\.isInstantPlaybackCandidate)
                if !ready.isEmpty { await onBatch(ready) }
            }
        } else {
            emit = onBatch
        }
        do {
            let alternate = try await searchSourceRows(connection: connection, imdbID: normalizedIMDbID,
                type: query.type, season: query.season, episode: query.episode, title: probe.title, year: query.year,
                releaseProbe: probe, onBatch: emit).rows
            return supplementsTransfers ? Self.mergingReadySupplement(alternate, into: result.rows) : alternate
        } catch let error as YAWFStreamError where supplementsTransfers && Self.isTemporarySourceSearchFailure(error) {
            // The optional check mustn't erase the original usable catalog.
            // An expired/replaced connection still retires the entire search.
            try await validateSearchConnection(connection.configuration, generation: connection.generation,
                url: connection.configuration.serverURL, cookie: connection.cookie)
            try verifySourceConnection(connection)
            return result.rows
        }
    }

    private static func isTemporarySourceSearchFailure(_ error: YAWFStreamError) -> Bool {
        switch error {
        case .network: true
        case .server(let code, _): code == 429 || (500...599).contains(code)
        default: false
        }
    }

    private static func mergingReadySupplement(_ alternate: [TorrentResult], into primary: [TorrentResult]) -> [TorrentResult] {
        var rows = primary
        var slots: [PlaybackSourceIdentity: Int] = [:]
        for (index, row) in rows.enumerated() where slots[PlaybackSourceIdentity(row)] == nil {
            slots[PlaybackSourceIdentity(row)] = index
        }
        for row in alternate where row.isInstantPlaybackCandidate {
            let id = PlaybackSourceIdentity(row)
            if let index = slots[id] {
                if !rows[index].isInstantPlaybackCandidate { rows[index] = row }
            } else {
                slots[id] = rows.count
                rows.append(row)
            }
        }
        return rows
    }

    private func searchSourceRows(connection: SourceConnection, imdbID: String, type: MediaType,
        season: Int?, episode: Int?, title: String?, year: Int?,
        releaseProbe: PlaybackSourceQuery.VerifiedReleaseProbe? = nil,
        onBatch: PlaybackSourceBatchHandler?) async throws -> (rows: [TorrentResult], emittedEarly: Bool) {
        let configuration = connection.configuration
        let requestedEpisode: EpisodePlaybackCoordinate? = if type == .series, let season, let episode {
            EpisodePlaybackCoordinate(season: season, episode: episode)
        } else { nil }
        let frames = onBatch == nil ? nil : SearchFrames()
        let frameHandler: (@Sendable (Data) async throws -> Void)?
        if let frames, let onBatch {
            frameHandler = { data in
                let frame = try await self.decodeSourceFrame(data, requestedEpisode: requestedEpisode, releaseProbe: releaseProbe)
                if let rows = try await frames.receive(phase: frame.0, rows: frame.1), !rows.isEmpty {
                    try Task.checkCancellation()
                    try await self.verifySourceConnection(connection)
                    await onBatch(rows)
                }
            }
        } else {
            frameHandler = nil
        }
        let data = try await performSourceRequest(connection, onNDJSONFrame: frameHandler) { _ in
            var components = URLComponents(
                url: self.apiURL(
                    ["api", "streams", imdbID],
                    configuration: configuration
                ),
                resolvingAgainstBaseURL: false
            )
            var queryItems = [URLQueryItem(name: "type", value: type.rawValue)]
            if type == .series, imdbID == YAWFEpisodeGuide.parentIMDb {
                queryItems.append(.init(name: "episodeGuide", value: YAWFEpisodeGuide.version))
            }
            if let season { queryItems.append(URLQueryItem(name: "season", value: String(season))) }
            if let episode { queryItems.append(URLQueryItem(name: "episode", value: String(episode))) }
            if let title = self.normalizedBoundedString(title, maximumLength: 300) {
                queryItems.append(URLQueryItem(name: "title", value: title))
            }
            if let year, (1_800...3_000).contains(year) {
                queryItems.append(URLQueryItem(name: "year", value: String(year)))
            }
            if frames != nil {
                queryItems.append(URLQueryItem(name: "progressive", value: "1"))
                queryItems.append(URLQueryItem(name: "earlyReady", value: "1"))
            }
            components?.queryItems = queryItems
            guard let url = components?.url else { throw YAWFStreamError.invalidServerURL }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            return request
        }

        if data.isEmpty, let frames {
            let (rows, unreported, emittedEarly) = try await frames.results()
            try Task.checkCancellation()
            try verifySourceConnection(connection)
            if !unreported.isEmpty { await onBatch?(unreported) }
            try verifySourceConnection(connection)
            return (rows, emittedEarly)
        }
        try verifySourceConnection(connection)
        let rows = try sourceRows(data, requestedEpisode: requestedEpisode, releaseProbe: releaseProbe)
        if !rows.isEmpty { await onBatch?(rows) }
        try verifySourceConnection(connection)
        return (rows, false)
    }

    private func sourceRows(_ data: Data, requestedEpisode: EpisodePlaybackCoordinate?,
                            releaseProbe: PlaybackSourceQuery.VerifiedReleaseProbe? = nil) throws -> [TorrentResult] {
        let response = try decode(SearchResponse.self, from: data)
        let readyProviders = Set(response.readyPlaybackProviders ?? [])
        return response.rows.compactMap { row in
            guard let result = mapSearchRow(row, readyProviders: readyProviders),
                  releaseProbe?.matches(result.title) ?? true else { return nil }
            // An ID-scoped catalog can omit episode labels, but it can't
            // advertise an explicitly different episode as a ready match.
            if let requestedEpisode,
               !EpisodeTokenMatcher.matchesIfPresent(title: result.title, season: requestedEpisode.season,
                                                     episode: requestedEpisode.episode) { return nil }
            return result
        }
    }

    private func decodeSourceFrame(_ data: Data, requestedEpisode: EpisodePlaybackCoordinate?,
                                   releaseProbe: PlaybackSourceQuery.VerifiedReleaseProbe?)
        throws -> (SearchFrames.Phase, [TorrentResult]) {
        let phase = try decode(SourceFrameHeader.self, from: data).phase
        switch phase {
        case .sources: return (phase, [])
        case .instant, .ready: return (phase, try sourceRows(data, requestedEpisode: requestedEpisode, releaseProbe: releaseProbe))
        case .error:
            throw YAWFStreamError.server(statusCode: 502, message: serverErrorMessage(from: data, statusCode: 502))
        }
    }

    private actor SearchFrames {
        enum Phase: String, Decodable, Sendable { case sources, instant, ready, error }
        private var phase: Phase?
        private var finalRows: [TorrentResult]?
        private var earlyIdentities = Set<PlaybackSourceIdentity>()

        func receive(phase: Phase, rows: [TorrentResult]) throws -> [TorrentResult]? {
            switch (self.phase, phase) {
            case (nil, .sources):
                self.phase = phase
                return nil
            case (.sources, .instant):
                self.phase = phase
                return rows.filter {
                    $0.isInstantPlaybackCandidate && earlyIdentities.insert(PlaybackSourceIdentity($0)).inserted
                }
            case (.sources, .ready), (.instant, .ready):
                self.phase = phase
                finalRows = rows
                return nil
            default:
                throw YAWFStreamError.invalidResponse
            }
        }

        func results() throws -> ([TorrentResult], [TorrentResult], Bool) {
            guard let finalRows else { throw YAWFStreamError.invalidResponse }
            return (finalRows, finalRows.filter { !earlyIdentities.contains(PlaybackSourceIdentity($0)) }, !earlyIdentities.isEmpty)
        }
    }

    private struct SourceFrameHeader: Decodable { let phase: SearchFrames.Phase }

    func resolveStream(
        infoHash: String,
        preferredService: DebridServiceType?,
        mediaID: String?,
        mediaType: MediaType?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo {
        try await resolveStream(infoHash: infoHash, preferredService: preferredService, mediaID: mediaID,
            mediaType: mediaType, seasonNumber: seasonNumber, episodeNumber: episodeNumber, readyOnly: false)
    }

    func resolveReadyStream(
        infoHash: String, preferredService: DebridServiceType?,
        mediaID: String?, mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?
    ) async throws -> StreamInfo {
        try await resolveStream(infoHash: infoHash, preferredService: preferredService, mediaID: mediaID,
            mediaType: mediaType, seasonNumber: seasonNumber, episodeNumber: episodeNumber, readyOnly: true)
    }

    private func resolveStream(
        infoHash: String, preferredService: DebridServiceType?,
        mediaID: String?, mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?,
        readyOnly: Bool, renewalGeneration: UUID? = nil
    ) async throws -> StreamInfo {
        guard let normalizedHash = DebridHashValidator.normalizedInfoHash(infoHash) else {
            throw YAWFStreamError.invalidResponse
        }
        let connection = try await activeSourceConnection(renewalGeneration: renewalGeneration)
        let configuration = connection.configuration
        let body = ResolveRequest(
            infoHash: normalizedHash,
            preferredService: preferredService?.rawValue,
            mediaId: normalizedBoundedString(mediaID, maximumLength: 256),
            mediaType: mediaType?.rawValue,
            season: seasonNumber,
            episode: episodeNumber
        )
        let encodedBody = try JSONEncoder().encode(body.providerRequest)
        let makeRequest = { (csrfToken: String?) throws -> URLRequest in
            guard let csrfToken else { throw YAWFStreamError.invalidResponse }
            var request = URLRequest(
                url: self.apiURL(["api", "streams", readyOnly ? "resolve-ready" : "resolve"], configuration: configuration)
            )
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(csrfToken, forHTTPHeaderField: "x-csrf-token")
            request.httpBody = encodedBody
            return request
        }
        let data: Data
        if readyOnly, connection.cookie == nil { throw YAWFCatalogError.sessionExpired }
        do {
            // A legacy server may ignore an extra JSON field. Ready-only
            // uses a distinct route and cannot redirect to the transfer route.
            data = try await performSourceRequest(connection, readyOnly: readyOnly, makeRequest: makeRequest)
        } catch YAWFStreamError.server(404, _) where readyOnly {
            throw DebridError.fileNotReady("This YAWF Stream server does not offer ready-only playback.")
        } catch YAWFStreamError.server(409, _) where readyOnly {
            throw DebridError.fileNotReady("This YAWF Stream source is no longer ready.")
        }

        try verifySourceConnection(connection)
        let response = try decode(ResolveResponse.self, from: data)
        return try makeStreamInfo(
            from: response.stream,
            configuration: configuration,
            infoHash: normalizedHash,
            preferredService: preferredService,
            mediaID: body.mediaId,
            mediaType: mediaType,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            readyOnly: readyOnly,
            connectionGeneration: connection.generation
        )
    }

    func renewReadyPlaybackLink(from playbackURL: URL, context: StreamRecoveryContext) async throws -> StreamInfo {
        let fingerprint = SHA256.hash(data: Data(playbackURL.absoluteString.utf8))
        let generation = translationConsentID
        guard context.effectiveResolutionAuthority == .yawfStream, context.reuseExistingTransferOnly == true,
              issuedPlaybackLinks.contains(where: { $0.generation == generation && $0.fingerprint == fingerprint }) else {
            throw YAWFCatalogError.connectionChanged
        }
        return try await resolveStream(infoHash: context.infoHash, preferredService: context.preferredService,
            mediaID: context.mediaID, mediaType: context.mediaType, seasonNumber: context.seasonNumber,
            episodeNumber: context.episodeNumber, readyOnly: true, renewalGeneration: generation)
    }

    func resolveStream(from context: StreamRecoveryContext) async throws -> StreamInfo {
        try await resolveStream(
            infoHash: context.infoHash,
            preferredService: context.preferredService,
            mediaID: context.mediaID,
            mediaType: context.mediaType,
            seasonNumber: context.seasonNumber,
            episodeNumber: context.episodeNumber,
            readyOnly: context.reuseExistingTransferOnly == true
        )
    }

    private func activeEnabledConfiguration() async throws -> YAWFStreamConfiguration {
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        synchronize(with: configuration)
        let generation = translationConsentID
        try await authenticateIfNeeded(configuration: configuration, generation: generation)
        try Task.checkCancellation()
        guard generation == translationConsentID, activeConfiguration == configuration else { throw CancellationError() }
        return configuration
    }

    private func activeSourceConnection(renewalGeneration: UUID? = nil) async throws -> SourceConnection {
        let configuration = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        try requireSourceReconnectIfExpired(configuration)
        if let renewalGeneration {
            guard activeConfiguration == configuration, translationConsentID == renewalGeneration,
                  let cookie = cookieHeader(for: configuration.serverURL, configuration: configuration) else {
                throw YAWFCatalogError.connectionChanged
            }
            let connection = SourceConnection(configuration: configuration, generation: renewalGeneration, cookie: cookie)
            try verifySourceConnection(connection)
            return connection
        }
        synchronize(with: configuration)
        let generation = translationConsentID
        try await authenticateIfNeeded(configuration: configuration, generation: generation)
        let connection = SourceConnection(configuration: configuration, generation: generation,
            cookie: cookieHeader(for: configuration.serverURL, configuration: configuration))
        try Task.checkCancellation()
        try verifySourceConnection(connection)
        return connection
    }

    private func requireSourceReconnectIfExpired(_ configuration: YAWFStreamConfiguration) throws {
        guard !expiredSourceAccounts.contains(SourceAccount(configuration)) else {
            throw YAWFStreamError.sourceReconnectRequired
        }
    }

    private func verifySourceConnection(_ connection: SourceConnection) throws {
        try Task.checkCancellation()
        try requireSourceReconnectIfExpired(connection.configuration)
        guard explicitConnectionTest == nil, translationConsentID == connection.generation,
              activeConfiguration == connection.configuration else { throw CancellationError() }
    }

    private func synchronize(with configuration: YAWFStreamConfiguration) {
        guard activeConfiguration != configuration else { return }
        catalogAuthentication?.work.cancel()
        catalogAuthentication = nil
        translationConsentID = UUID()
        activeConfiguration = configuration
        held = HeldSession()
    }

    /// Access over the sign-in to the saved server, if one is in use right now. Sends nothing, takes up no kept session and
    /// signs nobody in. A read given this access is refused once the connection, server or profile has changed.
    func sessionInUse() async -> YAWFCatalogAccess? {
        guard let configuration = try? await YAWFStreamConfiguration.load(from: settingsManager),
              activeConfiguration == configuration, csrfToken != nil, explicitConnectionTest == nil, profileTransition == nil
        else { return nil }
        return YAWFCatalogAccess(client: self, generation: translationConsentID)
    }

    /// What a read does when no session is open: it takes up the one an
    /// earlier launch kept. If that has ended it may sign in by itself, but
    /// only with a readable record that this account uses no second factor,
    /// and only once: the record says "ask" before the password goes out, and
    /// only a sign-in that succeeds takes that back.
    private func openSavedSession(_ configuration: YAWFStreamConfiguration) async throws {
        guard explicitConnectionTest == nil else { throw YAWFCatalogError.connectionChanged }
        if csrfToken != nil { return }
        let generation = translationConsentID
        var opening = held.number
        func requireSameConnection() throws {
            guard activeConfiguration == configuration, generation == translationConsentID, opening == held.number,
                  explicitConnectionTest == nil else { throw YAWFCatalogError.connectionChanged }
        }
        await settleSavedSession()
        let saved = try await YAWFSavedSession.load(from: settingsManager, for: configuration)
        if csrfToken != nil { return }
        try requireSameConnection()
        if let saved, !savedSessionNotRemoved, cookiesByName.isEmpty {
            held = HeldSession(cookies: keptCookies(saved, for: configuration))
        }
        let isOpen: Bool
        do { isOpen = try await hasOpenSession(configuration) } catch YAWFStreamError.server(401, _) {
            throw YAWFStreamError.signInRequired(needsCode: saved?.usesSecondFactor == true)
        }
        if isOpen {
            if let saved, !saved.cookies.isEmpty {
                held.learn(usesSecondFactor: saved.mustAsk ? nil : saved.usesSecondFactor)
                await saveSession(configuration)
            }
            return
        }
        // The server doesn't know this session.
        held = HeldSession()
        opening = held.number
        guard configuration.username != nil, configuration.password != nil else { throw YAWFStreamError.credentialsRequired }
        guard var next = saved else { throw YAWFStreamError.signInRequired(needsCode: false) }
        let signsIn = next.allowsSilentSignIn && !savedSessionNotRemoved
        if signsIn || !next.cookies.isEmpty {
            next.cookies = []
            next.mustAsk = next.mustAsk || signsIn
            let recorded = await keep(next)
            try requireSameConnection()
            guard recorded else { throw YAWFStreamError.signInRequired(needsCode: next.usesSecondFactor) }
        }
        guard signsIn else { throw YAWFStreamError.signInRequired(needsCode: next.usesSecondFactor) }
        do {
            try await sendPassword(configuration: configuration, code: nil)
        } catch YAWFStreamError.twoFactorCodeRequired, YAWFStreamError.invalidTwoFactorCode {
            await forgetSession(of: configuration, usesSecondFactor: true)
            throw YAWFStreamError.signInRequired(needsCode: true)
        } catch YAWFStreamError.server {
            throw YAWFStreamError.signInRequired(needsCode: false)
        }
        await saveSession(configuration)
    }

    /// Whether the cookies held now open a session on the server.
    private func hasOpenSession(_ configuration: YAWFStreamConfiguration) async throws -> Bool {
        let sentUnder = held.number
        let data = try await perform(URLRequest(url: apiURL(["api", "bootstrap"], configuration: configuration)),
                                     configuration: configuration)
        let bootstrap = try decode(BootstrapResponse.self, from: data)
        if bootstrap.setupRequired == true { throw YAWFStreamError.setupRequired }
        guard held.number == sentUnder else { throw YAWFCatalogError.connectionChanged }
        guard bootstrap.session != nil,
              let token = normalizedBoundedString(bootstrap.csrfToken, maximumLength: 512) else { return false }
        held.confirm(csrf: token)
        return true
    }

    /// A sign-in the viewer has just pressed: Sign In & Save, or Sign In on a
    /// page that asked for it.
    private func signIn(
        configuration: YAWFStreamConfiguration,
        totpCode: String? = nil,
        permittedConnectionTest: UUID? = nil
    ) async throws {
        guard explicitConnectionTest == permittedConnectionTest else { throw YAWFCatalogError.connectionChanged }
        if csrfToken != nil { return }
        let trimmedTOTP = totpCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTOTP = trimmedTOTP?.isEmpty == false ? trimmedTOTP : nil
        if let normalizedTOTP {
            guard normalizedTOTP.utf8.count == 6, normalizedTOTP.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw YAWFStreamError.invalidTwoFactorCode
            }
        }
        if try await hasOpenSession(configuration) { return }
        try await sendPassword(configuration: configuration, code: normalizedTOTP)
    }

    /// The only place that sends the stored password. A caller is either a
    /// press by the viewer or `openSavedSession`, under its rule.
    private func sendPassword(configuration: YAWFStreamConfiguration, code: String?) async throws {
        guard let username = configuration.username,
              let password = configuration.password else {
            throw YAWFStreamError.credentialsRequired
        }
        let loginBody = try JSONEncoder().encode(
            LoginRequest(username: username, password: password, totpCode: code)
        )
        var loginRequest = URLRequest(
            url: apiURL(["api", "auth", "login"], configuration: configuration)
        )
        loginRequest.httpMethod = "POST"
        loginRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loginRequest.httpBody = loginBody

        let sentUnder = held.number
        do {
            let loginData = try await perform(loginRequest, configuration: configuration, unauthorized: .credentialRefused)
            let login = try decode(LoginResponse.self, from: loginData)
            guard let token = normalizedBoundedString(login.csrfToken, maximumLength: 512) else {
                throw YAWFStreamError.invalidResponse
            }
            guard held.number == sentUnder else { throw YAWFCatalogError.connectionChanged }
            held = HeldSession(csrf: token, cookies: held.cookies, usesSecondFactor: code != nil)
        } catch let error as YAWFStreamError {
            // The callers note a refusal in the kept record. This one is about
            // a sign-in that something newer has replaced.
            guard held.number == sentUnder else { throw YAWFCatalogError.connectionChanged }
            if case .server(_, let message) = error {
                let normalized = message.lowercased()
                if normalized.contains("two-factor code required") {
                    throw YAWFStreamError.twoFactorCodeRequired
                }
                if normalized.contains("two-factor") || normalized.contains("totp") {
                    throw YAWFStreamError.invalidTwoFactorCode
                }
            }
            throw error
        }
    }

    private func performSourceRequest(
        _ connection: SourceConnection,
        readyOnly: Bool = false,
        onNDJSONFrame: (@Sendable (Data) async throws -> Void)? = nil,
        makeRequest: (String?) throws -> URLRequest
    ) async throws -> Data {
        let configuration = connection.configuration
        let before = try await YAWFStreamConfiguration.load(from: settingsManager)
        try verifySourceConnection(connection)
        guard before == configuration,
              connection.cookie == cookieHeader(for: configuration.serverURL, configuration: configuration) else {
            throw YAWFCatalogError.connectionChanged
        }
        let data: Data
        do {
            data = try await perform(makeRequest(csrfToken), configuration: configuration,
                redirectPolicy: readyOnly ? .never : .sameOrigin, onNDJSONFrame: onNDJSONFrame)
        } catch YAWFStreamError.server(401, _) {
            throw YAWFStreamError.sourceReconnectRequired
        }
        let saved = try await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        try verifySourceConnection(connection)
        guard saved == configuration else { throw CancellationError() }
        if readyOnly, connection.cookie != cookieHeader(for: configuration.serverURL, configuration: configuration) {
            throw YAWFCatalogError.connectionChanged
        }
        return data
    }

    private func perform(
        _ originalRequest: URLRequest,
        configuration: YAWFStreamConfiguration,
        isTranslation: Bool = false,
        maximumBytes: Int? = nil,
        redirectPolicy: HTTPRedirectPolicy = .sameOrigin,
        permittedProfileTransition: UUID? = nil,
        unauthorized: UnauthorizedMeaning = .sessionEnded,
        onNDJSONFrame: (@Sendable (Data) async throws -> Void)? = nil
    ) async throws -> Data {
        try Task.checkCancellation()
        guard profileTransition == permittedProfileTransition else { throw YAWFViewingProfilesError.switching }
        guard activeConfiguration == configuration else { throw supersededError(configuration, generation: nil) }
        guard originalRequest.url?.scheme?.lowercased() == "https"
                || LocalNetworkAddress.allowsPlainHTTP(originalRequest.url?.host) else {
            throw YAWFStreamError.insecureHTTPLocalOnly
        }
        let generation = translationConsentID
        let sentUnder = held.number
        // Written for a session that has been replaced since.
        if let token = originalRequest.value(forHTTPHeaderField: "x-csrf-token"), token != csrfToken {
            throw YAWFCatalogError.connectionChanged
        }
        var request = originalRequest
        request.timeoutInterval = isTranslation ? 120 : 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(onNDJSONFrame == nil ? "application/json" : "application/x-ndjson, application/json",
            forHTTPHeaderField: "Accept")
        let sentCookie = cookieHeader(for: request.url, configuration: configuration)
        if let sentCookie { request.setValue(sentCookie, forHTTPHeaderField: "Cookie") }
        let carriesSession = sentCookie != nil || csrfToken != nil

        let permittedFrame: (@Sendable (Data) async throws -> Void)?
        if let onNDJSONFrame {
            let url = request.url
            let cookie = request.value(forHTTPHeaderField: "Cookie")
            permittedFrame = { data in
                try await self.validateSearchConnection(configuration, generation: generation, url: url, cookie: cookie)
                try await onNDJSONFrame(data)
            }
        } else {
            permittedFrame = nil
        }
        let limit = min(maximumBytes ?? Self.maximumResponseBytes, Self.maximumResponseBytes)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await BoundedHTTPResponseLoader.data(for: request,
                session: isTranslation ? translationSession : session,
                redirectPolicy: redirectPolicy, isolatesSensitiveRequest: true,
                maximumBytes: isTranslation ? SubtitleTranslationPolicy.maximumReplyBytes : limit, onNDJSONFrame: permittedFrame)
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch is BoundedHTTPResponseError {
            throw YAWFStreamError.invalidResponse
        } catch let error as YAWFStreamError {
            throw error
        } catch {
            guard NetworkModePolicy.allows(.yawfServer, mode: NetworkModeState.shared.mode, host: request.url?.host()) else {
                throw YAWFStreamError.network("VPStudio is in Offline mode, which reaches your server only at a private IP address or a name ending in .local. Change the address, or the mode in Settings → Privacy & Data.")
            }
            throw YAWFStreamError.network("Could not reach YAWF Stream. Check the server URL and network connection.")
        }

        guard data.count <= limit,
              let httpResponse = response as? HTTPURLResponse else {
            throw YAWFStreamError.invalidResponse
        }
        let isForThisConnection = activeConfiguration == configuration && generation == translationConsentID
        // The number the request was sent under is the only judge. Under the
        // one held now, a 401 ends the session before any caller sees the
        // error, and any other answer may refresh its cookies. Under another
        // number the reply is only its caller's. No 401 ever brings a cookie.
        if held.number == sentUnder {
            if httpResponse.statusCode != 401 {
                held.refresh(cookies(in: httpResponse, for: configuration.serverURL))
            } else if carriesSession, unauthorized != .credentialRefused {
                await endSession(of: configuration, keepingDestination: unauthorized == .sessionEndedKeepingDestination)
            }
        }
        guard isForThisConnection else { throw supersededError(configuration, generation: generation) }
        guard (200...299).contains(httpResponse.statusCode) else {
            let message = serverErrorMessage(from: data, statusCode: httpResponse.statusCode)
            throw YAWFStreamError.server(statusCode: httpResponse.statusCode, message: message)
        }
        return data
    }

    private func validateSearchConnection(_ configuration: YAWFStreamConfiguration, generation: UUID, url: URL?, cookie: String?) async throws {
        let current = try? await YAWFStreamConfiguration.load(from: settingsManager)
        try Task.checkCancellation()
        try requireSourceReconnectIfExpired(configuration)
        guard current == configuration, activeConfiguration == configuration, generation == translationConsentID,
              cookieHeader(for: url, configuration: configuration) == cookie else { throw CancellationError() }
    }

    private func apiURL(
        _ pathComponents: [String],
        configuration: YAWFStreamConfiguration
    ) -> URL {
        pathComponents.reduce(configuration.serverURL) { partialURL, component in
            partialURL.appendingPathComponent(component, isDirectory: false)
        }
    }

    private func cookies(in response: HTTPURLResponse, for serverURL: URL) -> [HTTPCookie] {
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            guard let key = pair.key as? String else { return }
            result[key] = String(describing: pair.value)
        }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: serverURL)
    }

    private func cookieHeader(
        for requestURL: URL?,
        configuration: YAWFStreamConfiguration
    ) -> String? {
        guard let requestURL,
              requestURL.scheme?.lowercased() == configuration.serverURL.scheme?.lowercased(),
              requestURL.host?.lowercased() == configuration.serverURL.host?.lowercased(),
              effectivePort(for: requestURL) == effectivePort(for: configuration.serverURL),
              !cookiesByName.isEmpty else {
            return nil
        }
        return cookiesByName.values
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    private func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    private func serverErrorMessage(from data: Data, statusCode: Int) -> String {
        if let envelope = try? JSONDecoder().decode(ServerErrorResponse.self, from: data),
           let message = normalizedBoundedString(
            envelope.message ?? envelope.error,
            maximumLength: 300
           ) {
            return message
        }
        return "YAWF Stream request failed (HTTP \(statusCode))."
    }

    private func normalizedBoundedString(_ value: String?, maximumLength: Int) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= maximumLength,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        return trimmed
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw YAWFStreamError.invalidResponse
        }
    }

    private func mapSearchRow(_ row: SearchRow, readyProviders: Set<String>) -> TorrentResult? {
        guard let normalizedHash = DebridHashValidator.normalizedInfoHash(row.result.infoHash),
              let title = normalizedBoundedString(row.result.title, maximumLength: 1_024) else {
            return nil
        }
        let providerName = normalizedBoundedString(row.result.indexerName, maximumLength: 120)
            ?? "Server"
        var result = TorrentResult.fromSearch(
            infoHash: normalizedHash,
            title: title,
            sizeBytes: max(0, row.result.sizeBytes ?? 0),
            seeders: max(0, row.result.seeders ?? 0),
            leechers: max(0, row.result.leechers ?? 0),
            indexerName: "YAWF · \(providerName)",
            magnetURI: normalizedBoundedString(row.result.magnetURI, maximumLength: 4_096),
            resolutionAuthority: .yawfStream
        )
        result.quality = mappedQuality(row.result.quality) ?? result.quality
        result.codec = mappedCodec(row.result.codec) ?? result.codec
        result.audio = mappedAudio(row.result.audio) ?? result.audio
        result.source = mappedSource(row.result.source) ?? result.source
        result.cachedOnService = row.cachedOn
        if row.cacheStatus == "not_cached" {
            result.cacheAvailability = .notCached
        } else if row.cacheStatus == "cached", let provider = row.readyOn,
                  readyProviders.contains(provider), let readyService = DebridServiceType(rawValue: provider) {
            result.cacheAvailability = .cached
            result.yawfReadyService = readyService
        } else if (row.cacheStatus == "cached" || row.cacheStatus == nil),
                  let provider = row.cachedOn, readyProviders.contains(provider),
                  DebridServiceType(rawValue: provider) != nil {
            // Earlier ready-only servers reported only the preferred cache provider.
            result.cacheAvailability = .cached
        }
        return result
    }

    private func makeStreamInfo(
        from resolved: ResolvedStream,
        configuration: YAWFStreamConfiguration,
        infoHash: String,
        preferredService: DebridServiceType?,
        mediaID: String?,
        mediaType: MediaType?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        readyOnly: Bool, connectionGeneration: UUID, registeringLink: Bool = true
    ) throws -> StreamInfo {
        guard let fileName = normalizedBoundedString(resolved.fileName, maximumLength: 2_048),
              let debridService = normalizedBoundedString(resolved.debridService, maximumLength: 120),
              let capabilityURL = externalCapabilityURL(
                playbackURLString: resolved.streamURL,
                authorization: resolved.playbackAuthorization,
                configuration: configuration
              ),
              let recoveryContext = StreamRecoveryContext(
                infoHash: infoHash,
                preferredService: preferredService,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                mediaID: mediaID,
                mediaType: mediaType,
                resolvedDebridService: debridService,
                resolvedFileName: fileName,
                resolvedFileSizeBytes: resolved.sizeBytes,
                resolutionAuthority: .yawfStream,
                reuseExistingTransferOnly: readyOnly ? true : nil
              ) else {
            throw YAWFStreamError.invalidStreamCapability
        }

        let metadataText = fileName
        if registeringLink {
            let fingerprint = SHA256.hash(data: Data(capabilityURL.absoluteString.utf8))
            issuedPlaybackLinks.removeAll { $0.generation != connectionGeneration || $0.fingerprint == fingerprint }
            issuedPlaybackLinks.append((fingerprint, connectionGeneration))
            if issuedPlaybackLinks.count > 32 { issuedPlaybackLinks.removeFirst() }
        }
        var stream = StreamInfo(
            streamURL: capabilityURL,
            quality: mappedQuality(resolved.quality) ?? VideoQuality.parse(from: metadataText),
            codec: mappedCodec(resolved.codec) ?? VideoCodec.parse(from: metadataText),
            audio: mappedAudio(resolved.audio) ?? AudioFormat.parse(from: metadataText),
            source: mappedSource(resolved.source) ?? SourceType.parse(from: metadataText),
            hdr: HDRFormat.parse(from: metadataText),
            fileName: fileName,
            sizeBytes: resolved.sizeBytes.flatMap { $0 > 0 ? $0 : nil },
            debridService: "YAWF · \(debridService)",
            recoveryContext: recoveryContext
        )
        .markingTrustedConfiguredServerURL(issuedReadyFile: readyOnly)
        let codecHint = resolved.codec?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        stream.permitsUntaggedReadyAVIInspection = readyOnly && codecHint.isEmpty
            && stream.codec == .unknown && stream.hdr == .sdr && stream.sizeBytes != nil
            && AVIContainerName.matches(fileName: fileName)
        return stream
    }

    private func externalCapabilityURL(
        playbackURLString: String,
        authorization: String,
        configuration: YAWFStreamConfiguration
    ) -> URL? {
        let authorizationParts = authorization.split(separator: " ", maxSplits: 1).map(String.init)
        guard authorizationParts.count == 2,
              authorizationParts[0].caseInsensitiveCompare("Bearer") == .orderedSame else {
            return nil
        }
        let token = authorizationParts[1]
        guard (32...128).contains(token.count),
              token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              let playbackURL = URL(
                string: playbackURLString,
                relativeTo: configuration.serverURL
              )?.absoluteURL,
              sameOrigin(playbackURL, configuration.serverURL),
              var components = URLComponents(url: playbackURL, resolvingAgainstBaseURL: false),
              components.query == nil,
              components.fragment == nil else {
            return nil
        }

        let pathComponents = components.path.split(separator: "/").map(String.init)
        guard pathComponents.count >= 3,
              let apiIndex = pathComponents.indices.last(where: { index in
                pathComponents[index] == "api"
                    && index + 2 < pathComponents.count
                    && pathComponents[index + 1] == "stream"
                    && index + 2 == pathComponents.count - 1
              }) else {
            return nil
        }
        let sessionID = pathComponents[apiIndex + 2]
        guard !sessionID.isEmpty, sessionID.count <= 120 else { return nil }
        let replacement = Array(pathComponents[..<apiIndex])
            + ["api", "external-stream", sessionID, token]
        components.path = "/" + replacement.joined(separator: "/")
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    private func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(for: lhs) == effectivePort(for: rhs)
    }

    private func mappedQuality(_ value: String?) -> VideoQuality? {
        switch value?.lowercased() {
        case "4k", "2160p": return .uhd4k
        case "1080p": return .hd1080p
        case "720p": return .hd720p
        case "480p": return .sd480p
        case "sd": return .sd
        default: return nil
        }
    }

    private func mappedCodec(_ value: String?) -> VideoCodec? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "h.264", "h264", "x264", "avc": return .h264
        case "h.265", "h265", "x265", "hevc": return .h265
        case "av1": return .av1
        // The existing legacy route validates the actual MPEG-4 Visual profile
        // and authored AVI index. Accept the family's explicit metadata aliases.
        case "xvid", "divx", "dx50", "mpeg4", "mp4v": return .xvid
        default: return nil
        }
    }

    private func mappedAudio(_ value: String?) -> AudioFormat? {
        switch value?.lowercased() {
        case "atmos": return .atmos
        case "dts-hd ma": return .dtsHDMA
        case "dts:x", "dts-x", "dts": return .dts
        case "truehd": return .trueHD
        case "eac3": return .eac3
        case "ac3": return .ac3
        case "aac": return .aac
        case "flac": return .flac
        default: return nil
        }
    }

    private func mappedSource(_ value: String?) -> SourceType? {
        switch value?.lowercased() {
        case "bluray", "blu-ray": return .bluRay
        case "web-dl", "webdl": return .webDL
        case "webrip", "web-rip": return .webRip
        case "hdrip": return .hdRip
        case "dvdrip": return .dvdRip
        case "hdtv": return .hdtv
        case "cam": return .cam
        default: return nil
        }
    }

    nonisolated private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.yawfServer)
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}

private extension YAWFStreamClient {
    struct BootstrapResponse: Decodable {
        let setupRequired: Bool?
        let session: SessionMarker?
        let csrfToken: String?
    }

    struct SessionMarker: Decodable {}

    struct LoginRequest: Encodable {
        let username: String
        let password: String
        let totpCode: String?
    }

    struct LoginResponse: Decodable {
        let csrfToken: String?
    }

    struct ServerErrorResponse: Decodable {
        let message: String?
        let error: String?
    }

    struct SearchResponse: Decodable {
        let rows: [SearchRow]
        let readyPlaybackProviders: [String]?
    }

    struct SearchRow: Decodable {
        let result: SearchResult
        let cachedOn: String?
        let readyOn: String?
        let cacheStatus: String?
    }

    struct SearchResult: Decodable {
        let infoHash: String
        let title: String
        let sizeBytes: Int64?
        let quality: String?
        let codec: String?
        let audio: String?
        let source: String?
        let seeders: Int?
        let leechers: Int?
        let indexerName: String?
        let magnetURI: String?
    }

    struct ResolveRequest: Encodable {
        let infoHash: String
        let preferredService: String?
        let mediaId: String?
        let mediaType: String?
        let season: Int?
        let episode: Int?

        // Translate only on the wire. Session ownership, renewal keys and
        // saved progress still identify the viewer's original display episode.
        var providerRequest: Self {
            guard mediaType == MediaType.series.rawValue, let episode, episode > 0,
                  let season = YAWFEpisodeGuide.sequelSeason(mediaID: mediaId, season: season) else { return self }
            return .init(infoHash: infoHash, preferredService: preferredService, mediaId: YAWFEpisodeGuide.sequelIMDb,
                         mediaType: mediaType, season: season, episode: episode)
        }
    }

    struct ResolveResponse: Decodable {
        let stream: ResolvedStream
    }

    struct ResolvedStream: Decodable {
        let streamURL: String
        let quality: String?
        let codec: String?
        let audio: String?
        let source: String?
        let sizeBytes: Int64?
        let fileName: String?
        let debridService: String?
        let playbackAuthorization: String
    }
}

// MARK: - Phone remote (YAWF TV mode)

extension YAWFStreamClient: YAWFPhoneRemoteTransport {
    func createPhoneRemote() async throws -> YAWFPhoneRemote.Pairing {
        let (transport, _) = try await watchlistTransport()
        var request = URLRequest(url: apiURL(["api", "remote", "sessions"], configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = Data("{}".utf8)
        let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16 * 1_024)
        let pairing = try decode(YAWFPhoneRemote.CreatedEnvelope.self, from: reply).pairing()
        phoneRemoteAuthorities[pairing.id] = transport.authority
        return pairing
    }

    func phoneRemoteSnapshot(_ id: String, after sequence: Int) async throws -> YAWFPhoneRemote.Snapshot {
        let transport = try await phoneRemoteTransport(id)
        let data = try await historyResumeRead(["api", "remote", "sessions", id],
            query: [URLQueryItem(name: "after", value: String(max(0, sequence)))], transport: transport)
        return try decode(YAWFPhoneRemote.SnapshotEnvelope.self, from: data).snapshot()
    }

    func publishPhoneRemoteState(_ id: String, state: YAWFPhoneRemote.State) async throws {
        let transport = try await phoneRemoteTransport(id)
        var request = URLRequest(url: apiURL(["api", "remote", "sessions", id, "state"], configuration: transport.configuration))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try state.requestBody()
        _ = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16 * 1_024)
    }

    func endPhoneRemote(_ id: String) async throws {
        defer { phoneRemoteAuthorities[id] = nil }
        let transport = try await phoneRemoteTransport(id)
        var request = URLRequest(url: apiURL(["api", "remote", "sessions", id], configuration: transport.configuration))
        request.httpMethod = "DELETE"
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        _ = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16 * 1_024)
    }

    /// A remote session belongs to the sign-in that created it. After a
    /// sign-out, profile switch or server change it can't be polled again.
    private func phoneRemoteTransport(_ id: String) async throws -> HistoryResumeTransport {
        guard YAWFPhoneRemote.isSessionID(id), let authority = phoneRemoteAuthorities[id] else {
            throw YAWFCatalogError.connectionChanged
        }
        return try await historyResumeTransport(authority)
    }
}

// MARK: - Household title requests and stream access

extension YAWFStreamClient {
    /// Asks the household's owners and admins to add a title. The catalog
    /// match is verified first so the request names the server's own ID.
    func requestServerTitle(_ selected: MediaPreview) async throws -> YAWFTitleRequestOutcome {
        guard YAWFWatchlist.catalogID(selected) != nil else { throw YAWFTitleRequestError.unsupportedTitle }
        let (transport, _) = try await watchlistTransport()
        let known: YAWFWatchlist.Preview
        do { known = try await verifyWatchlistTitle(selected, transport: transport) }
        catch YAWFWatchlistError.unsupportedTitle { throw YAWFTitleRequestError.unsupportedTitle }
        struct Body: Encodable { let mediaId: String; let preview: YAWFWatchlist.Preview }
        var request = URLRequest(url: apiURL(["api", "library", "requests"], configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(Body(mediaId: known.id, preview: known))
        do {
            let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
            let created = try decode(YAWFTitleRequest.Created.self, from: reply).request
            try created.validate()
            guard created.mediaId == known.id else { throw YAWFTitleRequestError.unconfirmed }
            return .sent(created)
        } catch YAWFStreamError.server(409, _) {
            return .alreadyRequested
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            // Never replay a request whose outcome is unknown.
            throw YAWFTitleRequestError.unconfirmed
        }
    }

    /// Titles an admin approved for anyone in this account's household.
    func householdRequestedTitles() async throws -> [YAWFTitleRequest] {
        let (transport, _) = try await watchlistTransport()
        do {
            let data = try await historyResumeRead(["api", "library", "requested"], transport: transport)
            return try YAWFTitleRequest.validated(decode(YAWFTitleRequest.Household.self, from: data).items, maximum: 200)
                .filter { $0.status == .approved }
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            throw YAWFTitleRequestError.unavailable
        }
    }

    func titleRequestReviewAvailable() async throws -> Bool {
        let (transport, _) = try await watchlistTransport()
        return transport.authority.role.canAdminister
    }

    /// Owner/admin review queue, newest first, up to 100 per status.
    func reviewTitleRequests(_ status: YAWFTitleRequest.Status) async throws -> [YAWFTitleRequest] {
        let (transport, _) = try await watchlistTransport()
        guard transport.authority.role.canAdminister else { throw YAWFTitleRequestError.administratorRequired }
        do {
            let data = try await historyResumeRead(["api", "admin", "requests"],
                query: [URLQueryItem(name: "status", value: status.rawValue)], transport: transport)
            let rows = try YAWFTitleRequest.validated(decode(YAWFTitleRequest.Queue.self, from: data).requests, maximum: 100)
            guard rows.allSatisfy({ $0.status == status }) else { throw YAWFStreamError.invalidResponse }
            return rows
        } catch YAWFStreamError.server(403, _) {
            throw YAWFTitleRequestError.administratorRequired
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            throw YAWFTitleRequestError.unavailable
        }
    }

    /// Approves or declines one waiting request. A request that someone else
    /// already decided is reported, not retried.
    func decideTitleRequest(_ target: YAWFTitleRequest, approve: Bool, reason: String? = nil) async throws {
        guard target.status == .pending, YAWFTitleRequest.isRouteID(target.id) else { throw YAWFTitleRequestError.alreadyDecided }
        let (transport, _) = try await watchlistTransport()
        guard transport.authority.role.canAdminister else { throw YAWFTitleRequestError.administratorRequired }
        var request = URLRequest(url: apiURL(["api", "admin", "requests", target.id, approve ? "approve" : "deny"],
                                             configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !approve, let trimmed, !trimmed.isEmpty {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["reason": String(trimmed.prefix(500))])
        }
        struct Acknowledgement: Decodable { let ok: Bool }
        do {
            let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16 * 1_024)
            guard try decode(Acknowledgement.self, from: reply).ok else { throw YAWFTitleRequestError.unconfirmed }
        } catch YAWFStreamError.server(404, _) {
            throw YAWFTitleRequestError.alreadyDecided
        } catch YAWFStreamError.server(403, _) {
            throw YAWFTitleRequestError.administratorRequired
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            throw YAWFTitleRequestError.unconfirmed
        }
    }

    /// Stops future requests on one server stream link. Video already
    /// buffered by a player may keep playing briefly.
    func revokeServerStream(_ stream: YAWFServerOpenStreams.Stream) async throws {
        guard YAWFTitleRequest.isRouteID(stream.id) else { throw YAWFStreamRevocationError.alreadyEnded }
        let (transport, _) = try await watchlistTransport()
        guard transport.authority.role.canAdminister else { throw YAWFStreamRevocationError.administratorRequired }
        var request = URLRequest(url: apiURL(["api", "admin", "streams", stream.id, "revoke"], configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        struct Acknowledgement: Decodable { let ok: Bool }
        do {
            let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16 * 1_024)
            guard try decode(Acknowledgement.self, from: reply).ok else { throw YAWFStreamRevocationError.unconfirmed }
        } catch YAWFStreamError.server(404, _) {
            throw YAWFStreamRevocationError.alreadyEnded
        } catch YAWFStreamError.server(403, _) {
            throw YAWFStreamRevocationError.administratorRequired
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            throw YAWFStreamRevocationError.unconfirmed
        }
    }
}

// MARK: - Two-factor sign-in (owners and admins)

struct YAWFTwoFactorStatus: Decodable, Equatable, Sendable {
    let enabled: Bool
    let enrollmentPending: Bool
}

/// Shown once while setting up an authenticator. Never stored or logged.
struct YAWFTwoFactorEnrollment: Decodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let secret: String
    let otpauthUrl: String

    var description: String { "YAWFTwoFactorEnrollment(redacted)" }
    var debugDescription: String { description }

    func validate() throws {
        guard (16...128).contains(secret.count),
              secret.allSatisfy({ ("A"..."Z").contains($0) || ("2"..."7").contains($0) }),
              let url = URL(string: otpauthUrl), url.scheme == "otpauth", url.host == "totp",
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "secret" })?.value == secret else { throw YAWFStreamError.invalidResponse }
    }

    /// Groups of four for reading aloud or typing into an authenticator.
    var groupedSecret: String {
        stride(from: 0, to: secret.count, by: 4).map {
            let start = secret.index(secret.startIndex, offsetBy: $0)
            return String(secret[start..<secret.index(start, offsetBy: min(4, secret.count - $0))])
        }.joined(separator: " ")
    }
}

enum YAWFTwoFactorError: LocalizedError, Equatable {
    case administratorRequired, invalidCode, notStarted, incorrectPasswordOrCode, unconfirmed

    var errorDescription: String? {
        switch self {
        case .administratorRequired: "Two-factor sign-in is available to server owners and admins."
        case .invalidCode: "That code didn’t match. Check the time on the device running your authenticator and enter the newest code."
        case .notStarted: "Setup expired or was replaced. Start again to get a new key."
        case .incorrectPasswordOrCode: "The password or authenticator code is incorrect."
        case .unconfirmed: "Couldn’t confirm the change with your YAWF server. Reload before trying again."
        }
    }

    static func isSixDigitCode(_ code: String) -> Bool {
        code.count == 6 && code.allSatisfy(\.isASCII) && code.allSatisfy(\.isNumber)
    }
}

extension YAWFStreamClient {
    func twoFactorStatus() async throws -> YAWFTwoFactorStatus {
        let (transport, _) = try await watchlistTransport()
        guard transport.authority.role.canAdminister else { throw YAWFTwoFactorError.administratorRequired }
        do {
            return try await decode(YAWFTwoFactorStatus.self, from: historyResumeRead(["api", "auth", "totp"], transport: transport))
        } catch YAWFStreamError.server(403, _), YAWFCatalogError.accessDenied {
            throw YAWFTwoFactorError.administratorRequired
        }
    }

    /// Starts (or restarts) setup. The previous pending key stops working.
    func beginTwoFactorEnrollment() async throws -> YAWFTwoFactorEnrollment {
        let reply = try await twoFactorWrite(["api", "auth", "totp", "enroll"], body: nil)
        let enrollment = try decode(YAWFTwoFactorEnrollment.self, from: reply)
        try enrollment.validate()
        return enrollment
    }

    func confirmTwoFactor(code: String) async throws {
        guard YAWFTwoFactorError.isSixDigitCode(code) else { throw YAWFTwoFactorError.invalidCode }
        struct Reply: Decodable { let ok: Bool; let enabled: Bool }
        do {
            let reply = try await decode(Reply.self, from: twoFactorWrite(["api", "auth", "totp", "confirm"], body: ["code": code]))
            guard reply.ok, reply.enabled else { throw YAWFTwoFactorError.unconfirmed }
            await rememberSecondFactor()
        } catch YAWFStreamError.server(400, _) {
            throw YAWFTwoFactorError.invalidCode
        } catch YAWFStreamError.server(409, _) {
            throw YAWFTwoFactorError.notStarted
        }
    }

    func disableTwoFactor(password: String, code: String) async throws {
        guard YAWFTwoFactorError.isSixDigitCode(code), !password.isEmpty, password.utf8.count <= 512 else {
            throw YAWFTwoFactorError.incorrectPasswordOrCode
        }
        struct Reply: Decodable { let ok: Bool; let enabled: Bool }
        do {
            let data = try await twoFactorWrite(["api", "auth", "totp", "disable"],
                                                body: ["currentPassword": password, "code": code],
                                                keepsSessionOnRejection: true)
            let reply = try decode(Reply.self, from: data)
            guard reply.ok, !reply.enabled else { throw YAWFTwoFactorError.unconfirmed }
        } catch YAWFStreamError.server(401, _) {
            // The server answers a wrong password or code with 401. Confirm the
            // sign-in itself still works before blaming what was typed.
            _ = try await twoFactorStatus()
            throw YAWFTwoFactorError.incorrectPasswordOrCode
        }
    }

    /// From now on this account signs in with a code: keep that with the session.
    private func rememberSecondFactor() async {
        guard let activeConfiguration, csrfToken != nil else { return }
        held.learn(usesSecondFactor: true)
        await saveSession(activeConfiguration)
    }

    /// `keepsSessionOnRejection` sends the request without the shared path's
    /// rule that a 401 ends the sign-in; the caller interprets the 401 itself.
    private func twoFactorWrite(_ path: [String], body: [String: String]?,
                                keepsSessionOnRejection: Bool = false) async throws -> Data {
        let (transport, _) = try await watchlistTransport()
        guard transport.authority.role.canAdminister else { throw YAWFTwoFactorError.administratorRequired }
        var request = URLRequest(url: apiURL(path, configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        do {
            guard keepsSessionOnRejection else {
                return try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 16 * 1_024)
            }
            _ = try await historyResumeTransport(transport.authority)
            try Task.checkCancellation()
            return try await perform(request, configuration: transport.configuration, maximumBytes: 16 * 1_024,
                                     redirectPolicy: .never, unauthorized: .credentialRefused)
        } catch YAWFStreamError.server(403, _), YAWFCatalogError.accessDenied {
            throw YAWFTwoFactorError.administratorRequired
        }
    }
}

// MARK: - Viewing limits for household profiles

extension YAWFStreamClient {
    /// Sets or clears a kids viewing limit on another profile. Owners and
    /// admins only; the server confirms the change before it is shown.
    func setViewingProfileLimit(_ target: YAWFViewingProfiles.Profile, limit: String?,
                                from snapshot: YAWFViewingProfiles) async throws -> YAWFViewingProfiles {
        guard snapshot.canSetViewingLimit(on: target) else { throw YAWFViewingProfilesError.denied }
        if let limit, !YAWFViewingProfiles.viewingLimits.contains(limit) { throw YAWFViewingProfilesError.denied }
        guard !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil else {
            throw YAWFViewingProfilesError.switching
        }
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }
        let transport = try await historyResumeTransport(snapshot.authority)
        let fresh = try await readProfileSnapshot(transport)
        guard fresh.authority == snapshot.authority, fresh.current == snapshot.current,
              fresh.canSetViewingLimit(on: target) else { throw YAWFViewingProfilesError.changed }

        struct Body: Encodable {
            let isKid: Bool
            let maturityMax: String?
            func encode(to encoder: any Encoder) throws {
                enum Key: String, CodingKey { case isKid, maturityMax }
                var container = encoder.container(keyedBy: Key.self)
                try container.encode(isKid, forKey: .isKid)
                try container.encode(maturityMax, forKey: .maturityMax)
            }
        }
        var request = URLRequest(url: apiURL(["api", "account", "profiles", target.id, "maturity"],
                                             configuration: transport.configuration))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        request.httpBody = try JSONEncoder().encode(Body(isKid: limit != nil, maturityMax: limit))
        do {
            _ = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
            let confirmed = try await readProfileSnapshot(transport)
            guard confirmed.authority == fresh.authority, confirmed.current == fresh.current,
                  let updated = confirmed.profiles.first(where: { $0.id == target.id }),
                  updated.maturityMax == limit, updated.isKid == (limit != nil) else {
                throw YAWFViewingProfilesError.unconfirmed
            }
            return confirmed
        } catch YAWFStreamError.server(404, _), YAWFStreamError.server(400, _), YAWFCatalogError.accessDenied {
            throw YAWFViewingProfilesError.denied
        } catch YAWFCatalogError.sessionExpired {
            throw YAWFCatalogError.sessionExpired
        } catch {
            throw YAWFViewingProfilesError.unconfirmed
        }
    }
}

// MARK: - YAWF Library (server favorites and folders)

extension YAWFStreamClient {
    func serverLibrary() async throws -> YAWFServerLibrary {
        let (transport, session) = try await watchlistTransport()
        return try await readServerLibrary(transport, profileName: session.identity.session.displayName)
    }

    private func readServerLibrary(_ transport: HistoryResumeTransport, profileName: String) async throws -> YAWFServerLibrary {
        let query = [URLQueryItem(name: "listType", value: YAWFServerLibrary.listType)]
        do {
            let folders = try await decode(YAWFServerLibrary.FolderList.self,
                from: historyResumeRead(["api", "library", "folders"], query: query, transport: transport)).folders
            let items = try await decode(YAWFServerLibrary.EntryList.self,
                from: historyResumeRead(["api", "library"], query: query, transport: transport)).items
            return try YAWFServerLibrary(profileName: profileName, folders: folders, entries: items,
                                         authority: transport.authority)
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            throw YAWFServerLibraryError.unavailable
        }
    }

    /// Runs one confirmed change against the same profile the library was read from.
    private func changeServerLibrary(from library: YAWFServerLibrary,
                                     _ write: (HistoryResumeTransport, YAWFServerLibrary) async throws -> Void,
                                     confirm: (YAWFServerLibrary) -> Bool) async throws -> YAWFServerLibrary {
        guard !isMutatingViewingProfiles, profileTransition == nil, explicitConnectionTest == nil else {
            throw YAWFServerLibraryError.changed
        }
        isMutatingViewingProfiles = true
        defer { isMutatingViewingProfiles = false }
        let transport = try await historyResumeTransport(library.authority)
        let current = try await readServerLibrary(transport, profileName: library.profileName)
        do {
            try await write(transport, current)
        } catch let error as YAWFServerLibraryError {
            throw error
        } catch YAWFStreamError.server(400, _), YAWFStreamError.server(404, _) {
            throw YAWFServerLibraryError.changed
        } catch let error as YAWFCatalogError {
            throw error
        } catch {
            throw YAWFServerLibraryError.unconfirmed
        }
        let confirmed = try await readServerLibrary(transport, profileName: library.profileName)
        guard confirm(confirmed) else { throw YAWFServerLibraryError.unconfirmed }
        return confirmed
    }

    private func libraryRequest(_ path: [String], method: String, body: Data?,
                                transport: HistoryResumeTransport) async throws {
        var request = URLRequest(url: apiURL(path, configuration: transport.configuration))
        request.httpMethod = method
        request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        _ = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
    }

    private struct LibraryUpsert: Encodable {
        let listType = YAWFServerLibrary.listType
        let folderId: String?
        let preview: YAWFWatchlist.Preview
        let addedAt: String?
    }

    func saveToServerLibrary(_ selected: MediaPreview, folder: YAWFServerLibrary.Folder?,
                             from library: YAWFServerLibrary) async throws -> YAWFServerLibrary {
        guard YAWFWatchlist.catalogID(selected) != nil else { throw YAWFServerLibraryError.unsupportedTitle }
        var savedID = ""
        var folderID = ""
        return try await changeServerLibrary(from: library, { transport, current in
            let known: YAWFWatchlist.Preview
            do { known = try await verifyWatchlistTitle(selected, transport: transport) }
            catch YAWFWatchlistError.unsupportedTitle { throw YAWFServerLibraryError.unsupportedTitle }
            let target = folder.flatMap { current.folder($0.id) } ?? current.root
            guard let target else { throw YAWFServerLibraryError.changed }
            savedID = known.id
            folderID = target.id
            if current.entries.contains(where: { $0.mediaId == known.id && $0.folderId == target.id }) { return }
            try await libraryRequest(["api", "library", known.id], method: "PUT", body: JSONEncoder().encode(
                LibraryUpsert(folderId: target.isRoot ? nil : target.id, preview: known, addedAt: nil)), transport: transport)
        }, confirm: { confirmed in
            confirmed.entries.contains { $0.mediaId == savedID && $0.folderId == folderID }
        })
    }

    /// Moves a title by saving it in the new folder, then removing the old entry.
    func moveServerLibraryEntry(_ entry: YAWFServerLibrary.Entry, to folder: YAWFServerLibrary.Folder,
                                from library: YAWFServerLibrary) async throws -> YAWFServerLibrary {
        guard entry.folderId != folder.id else { return library }
        return try await changeServerLibrary(from: library, { transport, current in
            guard let row = current.entries.first(where: { $0.id == entry.id }), row.mediaId == entry.mediaId,
                  let target = current.folder(folder.id) else { throw YAWFServerLibraryError.changed }
            if !current.entries.contains(where: { $0.mediaId == row.mediaId && $0.folderId == target.id }) {
                let media = try row.media.flatMap { media in
                    YAWFWatchlist.Preview(id: media.id, type: media.type, title: media.title, year: media.year,
                        posterPath: media.posterPath, backdropPath: media.backdropPath, tmdbId: media.tmdbId)
                } ?? { throw YAWFServerLibraryError.unsupportedTitle }()
                try await libraryRequest(["api", "library", row.mediaId], method: "PUT", body: JSONEncoder().encode(
                    LibraryUpsert(folderId: target.isRoot ? nil : target.id, preview: media, addedAt: row.addedAt)),
                    transport: transport)
            }
            try await libraryRequest(["api", "library", "entry", row.id], method: "DELETE", body: nil, transport: transport)
        }, confirm: { confirmed in
            !confirmed.entries.contains { $0.id == entry.id }
                && confirmed.entries.contains { $0.mediaId == entry.mediaId && $0.folderId == folder.id }
        })
    }

    func removeServerLibraryEntry(_ entry: YAWFServerLibrary.Entry,
                                  from library: YAWFServerLibrary) async throws -> YAWFServerLibrary {
        try await changeServerLibrary(from: library, { transport, current in
            guard current.entries.contains(entry) else { return }
            try await libraryRequest(["api", "library", "entry", entry.id], method: "DELETE", body: nil, transport: transport)
        }, confirm: { !$0.entries.contains { $0.id == entry.id } })
    }

    func createServerLibraryFolder(named input: String, from library: YAWFServerLibrary) async throws -> YAWFServerLibrary {
        guard let name = YAWFServerLibrary.normalizedFolderName(input) else { throw YAWFServerLibraryError.invalidName }
        var createdID = ""
        return try await changeServerLibrary(from: library, { transport, _ in
            struct Body: Encodable { let name: String; let listType = YAWFServerLibrary.listType }
            var request = URLRequest(url: apiURL(["api", "library", "folders"], configuration: transport.configuration))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(transport.csrf, forHTTPHeaderField: "x-csrf-token")
            request.httpBody = try JSONEncoder().encode(Body(name: name))
            let reply = try await performHistoryResumeRequest(request, transport: transport, maximumBytes: 64 * 1_024)
            createdID = try decode(YAWFServerLibrary.CreatedFolder.self, from: reply).folder.id
        }, confirm: { confirmed in confirmed.folder(createdID)?.canEdit == true })
    }

    func renameServerLibraryFolder(_ folder: YAWFServerLibrary.Folder, to input: String,
                                   from library: YAWFServerLibrary) async throws -> YAWFServerLibrary {
        guard folder.canEdit else { throw YAWFServerLibraryError.protectedFolder }
        guard let name = YAWFServerLibrary.normalizedFolderName(input) else { throw YAWFServerLibraryError.invalidName }
        return try await changeServerLibrary(from: library, { transport, current in
            guard let row = current.folder(folder.id), row.canEdit else { throw YAWFServerLibraryError.changed }
            struct Body: Encodable {
                let name: String, parentId: String?, listType: String, folderKind: String, isSystem: Bool
                let createdAt: String, updatedAt: String
                func encode(to encoder: any Encoder) throws {
                    enum Key: String, CodingKey { case name, parentId, listType, folderKind, isSystem, createdAt, updatedAt }
                    var c = encoder.container(keyedBy: Key.self)
                    try c.encode(name, forKey: .name)
                    try c.encode(parentId, forKey: .parentId)
                    try c.encode(listType, forKey: .listType)
                    try c.encode(folderKind, forKey: .folderKind)
                    try c.encode(isSystem, forKey: .isSystem)
                    try c.encode(createdAt, forKey: .createdAt)
                    try c.encode(updatedAt, forKey: .updatedAt)
                }
            }
            try await libraryRequest(["api", "library", "folders", row.id], method: "PUT", body: JSONEncoder().encode(
                Body(name: name, parentId: row.parentId, listType: row.listType, folderKind: row.folderKind,
                     isSystem: row.isSystem, createdAt: row.createdAt, updatedAt: row.updatedAt)), transport: transport)
        }, confirm: { $0.folder(folder.id)?.name == name })
    }

    /// The server moves the folder's titles to All Saved before deleting it.
    func deleteServerLibraryFolder(_ folder: YAWFServerLibrary.Folder,
                                   from library: YAWFServerLibrary) async throws -> YAWFServerLibrary {
        guard folder.canEdit else { throw YAWFServerLibraryError.protectedFolder }
        return try await changeServerLibrary(from: library, { transport, current in
            guard let row = current.folder(folder.id), row.canEdit else { return }
            try await libraryRequest(["api", "library", "folders", row.id], method: "DELETE", body: nil, transport: transport)
        }, confirm: { $0.folder(folder.id) == nil })
    }
}
